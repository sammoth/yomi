#!/bin/sh
# Builds the diagram editor's page (Vendor/archyne/page/dist) from the
# vendored source. Needs Node 22+ (brew install node). The first run downloads
# the packages named in package-lock.json, without running their scripts.
#   scripts/build-archyne.sh
#   scripts/build-archyne.sh test    # its own tests, too
#   scripts/build-archyne.sh if-needed  # only if it isn't there or its sources changed
set -e
cd "$(dirname "$0")/.."
sources=$(scripts/sources-hash.sh Vendor/archyne scripts/build-archyne.sh ':(exclude)*.md')
cd Vendor/archyne
stamp=node_modules/.yomi-sources
if [ "$1" = if-needed ] && [ -d page/dist ]; then
  # Without git there's no telling.
  if [ -z "$sources" ] || [ "$sources" = "$(cat "$stamp" 2>/dev/null)" ]; then exit 0; fi
  echo "The diagram editor's sources changed since its page was built."
fi
rm -f "$stamp"
if [ ! -d node_modules ] || [ package-lock.json -nt node_modules ]; then
  npm ci --ignore-scripts --no-audit --no-fund
  touch node_modules
fi
npm run build
echo "$sources" > "$stamp"
if [ "$1" = test ]; then npm test; fi
echo "Built $(pwd)/page/dist"
