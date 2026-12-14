#!/usr/bin/env bash
# Create or update the GitHub Release for a tag on the Public Mirror and
# upload assets. Run by CI only (meta/AGENTS.md: CI publishes, humans
# promote); a workstation has no GITHUB_RELEASES_TOKEN.
#
#   scripts/github-release.sh prerelease <tag> <file...>
#       publish:staging-prerelease - find or create the tag's release,
#       marked pre-release, and attach the staging Environment build.
#   scripts/github-release.sh promote <tag> <file...>
#       promote - the SAME release (one tag = one release on GitHub) gains
#       the production assets and its pre-release flag is cleared. Until
#       promote runs, the release stays a pre-release, which is exactly the
#       channels table: staging = pre-release, production = Release.
#
# Uploads are idempotent: an asset with the same name is deleted first, so a
# retried job never fails on "already_exists".
#
# Needs: GITHUB_RELEASES_TOKEN - a fine-grained token on the
# aity-cloud/drive-desktop mirror with the "Contents" repository permission
# set to read-write (GitHub serves releases under the contents permission;
# there is no narrower one). Plus curl and jq.
set -euo pipefail

MODE="${1:?usage: $0 prerelease|promote <tag> <file...>}"
TAG="${2:?usage: $0 prerelease|promote <tag> <file...>}"
shift 2
[ $# -gt 0 ] || { echo "github-release: no files to upload" >&2; exit 2; }
[ -n "${GITHUB_RELEASES_TOKEN:-}" ] || { echo "github-release: GITHUB_RELEASES_TOKEN is not set" >&2; exit 2; }

# Two inputs with the same basename cannot both be published: GitHub keys an
# asset by name. Refusing up front beats the old behaviour, where the second
# one deleted a stale id from the snapshot below and then failed the whole
# job on a bare `curl: (22) 422` AFTER the release was already public
# (2026-09-15: dist/production and dist/windows-production each carry a
# manifest.json).
dupes=$(for f in "$@"; do basename "$f"; done | sort | uniq -d)
if [ -n "$dupes" ]; then
    echo "github-release: refusing to publish two files under one name:" >&2
    echo "$dupes" | sed 's/^/  /' >&2
    exit 1
fi


REPO="${GITHUB_RELEASE_REPO:-aity-cloud/drive-desktop}"
API="https://api.github.com/repos/$REPO"

api() {
    curl -sS -H "Authorization: Bearer $GITHUB_RELEASES_TOKEN" \
         -H "Accept: application/vnd.github+json" \
         -H "X-GitHub-Api-Version: 2022-11-28" "$@"
}

case "$MODE" in
    prerelease)
        NAME="$TAG (staging pre-release)"
        BODY="Staging Environment build for verification before promote. Server: https://drive.aity.works"
        ;;
    promote)
        NAME="$TAG"
        BODY="Aity Drive desktop client $TAG.

## Which file

- **macOS** (Apple silicon): \`.dmg\` - signed with our Developer ID and notarised by Apple, so it opens with no warning.
- **Linux**: \`.AppImage\` (self-updating, with its \`.zsync\`), \`.deb\`, \`.rpm\`.
- **Windows**: \`.exe\` installer. **It is not code-signed yet**, so Windows SmartScreen shows \"Windows protected your PC\" - choose *More info* then *Run anyway*. Verify the \`.sha256\` beside it if you want certainty. Signing arrives in a later release.

The \`aity-drive-staging-*\` assets target https://drive.aity.works and exist for verification; install the \`aity-drive-*\` ones. Complete corresponding source is attached (ADR 0004)."
        ;;
    *) echo "github-release: unknown mode '$MODE'" >&2; exit 2 ;;
esac

# One release per tag: find it, else create it. The tag itself is pushed by
# mirror:github before this stage runs, so no target_commitish is needed.
RELEASE=$(api "$API/releases/tags/$TAG" || true)
RELEASE_ID=$(echo "$RELEASE" | jq -r '.id // empty')
if [ -z "$RELEASE_ID" ]; then
    RELEASE=$(api -X POST "$API/releases" -d "$(jq -n \
        --arg tag "$TAG" --arg name "$NAME" --arg body "$BODY" \
        '{tag_name: $tag, name: $name, body: $body, prerelease: true}')")
    RELEASE_ID=$(echo "$RELEASE" | jq -r '.id // empty')
    if [ -z "$RELEASE_ID" ]; then
        echo "github-release: creating the release failed: $RELEASE" >&2
        # GitHub names the missing permission in a header, and the token
        # kind is the other half of the diagnosis - print both, never the
        # token itself. github_pat_ = fine-grained, ghp_ = classic.
        echo "github-release: token kind: ${GITHUB_RELEASES_TOKEN%%_*}_..." >&2
        api -o /dev/null -D - -X POST "$API/releases" -d '{"tag_name":"probe"}' 2>/dev/null \
            | grep -iE '^(x-accepted-github-permissions|x-oauth-scopes|x-github-request-id|HTTP/)' >&2 || true
        exit 1
    fi
    echo "github-release: created release $RELEASE_ID for $TAG ($MODE)"
elif [ "$(echo "$RELEASE" | jq -r '.prerelease')" != true ]; then
    if [ "$MODE" = promote ]; then
        # A retry after a failed feed push must not delete live installers.
        bash scripts/verify-downloads.sh "$TAG" "${VERSION_FULL:?}"
        exit 0
    fi
    echo "github-release: refusing to replace published assets for $TAG" >&2
    exit 1
else
    echo "github-release: reusing existing release $RELEASE_ID for $TAG"
fi

UPLOAD_URL=$(echo "$RELEASE" | jq -r '.upload_url' | sed 's/{.*}//')
[ -n "$UPLOAD_URL" ] && [ "$UPLOAD_URL" != null ] \
    || UPLOAD_URL="https://uploads.github.com/repos/$REPO/releases/$RELEASE_ID/assets"

ASSETS=$(api "$API/releases/$RELEASE_ID/assets?per_page=100")
for f in "$@"; do
    [ -f "$f" ] || { echo "github-release: no such file: $f" >&2; exit 1; }
    name=$(basename "$f")
    existing=$(echo "$ASSETS" | jq -r --arg n "$name" '.[] | select(.name == $n) | .id')
    if [ -n "$existing" ]; then
        api -X DELETE "$API/releases/assets/$existing" >/dev/null
        echo "github-release: replaced existing asset $name"
    fi
    curl -sSf -H "Authorization: Bearer $GITHUB_RELEASES_TOKEN" \
         -H "Content-Type: application/octet-stream" \
         --data-binary @"$f" "$UPLOAD_URL?name=$name" >/dev/null
    echo "github-release: uploaded $name"
done

if [ "$MODE" = promote ]; then
    bash scripts/verify-downloads.sh "$TAG" "${VERSION_FULL:?}"
    api -f -X PATCH "$API/releases/$RELEASE_ID" -d "$(jq -n \
        --arg name "$NAME" --arg body "$BODY" \
        '{name: $name, body: $body, prerelease: false}')" \
        | jq -e --arg tag "$TAG" '.tag_name == $tag and .prerelease == false and .draft == false' >/dev/null
fi
echo "github-release: $MODE of $TAG complete ($(($#)) asset(s))"
