#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bash_bin="${BASH_UNDER_TEST:-/bin/bash}"
mkdir -p "$work/prefix with spaces" "$work/blueprints/owncloud/owncloud-client"
printf 'args = ["create-dmg", "image"]\n' > "$work/prefix with spaces/MacDMGPackager.py"
cat > "$work/blueprints/owncloud/owncloud-client/owncloud-client.py" <<'PY'
self.description = "ownCloud Desktop Client"
self.displayName = "ownCloud"
self.webpage = "https://github.com/owncloud/client"
self.defines["company"] = "ownCloud GmbH"
PY

for pass in 1 2; do
    "$bash_bin" "$repo/scripts/mac-dmg-headless.sh" "$work/prefix with spaces"
    "$bash_bin" "$repo/scripts/craft-blueprint-branding.sh" "$work/blueprints" staging
done
grep -q -- '--skip-jenkins' "$work/prefix with spaces/MacDMGPackager.py"
grep -q 'os.environ.get("APPLICATION_NAME")' "$work/blueprints/owncloud/owncloud-client/owncloud-client.py"
mkdir "$work/empty"
if "$bash_bin" "$repo/scripts/craft-blueprint-branding.sh" "$work/empty" staging; then
    echo "Expected missing blueprint to fail" >&2
    exit 1
fi
