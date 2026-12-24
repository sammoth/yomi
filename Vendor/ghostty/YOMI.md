# Ghostty, vendored into Yomi

Upstream: https://github.com/ghostty-org/ghostty, tag `v1.4.0`
(commit 83fb95624b0439ee660c2679b43b38c8b63769cd). MIT licensed; see LICENSE.

## Left out

`test/`, `images/`, `flatpak/`, `snap/`, `nix/`, `.github/`, `example/`,
`macos/Assets.xcassets`, `macos/Ghostty.xcodeproj`, `macos/Tests`,
`macos/GhosttyUITests`, and the Nix files (`flake.nix`, `flake.lock`,
`default.nix`, `shell.nix`).

## How Yomi uses it

- `scripts/build-ghostty.sh` builds `macos/GhosttyKit.xcframework` (the Zig
  core: terminal emulation, Metal renderer, PTY, input) and `zig-out/share`
  (themes, shell integration, terminfo). Both are git-ignored.
- `Package.swift` compiles Ghostty's macOS Swift code in place as the
  `GhosttyUI` module: `macos/Sources/Ghostty`, `macos/Sources/Helpers`, and a
  few files from `macos/Sources/Features` (listed there). The Objective-C
  helpers are the `GhosttyObjC` target.
- `macos/Sources/Yomi/` is Yomi's own code: stand-ins for parts of Ghostty's
  app that the reused code refers to (`YomiShims.swift`) and the public
  `GhosttyTerminal` class Yomi embeds (`GhosttyTerminal.swift`).

## Edits to upstream files

All marked `// Yomi:`; `grep -rn "// Yomi:" macos/Sources` lists them.

- Files that relied on Ghostty's Objective-C bridging header (SwiftPM has
  none) gained an `import AppKit` / `import Foundation` / `import SwiftUI` /
  `import GhosttyObjC` line.
- `Ghostty/GhosttyPackageMeta.swift`, `Features/Secure Input/SecureInput.swift`:
  fall back to a fixed logger subsystem when there's no bundle identifier
  (`swift run` builds have none).
- `Ghostty/Surface View/SurfaceView_AppKit.swift`, `Ghostty/Ghostty.App.swift`:
  skip `UNUserNotificationCenter` (desktop notifications) when there's no
  bundle identifier, since it throws for unbundled apps.
- `Ghostty/Surface View/SurfaceView_AppKit.swift`: `focusClickPassesThrough`
  (set by GhosttyTerminal). Ghostty swallows the click that focuses a
  terminal, to move focus between splits; with one embedded terminal that
  click should reach the program.
- `Ghostty/Surface View/SurfaceScrollView.swift`: the scroll bar comes from
  `GhosttyTerminal.makeScroller`, if set.

## Updating

Copy the new release over this folder with the same exclusions, re-apply the
edits above (the import lines can be re-added by finding Swift files without
a Foundation-level import), rebuild with `scripts/build-ghostty.sh`, then fix
whatever `swift build` reports in `macos/Sources/Yomi/`.
