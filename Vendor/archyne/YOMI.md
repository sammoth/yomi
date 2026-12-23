# Archyne, vendored into Yomi

The canvas for diagrams (`.mmd`, `.mermaid`). Upstream:
https://github.com/archyne/archyne, commit
1872e8c52169b421b87f825b1c2e0bb1d9f8e304 (1.8.0-alpha.1). MIT licensed; see
LICENSE. The packages built into the page are in THIRD-PARTY-NOTICES.md.

`scripts/build-archyne.sh` builds the page into `page/dist`, which the
`DiagramEditor` target carries and `DiagramController.swift` shows. It's ours
to change: there's no plan to track upstream closely.

## No AI, and no network

Yomi has to be allowed where apps with AI service code aren't, even code that
is switched off. So that's deleted here, not disabled, and must stay out:

- `src/ai` (Generate: OpenAI-compatible servers, cloud services, sign-in, key
  storage, the local model), its panel, settings, wording and styles, and
  its packages (`@huggingface/transformers` with ONNX, `@smithy/*`, …).
- `mcp/` and `@modelcontextprotocol/sdk`.
- `scripts/build-archyne.sh` fails if the page or `package-lock.json` names
  such a service again.

The page makes no requests: Yomi serves its files under its own URL scheme,
and the content security policy in `index.html` allows nothing else. Fetching
icons and pictures from links is gone with it.

## Left out

- The desktop app, VS Code extension, command, docs, and browser tests.
- Icon packs (logos, Azure, and so on), icon search and import. The five icons
  Mermaid itself has remain. Names from packs stay in files as written, and
  are drawn as a server.
- Languages other than English, the About dialog, the logo.

## Edits

- `src/host.ts`, `src/embed.ts`: talk to Yomi, not to a web page or VS Code.
  Each load says which file it is; undo and what's drawn stay within a file.
  A file rewritten without its layout comments keeps the layout.
- `src/store.ts`: what's drawn never replaces text that can't be read.
- `src/App.tsx`, `CommandPalette.tsx`, `Toolbar.tsx`: files, saving and
  importing are not offered; ⌘D, ⌘Y, ⌘O and ⌘S are left to Yomi.
- `src/layoutStore.ts`, `useMediaQuery.ts`, `styles.css`: the panels sit
  beside the canvas at any width, and the toolbar shows and hides them.
- `src/styles.css`, `src/render/boxModel.generated.ts` (kept in step by hand):
  Yomi's black. Previews follow the theme.
- The Mermaid theme, the first choice: its colours are in `styles.css` and
  `boxModel.generated.ts`, for Mermaid's own drawings in
  `model/mermaidTheme.ts`. Its shadows and rounded corners are in
  `render/shapes.ts`, `render/renderSvg.ts` and `ShapeNode.tsx`.
- `src/export.ts`: every export starts as the same SVG with real text;
  `DiagramPicture.swift` makes the PNG or PDF from it. (Upstream captured
  the page as a picture and put that in the PDF.)
- `src/host.ts` `remember`: preferences are kept by Yomi.
- `src/draw.ts` (new), `src/main.tsx`: opened as `index.html#draw`, the page
  only draws, for the diagrams in Markdown notes (`DiagramDrawings.swift`).
  The editor's start is in `src/editor.tsx`, which also turns off autocorrect
  in every text field.
- `src/model/mermaidTheme.ts`: the theme isn't on a line of its own, so that
  Mermaid's messages have the right line numbers.
- `src/components/editorHighlight.ts`: the colours of code in Markdown notes.
- `src/components/CanvasView.tsx`: the dots can be off, faint or strong; two fingers move the canvas; opening
  a small diagram doesn't enlarge it.

## Tests

    scripts/build-archyne.sh test
