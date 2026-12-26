#!/bin/sh
# Draws the app's icon with Blender (brew install blender) into icon/Yomi.icon,
# which scripts/build-app.sh puts in the app. That's in git, so this is only
# needed after changing icon/icon.py. Also writes assets/icon.png for the README:
# the icon as macOS shows it, with its rounded shape.
set -e
cd "$(dirname "$0")/.."
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
blender --background --factory-startup --python-exit-code 1 --python icon/icon.py -- "$folder/icon.png" > "$folder/log" 2>&1 || { cat "$folder/log" >&2; exit 1; }
mv "$folder/icon.png" icon/Yomi.icon/Assets/icon.png

xcrun actool icon/Yomi.icon --compile "$folder" --app-icon Yomi --platform macosx \
  --minimum-deployment-target 26.0 --output-partial-info-plist "$folder/icon.plist" --output-format human-readable-text > "$folder/log" 2>&1 \
  && [ -f "$folder/Yomi.icns" ] || { cat "$folder/log" >&2; exit 1; }
iconutil -c iconset "$folder/Yomi.icns" -o "$folder/Yomi.iconset"
cp "$folder/Yomi.iconset/icon_128x128@2x.png" assets/icon.png
echo "Drew icon/Yomi.icon and assets/icon.png"
