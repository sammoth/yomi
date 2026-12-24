#!/bin/sh
# Builds GhosttyKit.xcframework (Ghostty's core: terminal emulation, Metal
# renderer, PTY, input) from the vendored source, for this Mac only.
# Needs Zig 0.17+ (brew install zig). The first run downloads Ghostty's
# dependencies and takes a few minutes; later runs are incremental.
#   scripts/build-ghostty.sh            # ReleaseFast
#   OPTIMIZE=Debug scripts/build-ghostty.sh
set -e
# The version is given as Ghostty would otherwise take it from git, and refuse
# to build a commit with one of Yomi's tags.
cd "$(dirname "$0")/../Vendor/ghostty"
zig build \
  -Dversion-string="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' build.zig.zon)" \
  -Demit-xcframework=true \
  -Demit-macos-app=false \
  -Dxcframework-target=native \
  -Doptimize="${OPTIMIZE:-ReleaseFast}"
echo "Built $(pwd)/macos/GhosttyKit.xcframework"
