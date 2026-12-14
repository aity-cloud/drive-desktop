#!/usr/bin/env bash
set -euo pipefail

tag=$1
version=$2
[[ $tag =~ ^v([0-9]+\.[0-9]+\.[0-9]+)-aity-[0-9]+$ ]]
upstream=${BASH_REMATCH[1]}
[[ ${version%.*} == "$upstream" && ${version##*.} =~ ^[0-9]+$ ]]
for suffix in macos-arm64.dmg linux-x86_64.{AppImage,deb,rpm}; do
    dir=dist/production
    if [[ $suffix == *.dmg ]]; then dir=dist/macos-production; fi
    name=aity-drive-$version-$suffix
    test -s "$dir/$name"
    expected=$(sha256sum < "$dir/$name")
    read -r digest file < "$dir/$name.sha256"
    [[ $file == "$name" && $digest == "${expected%% *}" ]]
    remote=$(curl --proto '=https' -fsSL --max-time 180 \
        "https://github.com/aity-cloud/drive-desktop/releases/download/$tag/$name" | sha256sum)
    if [[ $remote != "$expected" ]]; then echo "SHA-256 mismatch: $name" >&2; exit 1; fi
    echo "Verified $name ($digest)"
done
printf '{"tag":"%s","version":"%s"}\n' "$tag" "$version" > public/update/desktop.json
