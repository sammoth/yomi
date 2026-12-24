# Bonsplit, vendored into Yomi

Tabs and split panes. Upstream: https://github.com/manaflow-ai/bonsplit (a
fork of https://github.com/almonk/bonsplit), commit
51d924b0b4d461da7fef3360bdfe8feaf9664ac1. MIT licensed; see LICENSE.

It's a local package that Yomi's `Package.swift` depends on by path. It's
ours to change: there's no plan to track upstream closely.

## Left out

`www/`, `Example/`, `.github/`, `.gitignore`.

## Edits to upstream files

- `Public/DebugEventLog.swift`: writes a log only when `BONSPLIT_DEBUG_LOG`
  names a file (debug builds always wrote one in /tmp).
- `Public/BonsplitConfiguration.swift`: `tabContextMenuActions` limits which
  items a tab's context menu offers (nil: all); `ChromeColors.accentHex` sets
  the accent color.
- `Internal/Styling/TabBarColors.swift`, `Internal/Views/TabBarView.swift`,
  `Internal/Views/PaneContainerView.swift`: use that accent for the selected
  tab's line (dimmed in unfocused panes) and the drop indicators.
- `Internal/Views/PaneContainerView.swift`: a click in a pane's content goes
  through `BonsplitController.focusPane`, so the delegate hears about it.
- `Internal/Views/PaneDropDestination.swift` (new), `PaneContainerView.swift`:
  drags over a pane's content go to an AppKit view instead of SwiftUI's
  `onDrop`, which never saw tab drags (their type has to be declared in an
  Info.plist) and left its overlay up after a refused drop.
- `Internal/Views/TabBarDropDestinationNSView.swift`: takes files from a source
  that only offers a move, as the sidebar's folder tree does.
- `Public/BonsplitController.swift`, `Internal/Views/TabBarDropHandler.swift`:
  `canOpenDroppedFiles` refuses files while they're dragged; `fileDropTarget`
  hands a file drag, or a stand-in for it, to a view in the content.
- `Internal/Views/TabContextMenuPresenter.swift`, `TabItemView.swift`: the
  context menu limit; Move to New Window, and Move to Left/Right Pane for any
  tab when the host allows them, not only terminals.
- `Internal/Controllers/TabDragSessionSource.swift`,
  `SplitViewController+TabDrag.swift`, `Public/BonsplitController.swift`:
  `onTabDragEnd` says when a tab drag is over, and where it was let go if
  nothing took it, so a tab can be dragged out into a window.
- `Internal/Models/TabItem.swift`, `Public/BonsplitController.swift`,
  `Internal/Views/TabItemView.swift`, `Internal/Styling/TabBarColors.swift`:
  `updateTab` takes a color for a tab's symbol, `iconColorHex`.
- `Internal/Views/TabBarView.swift`: the action buttons (new tab, splits) show
  a flat capsule under the pointer and while pressed; the tabs' numbers
  go with ⌘, not ⌃, and show only while that's held.
- Tests show their windows invisibly (`InvisibleWindow.swift`), so a run
  doesn't cover the screen.

## Tests

    cd Vendor/bonsplit
    swift build --build-tests
    xcrun xctest .build/debug/BonsplitTests.xctest

They need real pasteboards, so they fail in a sandbox.
`testTranslatedDestinationHitTestsInSuperviewCoordinates` fails in the
unmodified fork too.
