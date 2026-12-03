#!/usr/bin/env bash
set -euo pipefail

usage="usage: $0 <mounted staging .app> <matching Qt SDK lib dir> <new evidence dir>"
[[ $# == 3 && $(uname -s) == Darwin ]] || { echo "$usage" >&2; exit 2; }
bundle="$(cd "$1/Contents" && pwd -P)"
qt_headers="$(cd "$2" && pwd -P)"
mkdir -- "$3"
evidence="$(cd "$3" && pwd -P)"
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
ln -s "$bundle/Frameworks" "$work/Frameworks"
patch="$PWD/patches/0003-restore-macos-folder-selection-indicators.patch"
source=build/materialized/staging
if ! git -C "$source" apply --reverse --check "$patch"; then
    echo 'Run scripts/materialize.sh staging in this checkout first.' >&2
    exit 1
fi

python3 - "$patch" "$source/src/gui/selectivesyncwidget.cpp" > "$work/selective-sync-style.h" <<'PY'
import sys
from pathlib import Path

patch, source = (Path(arg).read_text() for arg in sys.argv[1:])
for line in patch.splitlines():
    if line.startswith("+#include "):
        print(line[1:])
print("#include <QTreeWidget>")
start = "    , _folderTree(new QTreeWidget(this))\n{\n"
end = '\n    _loading = new QLabel('
body = source.split(start, 1)[1].split(end, 1)[0].strip()
if not (body.startswith("#ifdef Q_OS_MACOS\n") and body.endswith("#endif")):
    sys.exit("SelectiveSyncWidget constructor changed; review the production test seam")
for name, prefix, suffix in (
    ("styleFolderTree", "", ""),
    ("styleFolderTreeOnLegacyMac", "#define QOperatingSystemVersion LegacyMacVersion", "#undef QOperatingSystemVersion"),
):
    print(prefix, f"static void {name}(QTreeWidget *_folderTree)\n{{", body, "}", suffix, sep="\n")
PY

includes=()
for module in Core Gui Widgets Test; do
    headers="$qt_headers/Qt$module.framework/Headers"
    [[ -d "$headers" ]] || { echo "Missing Qt SDK headers: $headers" >&2; exit 1; }
    includes+=(-I "$headers")
done
xcrun clang++ -isysroot "$(xcodebuild -version -sdk macosx Path)" -std=c++17 \
    -DQT_WIDGETS_LIB -DQT_GUI_LIB -I "$work" "${includes[@]}" \
    -F "$qt_headers" -F "$bundle/Frameworks" -Wl,-rpath,"$bundle/Frameworks" \
    -framework QtWidgets -framework QtGui -framework QtCore -framework QtTest \
    -framework AppKit scripts/tests/selective-sync-macos.mm -o "$work/bin/probe"

{
    sw_vers
    printf 'Overlay: %s\n' "$(git rev-parse HEAD)"
    printf 'Artifact bundle version: %s\n' "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$bundle/Info.plist")"
    shasum -a 256 "$patch"
    status=0
    for scheme in light dark; do
        QT_QPA_PLATFORM=cocoa QT_PLUGIN_PATH="$bundle/PlugIns" QT_STYLE_OVERRIDE=macos \
            "$work/bin/probe" "$scheme" "$evidence" || status=$?
    done
    exit "$status"
} 2>&1 | tee "$evidence/qt-regression.log"
