import AppKit
import XCTest
@testable import Bonsplit

/// Yomi's additions: a tab menu limited to chosen actions, and an accent colour.
final class TabContextMenuActionsTests: XCTestCase {
    @MainActor
    private func menu(_ allowed: Set<TabContextAction>?) -> NSMenu {
        let state = TabContextMenuState(
            isPinned: false, isUnread: false, isBrowser: false, isAudioMuted: false, isTerminal: false,
            hasCustomTitle: false, canCloseToLeft: true, canCloseToRight: true, canCloseOthers: true,
            canMoveToNewWorkspace: true, canMoveToLeftPane: false, canMoveToRightPane: false,
            forkConversationDefaultAction: .forkConversationRight, isZoomed: false, hasSplits: true, shortcuts: [:])
        let snapshot = TabContextMenuSnapshot(
            tabId: UUID(), state: state,
            moveDestinationsProvider: { [TabContextMoveDestination(id: "a", title: "A")] },
            forkConversationAvailabilityProvider: { .available },
            allowedActions: allowed)
        return TabContextMenuBuilder.makeMenu(snapshot: snapshot, target: TabContextMenuActionTarget())
    }

    @MainActor
    func testOnlyAllowedActionsWithTidySeparators() {
        let titles = menu([.close, .closeOthers, .toggleZoom]).items.map { $0.isSeparatorItem ? "-" : $0.title }
        XCTAssertEqual(titles, ["Close Tab", "Close Other Tabs", "-", "Zoom Pane"])
    }

    @MainActor
    func testMoveSubmenuKeepsOnlyHostDestinations() {
        let items = menu([.move]).items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.submenu?.items.map(\.title), ["A"])
    }

    @MainActor
    func testMovingToPanesAndWindowsIsForAnyTabWhenAllowed() {
        XCTAssertEqual(menu([.moveToLeftPane, .moveToRightPane, .moveToNewWindow]).items.map(\.title),
                       ["Move to Left Pane", "Move to Right Pane", "Move to New Window"])
        XCTAssertFalse(menu(nil).items.contains { $0.title == "Move to New Window" })
    }

    @MainActor
    func testUnrestrictedByDefault() {
        XCTAssertNil(BonsplitConfiguration().tabContextMenuActions)
        XCTAssertGreaterThan(menu(nil).items.count, 10)
    }

    @MainActor
    func testAccentHex() {
        var appearance = BonsplitConfiguration.Appearance()
        XCTAssertNil(TabBarColors.accent(for: appearance))
        appearance.chromeColors.accentHex = "#FFFFFF"
        XCTAssertNotNil(TabBarColors.accent(for: appearance))
    }
}
