#!/usr/bin/env bash
set -euo pipefail
scripts="$PWD/scripts"
script="$scripts/verify-downloads.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir -p dist/{macos-production,production} public/update
for suffix in macos-arm64.dmg linux-x86_64.{AppImage,deb,rpm}; do
    dir=dist/production
    if [[ $suffix == *.dmg ]]; then dir=dist/macos-production; fi
    name=aity-drive-7.1.1.103-$suffix
    echo "$suffix" > "$dir/$name"
    (cd "$dir" && sha256sum "$name" > "$name.sha256")
done
curl() { local url=${!#}; cat dist/*/"${url##*/}"; }
export -f curl
echo previous > public/update/desktop.json
echo bad >> "$dir/$name"
if bash "$script" v7.1.1-aity-7 7.1.1.103; then exit 1; fi
grep -qx previous public/update/desktop.json
echo "$suffix" > "$dir/$name"
curl() { echo corrupt; }
if bash "$script" v7.1.1-aity-7 7.1.1.103; then exit 1; fi
grep -qx previous public/update/desktop.json
curl() { local url=${!#}; cat dist/*/"${url##*/}"; }
bash "$script" v7.1.1-aity-7 7.1.1.103
grep -q '"version":"7.1.1.103"' public/update/desktop.json

ln -s "$scripts" scripts
export VERSION_FULL=7.1.1.103 GITHUB_RELEASES_TOKEN=fixture
curl() {
    local url=${!#}
    case "$*" in
        *' -X PATCH '*) echo patch >> mutations; return 22 ;;
        *' -X DELETE '*|*' --data-binary '*) echo write >> mutations ;;
        *'/releases/tags/'*) printf '{"id":1,"prerelease":%s}\n' "${PRERELEASE:-false}" ;;
        *'/assets?per_page='*) echo '[]' ;;
        *'/releases/download/'*) cat dist/*/"${url##*/}" ;;
        *) return 1 ;;
    esac
}
release() { bash scripts/github-release.sh "$1" v7.1.1-aity-7 "$dir/$name"; }
release promote
if release prerelease; then exit 1; fi
test ! -e mutations
export PRERELEASE=true
if release promote; then exit 1; fi
grep -qx patch mutations
