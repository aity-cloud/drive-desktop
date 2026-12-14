#!/usr/bin/env bash
set -euo pipefail
script="$PWD/scripts/verify-downloads.sh"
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
