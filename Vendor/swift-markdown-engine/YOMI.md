# MarkdownEngine, vendored into Yomi

The Markdown editor. Upstream:
https://github.com/werk-42/swift-markdown-engine, version 0.16.0, commit
8cb63c1b3f22ab61444c494a7736d67f3df4b17a. License in LICENSE.

It's a local package that Yomi's `Package.swift` depends on by path. It's
ours to change.

## Left out

`Demo/`, `media/`, `CONTRIBUTING.md`, `.github/`.

## Edits to upstream files

Fenced code can show as a picture, as `$$` formulas do. Yomi uses it for
Mermaid.

- `Services/MarkdownEditorServices.swift`: `CodeBlockRenderer`, and
  `MarkdownEditorServices.codeBlocks`.
- `Styling/MarkdownStyler+DrawnCode.swift` (new): styles such blocks; the
  message for one that can't be drawn; lines that are kept short and dim.
  `MarkdownStyler.swift` and `NativeTextViewCoordinator+Restyling.swift` pass
  it the code blocks. `appendRenderedStandaloneBlock` takes the height of the
  hidden lines.
- `NativeTextView+PictureClick.swift` (new), `NativeTextView+DragSelectBoost.swift`,
  `NativeTextViewCoordinator.swift`, `NativeTextViewWrapper.swift`:
  `onDoubleClickPicture`.
- `Tests/MarkdownEngineTests/DrawnCodeBlockTests.swift` (new).

Scroll bars can be the app's own: `ScrollersPolicy.makeScroller` in
`MarkdownEditorConfiguration.swift`, used in `NativeTextViewWrapper.swift` and
`WideTableOverlay.swift`.

A link to a path that no URL can start with, such as `Meeting:%20plan.md`, is
a link too: `MarkdownASTStyler.swift`, `styleLink`.

The text binding is for one document: `NativeTextViewWrapper.swift` hands the
coordinator the new one when `documentId` changes. Text typed right before that
goes to the old one, instead of nowhere (`NativeTextViewCoordinator+TextDelegate.swift`).

## Tests

    swift test --package-path Vendor/swift-markdown-engine

Two fail in the upstream version as well (on macOS 27.3): "bare URLs and
emails autolink", and "Display mode typesets block formulas separately".
