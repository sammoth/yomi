#!/bin/sh
# Links the `yomi` command, for use in a terminal and by agents: see
# `yomi help`. It asks the Yomi built next to it, so build that too.
#   scripts/install-cli.sh             # into ~/.local/bin
#   scripts/install-cli.sh <folder>
#   CONFIGURATION=release scripts/install-cli.sh
#   APP=/Applications/Yomi.app scripts/install-cli.sh    # the one in the app
set -e
# From where it's run, and links need full paths.
full() { case $1 in /*) echo "$1" ;; *) echo "$PWD/$1" ;; esac; }
folder=$(full "${1:-$HOME/.local/bin}")
if [ -n "$APP" ]; then APP=$(full "$APP"); fi
cd "$(dirname "$0")/.."
configuration=${CONFIGURATION:-debug}
if [ -n "$APP" ]; then
  program="$APP/Contents/MacOS/yomi-cli"
  [ -x "$program" ] || { echo "There's no $program." >&2; exit 1; }
else
  swift build -c "$configuration"
  program="$(swift build -c "$configuration" --show-bin-path)/yomi-cli"
fi
if [ -e "$folder/yomi" ] && [ ! -L "$folder/yomi" ]; then
  echo "$folder/yomi is something else; nothing was changed." >&2
  exit 1
fi
mkdir -p "$folder"
ln -sfn "$program" "$folder/yomi"
echo "Linked $folder/yomi to $program"
echo "To tell agents about it: yomi skill --install"
