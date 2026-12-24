#!/bin/sh
# Builds GhosttyKit.xcframework (Ghostty's core: terminal emulation, Metal
# renderer, PTY, input) from the vendored source, for this Mac only.
# Needs Zig 0.17+ (brew install zig). The first run downloads Ghostty's
# dependencies and takes a few minutes; later runs are incremental.
#   scripts/build-ghostty.sh            # ReleaseFast
#   OPTIMIZE=Debug scripts/build-ghostty.sh
#   scripts/build-ghostty.sh if-needed  # only if it isn't there or its sources changed
set -e
# The version is given as Ghostty would otherwise take it from git, and refuse
# to build a commit with one of Yomi's tags.
cd "$(dirname "$0")/.."
# The app's Swift in macos/ is built with Yomi.
sources="${OPTIMIZE:-ReleaseFast} $(scripts/sources-hash.sh Vendor/ghostty scripts/build-ghostty.sh ':(exclude)Vendor/ghostty/macos' ':(exclude)*.md')"
cd Vendor/ghostty
# In a folder that build.yml keeps between runs.
stamp=zig-out/share/yomi-sources
if [ "$1" = if-needed ] && [ -d macos/GhosttyKit.xcframework ] && [ -d zig-out/share/ghostty ]; then
  # Without git there's no telling.
  if [ "$sources" = "${sources% *} " ] || [ "$sources" = "$(cat "$stamp" 2>/dev/null)" ]; then exit 0; fi
  echo "Ghostty's sources changed since it was built."
fi
rm -f "$stamp"
zig build \
  -Dversion-string="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' build.zig.zon)" \
  -Demit-xcframework=true \
  -Demit-macos-app=false \
  -Dxcframework-target=native \
  -Doptimize="${OPTIMIZE:-ReleaseFast}"
echo "$sources" > "$stamp"
echo "Built $(pwd)/macos/GhosttyKit.xcframework"
