import AppKit
import SwiftUI

/// Takes tabs and files dragged over a pane's content.
///
/// AppKit, not SwiftUI's `onDrop`: that finds a drag's types by looking them
/// up in the system, which only knows the tab type in an app whose Info.plist
/// declares it. It also can't pass a drag on to the content underneath.
struct PaneDropDestinationView: NSViewRepresentable {
    let handler: UnifiedPaneDropDelegate
    let onZoneChanged: (DropZone?) -> Void

    func makeNSView(context: Context) -> PaneDropDestinationNSView {
        let view = PaneDropDestinationNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PaneDropDestinationNSView, context: Context) {
        view.handler = handler
        view.onZoneChanged = onZoneChanged
    }
}

final class PaneDropDestinationNSView: NSView {
    var handler: UnifiedPaneDropDelegate?
    var onZoneChanged: ((DropZone?) -> Void)?
    /// The content view that has the drag now, if it isn't for the pane.
    private weak var target: NSView?
    /// The drag as the target sees it.
    private var targetDrag: (any NSDraggingInfo)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([TabDragTransferRegistry.pasteboardType, .fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    /// Clicks go to the content; drags find this view regardless.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { update(sender) }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onZoneChanged?(nil)
        leaveTarget(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard update(sender) != [] else { return false }
        return target?.prepareForDragOperation(targetDrag ?? sender) ?? true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        // Cleared whether or not the drop is taken.
        defer { onZoneChanged?(nil) }
        if let target { return target.performDragOperation(targetDrag ?? sender) }
        return handler?.performDrop(from: sender.draggingPasteboard, at: location(of: sender)) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        onZoneChanged?(nil)
        target?.concludeDragOperation(targetDrag ?? sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onZoneChanged?(nil)
        // NSView doesn't have this one, so the target might not.
        if let target, target.responds(to: #selector(NSDraggingDestination.draggingEnded(_:))) { target.draggingEnded(targetDrag ?? sender) }
        target = nil
        targetDrag = nil
    }

    private func location(of sender: any NSDraggingInfo) -> CGPoint {
        convert(sender.draggingLocation, from: nil)
    }

    private func update(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let handler else { return [] }
        if handler.shouldHandleFileDrop(sender.draggingPasteboard),
           let (view, drag) = handler.bonsplitController.fileDropTarget?(handler.pane.id, sender) {
            onZoneChanged?(nil)
            if view === target {
                targetDrag = drag
                return allowed(view.draggingUpdated(drag), by: sender)
            }
            leaveTarget(sender)
            target = view
            targetDrag = drag
            return allowed(view.draggingEntered(drag), by: sender)
        }
        leaveTarget(sender)
        guard let proposal = handler.proposal(for: sender.draggingPasteboard, at: location(of: sender)) else {
            onZoneChanged?(nil)
            return []
        }
        onZoneChanged?(proposal.zone)
        return allowed(proposal.operation, by: sender)
    }

    /// `operation`, or another the source offers: AppKit refuses the drop
    /// otherwise, and the sidebar's folder tree only offers a move.
    private func allowed(_ operation: NSDragOperation, by sender: any NSDraggingInfo) -> NSDragOperation {
        let mask = sender.draggingSourceOperationMask
        if operation == [] || mask.contains(operation) { return operation }
        return [.copy, .move, .link, .generic].first { mask.contains($0) } ?? []
    }

    private func leaveTarget(_ sender: (any NSDraggingInfo)?) {
        target?.draggingExited(targetDrag ?? sender)
        target = nil
        targetDrag = nil
    }
}
