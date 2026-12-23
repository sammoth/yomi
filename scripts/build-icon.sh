#!/bin/sh
# Draws the app's icon with Blender (brew install blender) into icon/Yomi.icon,
# which scripts/build-app.sh puts in the app. That's in git, so this is only
# needed after changing icon/icon.py.
set -e
cd "$(dirname "$0")/.."
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
blender --background --factory-startup --python-exit-code 1 --python icon/icon.py -- "$folder/icon.png" > "$folder/log" 2>&1 || { cat "$folder/log" >&2; exit 1; }
mv "$folder/icon.png" icon/Yomi.icon/Assets/icon.png
echo "Drew icon/Yomi.icon"
