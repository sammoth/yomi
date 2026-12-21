#!/bin/sh
# Spreads modification dates over the sample notes so the sidebar's order
# and date labels (time today, "Yesterday", weekday, full date) can be
# checked. Copying or cloning resets them; rerun this afterwards.
#   scripts/sample-dates.sh [folder]   (default: Samples)
set -e
cd "${1:-$(dirname "$0")/../Samples}"

ago() { # ago <offset like -2H or -3d> <file>...
  offset=$1; shift
  stamp=$(date -v"$offset" +%Y%m%d%H%M)
  for f in "$@"; do [ -e "$f" ] && touch -t "$stamp" "$f"; done
}

ago -10M "Start here.md"
ago -1H  "Projects/Yomi/Plan.md" "Journal/2026/2026-12-21.md"
ago -3H  "Inbox/Quick thought.md" "Projects/Yomi/Roadmap.md"
ago -1d  "Inbox/Groceries.md" "Journal/2026/2026-12-20.md" "Reading/Lighthouse keepers.md"
ago -2d  "Projects/Yomi/Meeting notes.txt" "Reading/Tidal energy.html"
ago -4d  "Recipes/Sourdough.rtf" "Recipes/Shakshuka.rtfd" "Inbox/Untitled.md"
ago -5d  "Journal/2026/2026-12-16.md" "Projects/Garden/Plan.md" "Inbox/Front matter first.md"
ago -12d "Reading/The sea around us.md" "Recipes/Pancakes.html" "Reference/Code snippets.md"
ago -30d "Reference/Unicode — café, 日本語, 🌊.md" "Reference/Keyboard shortcuts.txt" "Reference/Long note.md"
ago -48d "Journal/2026/2026-11-03.md" "Recipes/Old family recipe.docx"
ago -90d "features.md" "Linked Note.md"
echo "Dates set in $(pwd)"
