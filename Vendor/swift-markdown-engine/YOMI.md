# MarkdownEngine, vendored into Yomi

The Markdown editor. Upstream:
https://github.com/werk-42/swift-markdown-engine, version 0.16.0, commit
8cb63c1b3f22ab61444c494a7736d67f3df4b17a. License in LICENSE.

It's a local package that Yomi's `Package.swift` depends on by path. It's
ours to change.

## Left out

`Demo/`, `media/`, `CONTRIBUTING.md`, `.github/`.

## Edits to upstream files

None yet.

## Tests

    swift test --package-path Vendor/swift-markdown-engine
