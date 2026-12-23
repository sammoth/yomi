import AppKit
@testable import Bonsplit
import SwiftUI
import XCTest

/// Drags over a pane's content, given to the view AppKit would give them to.
@MainActor
final class PaneDropDestinationTests: XCTestCase {
    func testTabDroppedOnItsOwnPanesEdgeSplitsIt() throws {
        let host = try Host()
        let pane = try XCTUnwrap(host.controller.internalController.focusedPane)
        _ = host.controller.createTab(title: "Second", inPane: pane.id)
        let tab = pane.tabs[0]
        let registration = try XCTUnwrap(host.controller.internalController.tabDragTransferRegistry.register(
            TabDragTransfer(tab: Tab(from: tab), sourcePaneId: pane.id)))
        _ = host.controller.internalController.beginTabDrag(tab, from: pane.id)
        let drag = host.drag([registration.pasteboardItem], at: NSPoint(x: 580, y: 200), source: .move)

        let view = try XCTUnwrap(host.destination(for: drag))
        XCTAssertEqual(view.draggingEntered(drag), .move)
        XCTAssertTrue(view.performDragOperation(drag))

        XCTAssertEqual(host.controller.allPaneIds.count, 2)
        XCTAssertEqual(pane.tabs.map(\.title), ["Second"])
    }

    func testFilesTheHostWontOpenAreRefusedAndLeaveNoOverlay() throws {
        let host = try Host()
        host.controller.onExternalFileDrop = { _ in XCTFail("offered"); return false }
        host.controller.canOpenDroppedFiles = { _ in false }
        let drag = host.fileDrag(at: NSPoint(x: 580, y: 200))
        let view = try XCTUnwrap(host.destination(for: drag) as? PaneDropDestinationNSView)
        var zones: [DropZone?] = []
        view.onZoneChanged = { zones.append($0) }

        XCTAssertEqual(view.draggingEntered(drag), [])
        XCTAssertFalse(view.performDragOperation(drag))
        XCTAssertTrue(zones.allSatisfy { $0 == nil })
    }

    func testOverlayGoesWhenADropFails() throws {
        let host = try Host()
        host.controller.onExternalFileDrop = { _ in false }
        let drag = host.fileDrag(at: NSPoint(x: 580, y: 200))
        let view = try XCTUnwrap(host.destination(for: drag) as? PaneDropDestinationNSView)
        var zone: DropZone?
        view.onZoneChanged = { zone = $0 }

        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertEqual(zone, .right)
        XCTAssertFalse(view.performDragOperation(drag))
        XCTAssertNil(zone)
    }

    func testFilesGoToTheContentTheHostNames() throws {
        let host = try Host()
        host.controller.onExternalFileDrop = { _ in XCTFail("opened"); return true }
        let taker = Taker()
        host.controller.fileDropTarget = { _, drag in (taker, drag) }
        let drag = host.fileDrag(at: NSPoint(x: 580, y: 200))
        let view = try XCTUnwrap(host.destination(for: drag))

        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertEqual(view.draggingUpdated(drag), .copy)
        XCTAssertTrue(view.prepareForDragOperation(drag))
        XCTAssertTrue(view.performDragOperation(drag))
        view.concludeDragOperation(drag)
        view.draggingEnded(drag)
        XCTAssertEqual(taker.calls, ["entered", "updated", "updated", "prepare", "perform", "conclude", "ended"])
    }

    private final class Taker: NSView {
        var calls: [String] = []
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { calls.append("entered"); return .copy }
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { calls.append("updated"); return .copy }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { calls.append("exited") }
        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { calls.append("prepare"); return true }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { calls.append("perform"); return true }
        override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { calls.append("conclude") }
        override func draggingEnded(_ sender: any NSDraggingInfo) { calls.append("ended") }
    }

    /// Content that takes files itself, as a text view does.
    private struct Content: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.registerForDraggedTypes([.fileURL])
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    @MainActor
    private final class Host {
        let controller = BonsplitController(configuration: .init(appearance: .init(enableAnimations: false)))
        let window: NSWindow

        init() throws {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: BonsplitView(controller: controller) { _, _ in Content() } emptyPane: { _ in Color.clear })
            window.orderFrontInvisibly()
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        /// The view AppKit gives a drag to (its own private search).
        func destination(for drag: Drag) -> NSView? {
            typealias Search = @convention(c) (NSView, Selector, UnsafePointer<NSPoint>, NSSet) -> NSView?
            let selector = NSSelectorFromString("_hitTest:dragTypes:")
            guard let root = window.contentView?.superview, root.responds(to: selector) else { return nil }
            var point = drag.draggingLocation
            return unsafeBitCast(root.method(for: selector), to: Search.self)(root, selector, &point, NSSet(array: drag.draggingPasteboard.types ?? []))
        }

        func drag(_ items: [NSPasteboardWriting], at point: NSPoint, source: NSDragOperation) -> Drag {
            let pasteboard = NSPasteboard(name: .init("PaneDropDestinationTests-\(UUID().uuidString)"))
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects(items))
            return Drag(window: window, location: point, pasteboard: pasteboard, mask: source)
        }

        func fileDrag(at point: NSPoint) -> Drag { drag([URL(fileURLWithPath: "/etc/hosts") as NSURL], at: point, source: .copy) }
    }
}

private final class Drag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard
    let draggingSourceOperationMask: NSDragOperation

    init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard, mask: NSDragOperation) {
        draggingDestinationWindow = window
        draggingLocation = location
        draggingPasteboard = pasteboard
        draggingSourceOperationMask = mask
    }

    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
