#!/bin/sh
# Builds the diagram editor's page (Vendor/archyne/page/dist) from the
# vendored source. Needs Node 22+ (brew install node). The first run downloads
# the packages named in package-lock.json, without running their scripts.
#   scripts/build-archyne.sh
#   scripts/build-archyne.sh test    # its own tests, too
set -e
cd "$(dirname "$0")/../Vendor/archyne"
if [ ! -d node_modules ] || [ package-lock.json -nt node_modules ]; then
  npm ci --ignore-scripts --no-audit --no-fund
  touch node_modules
fi
npm run build
if [ "$1" = test ]; then npm test; fi
echo "Built $(pwd)/page/dist"
