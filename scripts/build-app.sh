#!/bin/sh
# Builds Yomi.app, with all it needs inside, for this kind of Mac.
#   scripts/build-app.sh                  # build/Yomi.app
#   scripts/build-app.sh <folder>         # <folder>/Yomi.app
#   VERSION=1.2 scripts/build-app.sh
#   IDENTITY="Developer ID Application: …" scripts/build-app.sh
# Without an identity it's signed for running on the Mac it's built on. Others
# would refuse a downloaded copy.
set -e
cd "$(dirname "$0")/.."
folder=${1:-build}
app=$folder/Yomi.app
version=${VERSION:-0.1}

[ -d Vendor/ghostty/macos/GhosttyKit.xcframework ] && [ -d Vendor/ghostty/zig-out/share/ghostty ] || scripts/build-ghostty.sh
[ -d Vendor/archyne/page/dist ] || scripts/build-archyne.sh

swift build -c release --product Yomi ${SWIFT_FLAGS:-}
swift build -c release --product yomi-cli ${SWIFT_FLAGS:-}
products=$(swift build -c release --show-bin-path ${SWIFT_FLAGS:-})

# Put together aside, so a failure leaves the last one alone.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
contents=$work/Yomi.app/Contents
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$products/Yomi" "$products/yomi-cli" "$contents/MacOS/"
for bundle in Bonsplit_Bonsplit MarkdownEngine_MarkdownEngineCodeBlocks SwiftMath_SwiftMath Yomi_DiagramEditor Yomi_GhosttyUI; do
  cp -R "$products/$bundle.bundle" "$contents/Resources/"
done
# The terminal's themes and terminfo. Not its shell integration: Yomi runs
# only Neovim in it, and parts of that are under the GPL.
mkdir "$contents/Resources/ghostty"
cp -R Vendor/ghostty/zig-out/share/ghostty/themes "$contents/Resources/ghostty/"
cp -R Vendor/ghostty/zig-out/share/terminfo "$contents/Resources/"

# Theirs, and those of all that's linked in. Credits.html is in About Yomi.
scripts/collect-licenses.py "$contents/Resources/Licenses"
cat > "$contents/Resources/Credits.html" <<'HTML'
<div style="font: 11px -apple-system, sans-serif; text-align: center">With Ghostty, Archyne, Mermaid, swift-markdown-engine, Bonsplit, SwiftMath and others.<br>Their licences are in Yomi.app/Contents/Resources/Licenses.</div>
HTML

# Only what comes with macOS may be linked to; anything else would be missing
# on another Mac.
for program in "$contents"/MacOS/*; do
  others=$(otool -L "$program" | tail -n +2 | awk '{ print $1 }' | grep -vE '^(/usr/lib|/System/Library)/' || true)
  if [ -n "$others" ]; then
    echo "$(basename "$program") links to libraries that aren't in the app:" >&2
    echo "$others" >&2
    exit 1
  fi
  # Where the build looked for some.
  otool -l "$program" | awk '/LC_RPATH/ { r = 1 } r && $1 == "path" { print $2; r = 0 }' | grep "^$PWD" | while read -r path; do
    install_name_tool -delete_rpath "$path" "$program" 2>/dev/null
  done
done

cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Yomi</string>
  <key>CFBundleIconFile</key><string>Yomi</string>
  <key>CFBundleIconName</key><string>Yomi</string>
  <key>CFBundleIdentifier</key><string>app.yomi.Yomi</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Yomi</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 sammoth. MIT License.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint -s "$contents/Info.plist"

xcrun actool icon/Yomi.icon --compile "$contents/Resources" --app-icon Yomi --platform macosx \
  --minimum-deployment-target 26.0 --output-partial-info-plist "$work/icon.plist" --output-format human-readable-text > "$work/actool" 2>&1 \
  && [ -f "$contents/Resources/Assets.car" ] && [ -f "$contents/Resources/Yomi.icns" ] || { cat "$work/actool" >&2; exit 1; }

sign() { codesign --force --sign "${IDENTITY:--}" ${IDENTITY:+--options runtime --timestamp} "$@"; }
sign "$contents/MacOS/yomi-cli"
sign "$work/Yomi.app"
codesign --verify --strict --deep "$work/Yomi.app"

mkdir -p "$folder"
rm -rf "$app"
mv "$work/Yomi.app" "$app"
echo "Built $app ($(du -sh "$app" | cut -f1 | tr -d ' '))"
