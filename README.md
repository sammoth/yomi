<p align="center">
  <img src="icon/Yomi.icon/Assets/icon.png" width="128" alt="Yomi icon">
</p>

<p align="center">macOS notes app over plain folders of files.</p>

- Markdown, text, RTF, PDFs, HTML, and Mermaid diagrams
- tabs, split panes, wiki-style links, backlinks, and hover previews
- embedded Neovim mode running inside Ghostty
- search across notes, plus text inside images and PDFs
- optional git history, diffs, auto-commit, and sync
- `yomi` CLI for opening, searching, and scripting notes from tools and agents

<p align="center">
  <img src="assets/screenshot.png" alt="Screenshot">
</p>

## Build

Requires macOS 26+, Swift 6.2, Zig 0.17+, and Node 22+.

```sh
make app
```

This builds `build/Yomi.app`

To install the app and link the `yomi` CLI (link after moving it, since it's a symlink):

```sh
mv build/Yomi.app /Applications/
APP=/Applications/Yomi.app scripts/install-cli.sh
```
