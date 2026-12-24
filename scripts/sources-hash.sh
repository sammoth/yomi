#!/bin/sh
# Prints a hash of all the files in some paths as they are now, but for those
# git ignores, to tell whether what was built from them is out of date. Prints
# nothing outside a git repository.
#   scripts/sources-hash.sh <path>…    # from the top folder
cd "$(dirname "$0")/.."
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
files=$(git ls-files -co --exclude-standard -- "$@" | while IFS= read -r file; do
  if [ -f "$file" ]; then echo "$file"; fi
done)
{ echo "$files"; echo "$files" | git hash-object --stdin-paths; } | git hash-object --stdin
