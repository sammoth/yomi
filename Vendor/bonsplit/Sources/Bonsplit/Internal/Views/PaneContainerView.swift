import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Drop zone positions for creating splits
public enum DropZone: Equatable {
    case center
    case left
    case right
    case top
    case bottom

    var orientation: SplitOrientation? {
        switch self {
        case .left, .right: return .horizontal
        case .top, .bottom: return .vertical
        case .center: return nil
        }
    }

    var insertsFirst: Bool {
        switch self {
        case .left, .top: return true
        default: return false
        }
    }
}

// MARK: - Environment key for portal-hosted views

/// Environment key so portal-hosted content (e.g. terminal surfaces rendered
/// above SwiftUI via an AppKit portal) can read the active drop zone and show
/// their own overlay, since the SwiftUI placeholder is hidden behind the portal.
private struct ActiveDropZoneKey: EnvironmentKey {
    static let defaultValue: DropZone? = nil
}

public extension EnvironmentValues {
    var paneDropZone: DropZone? {
        get { self[ActiveDropZoneKey.self] }
        set { self[ActiveDropZoneKey.self] = newValue }
    }
}

private struct PaneDropPlaceholderOverlay: View {
    let zone: DropZone?
    let size: CGSize

    var accent: Color = .accentColor
    private var placeholderColor: Color { accent.opacity(0.25) }
    private var borderColor: Color { accent }
    private let padding: CGFloat = 4

    var body: some View {
        let frame = overlayFrame(for: zone, in: size)

        RoundedRectangle(cornerRadius: 8)
            .fill(placeholderColor)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(borderColor, lineWidth: 2)
            )
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .opacity(zone != nil ? 1 : 0)
            .animation(.spring(duration: 0.25, bounce: 0.15), value: zone)
    }

    private func overlayFrame(for zone: DropZone?, in size: CGSize) -> CGRect {
        switch zone {
        case .center, .none:
            return CGRect(
                x: padding,
                y: padding,
                width: size.width - padding * 2,
                height: size.height - padding * 2
            )
        case .left:
            return CGRect(
                x: padding,
                y: padding,
                width: size.width / 2 - padding,
                height: size.height - padding * 2
            )
        case .right:
            return CGRect(
                x: size.width / 2,
                y: padding,
                width: size.width / 2 - padding,
                height: size.height - padding * 2
            )
        case .top:
            return CGRect(
                x: padding,
                y: padding,
                width: size.width - padding * 2,
                height: size.height / 2 - padding
            )
        case .bottom:
            return CGRect(
                x: padding,
                y: size.height / 2,
                width: size.width - padding * 2,
                height: size.height / 2 - padding
            )
        }
    }
}

struct PaneDropInteractionContainer<Content: View, DropLayer: View>: View {
    let activeDropZone: DropZone?
    let accent: Color
    let content: Content
    let dropLayer: (CGSize) -> DropLayer

    init(
        activeDropZone: DropZone?,
        accent: Color = .accentColor,
        @ViewBuilder content: () -> Content,
        @ViewBuilder dropLayer: @escaping (CGSize) -> DropLayer
    ) {
        self.activeDropZone = activeDropZone
        self.accent = accent
        self.content = content()
        self.dropLayer = dropLayer
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size

            content
                .frame(width: size.width, height: size.height)
                .overlay {
                    dropLayer(size)
                }
                .overlay(alignment: .topLeading) {
                    PaneDropPlaceholderOverlay(zone: activeDropZone, size: size, accent: accent)
                        .allowsHitTesting(false)
                }
        }
        .clipped()
    }
}

/// Container for a single pane with its tab bar and content area
struct PaneContainerView<Content: View, EmptyContent: View>: View {
    @Environment(BonsplitController.self) private var bonsplitController

    @Bindable var pane: PaneState
    @Bindable var controller: SplitViewController
    let contentBuilder: (TabItem, PaneID) -> Content
    let emptyPaneBuilder: (PaneID) -> EmptyContent
    var showSplitButtons: Bool = true
    var tabBarVisibility: TabBarVisibility = .always
    var contentViewLifecycle: ContentViewLifecycle = .recreateOnSwitch

    @State private var activeDropZone: DropZone?

    private var isFocused: Bool {
        controller.focusedPaneId == pane.id
    }

    private var isTabDragActive: Bool {
        controller.tabDragSession != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if tabBarVisibility.showsTabBar(tabCount: pane.tabs.count) {
                TabBarView(
                    pane: pane,
                    isFocused: isFocused,
                    showSplitButtons: showSplitButtons
                )
            }

            // Content area with drop zones
            contentAreaWithDropZones
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Clear drop state when drag ends elsewhere (cancelled, dropped in another pane, etc.)
        .onChange(of: controller.tabDragSession?.generation) { _, newValue in
#if DEBUG
            dlog(
                "pane.dragState pane=\(pane.id.id.uuidString.prefix(5)) " +
                "tabDragSession=\(newValue != nil ? 1 : 0) " +
                "dropHit=\(isTabDragActive ? 1 : 0)"
            )
#endif
            if newValue == nil {
                activeDropZone = nil
            }
        }
        .onChange(of: activeDropZone) { oldValue, newValue in
#if DEBUG
            let oldZone = oldValue.map { String(describing: $0) } ?? "none"
            let newZone = newValue.map { String(describing: $0) } ?? "none"
            let selected = pane.selectedTab ?? pane.tabs.first
            let icon = selected?.icon ?? "nil"
            dlog(
                "pane.overlayZone pane=\(pane.id.id.uuidString.prefix(5)) " +
                "old=\(oldZone) new=\(newZone) selectedIcon=\(icon)"
            )
#endif
        }
    }

    // MARK: - Content Area with Drop Zones

    @ViewBuilder
    private var contentAreaWithDropZones: some View {
        PaneDropInteractionContainer(
            activeDropZone: activeDropZone,
            accent: TabBarColors.dropIndicator(for: bonsplitController.configuration.appearance)
        ) {
            contentArea
        } dropLayer: { size in
            // Drop zones layer (above content, receives drops and taps)
            dropZonesLayer(size: size)
        }
    }

    // MARK: - Content Area

    @ViewBuilder
    private var contentArea: some View {
        Group {
            if pane.tabs.isEmpty {
                emptyPaneView
            } else {
                switch contentViewLifecycle {
                case .recreateOnSwitch:
                    // Original behavior: only render selected tab
                    //
                    // `selectedTabId` can be transiently nil (or point at a tab that is being moved/closed)
                    // during rapid split/tab mutations. Rendering nothing for a single SwiftUI update causes
                    // a visible blank flash. If we have tabs, always render a stable fallback.
                    if let selectedTab = pane.selectedTab ?? pane.tabs.first {
                        contentBuilder(selectedTab, pane.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            // When the content is an NSViewRepresentable (e.g. WKWebView), it can
                            // sit above SwiftUI overlays and swallow drop events. During tab drags,
                            // disable hit testing for the content so our dropZonesLayer reliably
                            // receives the drag/drop interaction.
                            .allowsHitTesting(!isTabDragActive)
                            // Tab selection is often driven by `withAnimation` in the tab bar;
                            // don't crossfade the content when switching tabs.
                            .transition(.identity)
                            .transaction { tx in
                                tx.animation = nil
                            }
                    }

                case .keepAllAlive:
                    // macOS-like behavior: keep all tab views in hierarchy
                    let effectiveSelectedTabId = pane.selectedTabId ?? pane.tabs.first?.id
                    ZStack {
                        ForEach(pane.tabs) { tab in
                            contentBuilder(tab, pane.id)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .opacity(tab.id == effectiveSelectedTabId ? 1 : 0)
                                .allowsHitTesting(!isTabDragActive && tab.id == effectiveSelectedTabId)
                        }
                    }
                    // Prevent SwiftUI from animating Metal-backed views during tab moves.
                    // This avoids blank content when GhosttyKit terminals are snapshotted.
                    .transaction { tx in
                        tx.disablesAnimations = true
                    }
                }
            }
        }
        // Ensure a tab switch doesn't implicitly animate other animatable properties in this subtree.
        .animation(nil, value: pane.selectedTabId)
        // Expose the active drop zone to portal-hosted content so it can render
        // its own overlay above the AppKit surface.
        .environment(\.paneDropZone, activeDropZone)
    }

    // MARK: - Drop Zones Layer

    @ViewBuilder
    private func dropZonesLayer(size: CGSize) -> some View {
        // Keep tap-to-focus and drag-drop routing as separate layers.
        //
        // Why: SwiftUI state propagation for `isTabDragActive` can lag behind the
        // actual AppKit drag lifecycle (especially over portal-hosted terminals),
        // causing a drag to start while this view is still non-hit-testable.
        // The drop layer therefore stays always available for `.tabTransfer`.
        ZStack {
            Color.clear
                .onTapGesture {
#if DEBUG
                    dlog("pane.focus pane=\(pane.id.id.uuidString.prefix(5))")
#endif
                    bonsplitController.focusPane(pane.id)
                }
                .allowsHitTesting(!isTabDragActive)

            PaneDropDestinationView(
                handler: UnifiedPaneDropDelegate(
                    size: size,
                    pane: pane,
                    controller: controller,
                    bonsplitController: bonsplitController
                ),
                onZoneChanged: { zone in
                    if activeDropZone != zone { activeDropZone = zone }
                }
            )
        }
    }

    // MARK: - Empty Pane View

    @ViewBuilder
    private var emptyPaneView: some View {
        emptyPaneBuilder(pane.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Unified Pane Drop Delegate

/// What a drag over a pane's content does. `PaneDropDestinationNSView` asks it
/// as the drag moves and drops; locations are from the pane's top left.
@MainActor
struct UnifiedPaneDropDelegate {
    let size: CGSize
    let pane: PaneState
    let controller: SplitViewController
    let bonsplitController: BonsplitController

    // Calculate zone based on position within the view
    private func zoneForLocation(_ location: CGPoint) -> DropZone {
        let edgeRatio: CGFloat = 0.25
        let horizontalEdge = max(80, size.width * edgeRatio)
        let verticalEdge = max(80, size.height * edgeRatio)

        // Check edges first (left/right take priority at corners)
        if location.x < horizontalEdge {
            return .left
        } else if location.x > size.width - horizontalEdge {
            return .right
        } else if location.y < verticalEdge {
            return .top
        } else if location.y > size.height - verticalEdge {
            return .bottom
        } else {
            return .center
        }
    }

    private func effectiveZone(for pasteboard: NSPasteboard, at location: CGPoint) -> DropZone {
        let defaultZone = zoneForLocation(location)
        guard !shouldHandleFileDrop(pasteboard, zone: defaultZone) else {
            return defaultZone
        }
        guard let dragSession = controller.tabDragSession else {
            return defaultZone
        }
        guard let adjacentPaneMoveZone = adjacentPaneMoveZone(
            for: dragSession.tab,
            sourcePaneId: dragSession.sourcePaneId,
            defaultZone: defaultZone
        ) else {
            return defaultZone
        }
        return adjacentPaneMoveZone
    }

    private func adjacentPaneMoveZone(
        for draggedTab: TabItem,
        sourcePaneId: PaneID,
        defaultZone: DropZone
    ) -> DropZone? {
        guard draggedTab.kind == "terminal",
              sourcePaneId != pane.id else {
            return nil
        }
        if defaultZone == .left,
           bonsplitController.adjacentPane(to: sourcePaneId, direction: .right) == pane.id {
            // Preserve the outer edge as a split affordance while treating the shared edge
            // between adjacent panes as "drop into this pane".
            return .center
        }
        if defaultZone == .right,
           bonsplitController.adjacentPane(to: sourcePaneId, direction: .left) == pane.id {
            return .center
        }
        return nil
    }

    /// Where a drag at `location` would go and how; nil if it can't drop here.
    func proposal(for pasteboard: NSPasteboard, at location: CGPoint) -> (zone: DropZone, operation: NSDragOperation)? {
        // Reject drops on inactive workspaces whose views are kept alive in a ZStack.
        guard controller.isInteractive else { return nil }
        let zone = effectiveZone(for: pasteboard, at: location)
        if shouldHandleFileDrop(pasteboard, zone: zone) {
            let urls = Self.fileURLs(from: pasteboard)
            guard Self.acceptsFileDrop(
                zone: zone,
                hasExternalFileDropHandler: bonsplitController.onExternalFileDrop != nil,
                hasLegacyFileDropHandler: controller.onFileDrop != nil
            ), !urls.isEmpty, bonsplitController.canOpenDroppedFiles?(urls) ?? true else { return nil }
            return (zone, .copy)
        }
        guard Self.hasTabTransfer(pasteboard),
              permitsTabTransfer(hasTabTransfer: true, zone: zone),
              // Local drags use in-memory state. External ones must present a
              // capability owned by a live source in this process.
              controller.tabDragSession != nil || resolveTransfer(from: pasteboard) != nil else { return nil }
        return (zone, .move)
    }

    func performDrop(from pasteboard: NSPasteboard, at location: CGPoint) -> Bool {
        guard let zone = proposal(for: pasteboard, at: location)?.zone else { return false }
#if DEBUG
        dlog(
            "pane.drop pane=\(pane.id.id.uuidString.prefix(5)) zone=\(zone) " +
            "source=\(controller.tabDragSession?.sourcePaneId.id.uuidString.prefix(5) ?? "nil") " +
            "hasDrag=\(controller.tabDragSession != nil ? 1 : 0)"
        )
#endif
        if shouldHandleFileDrop(pasteboard, zone: zone) {
            return performFileDrop(from: pasteboard, zone: zone)
        }
        if let dragSession = controller.tabDragSession {
            return performLocalTabDrop(dragSession, zone: zone, pasteboard: pasteboard)
        }
        guard let transfer = resolveTransfer(from: pasteboard),
              let destination = destination(for: zone) else { return false }
        let request = BonsplitController.ExternalTabDropRequest(
            tabId: transfer.tab.id,
            sourcePaneId: transfer.sourcePaneId,
            destination: destination
        )
        let handled = bonsplitController.onExternalTabDrop?(request) ?? false
        if handled {
            // Revoke destination routing without releasing the native
            // source; its `endedAt` callback owns terminal cleanup.
            controller.tabDragTransferRegistry.finish(from: pasteboard)
        }
        return handled
    }

    /// Applies a live in-controller tab drop and completes its native source.
    func performLocalTabDrop(
        _ dragSession: TabDragSession,
        zone: DropZone,
        pasteboard: NSPasteboard = NSPasteboard(name: .drag)
    ) -> Bool {
        let draggedTab = dragSession.tab
        let sourcePaneId = dragSession.sourcePaneId
        let handled: Bool

        if zone == .center {
            if sourcePaneId != pane.id {
                var moved = false
                withTransaction(Transaction(animation: nil)) {
                    moved = bonsplitController.moveTab(
                        TabID(id: draggedTab.id),
                        toPane: pane.id,
                        atIndex: nil
                    )
                }
                handled = moved
            } else {
                handled = true
            }
        } else if let orientation = zone.orientation {
#if DEBUG
            dlog(
                "pane.drop.splitRequest targetPane=\(pane.id.id.uuidString.prefix(5)) " +
                "sourcePane=\(sourcePaneId.id.uuidString.prefix(5)) zone=\(zone) " +
                "orientation=\(orientation) insertFirst=\(zone.insertsFirst ? 1 : 0) " +
                "draggedTab=\(draggedTab.id.uuidString.prefix(5))"
            )
#endif
            let newPaneId = bonsplitController.splitPane(
                pane.id,
                orientation: orientation,
                movingTab: TabID(id: draggedTab.id),
                insertFirst: zone.insertsFirst
            )
#if DEBUG
            dlog(
                "pane.drop.splitResult targetPane=\(pane.id.id.uuidString.prefix(5)) " +
                "newPane=\(newPaneId?.id.uuidString.prefix(5) ?? "nil")"
            )
#endif
            handled = newPaneId != nil
        } else {
            handled = false
        }

        guard handled else { return false }
        controller.clearTabDragState()
        // The accepted drop only revokes routing. Native source ownership ends
        // when AppKit calls the source's `endedAt` callback.
        controller.tabDragTransferRegistry.finish(from: pasteboard)
        return true
    }

    nonisolated static func acceptsFileDrop(
        zone: DropZone,
        hasExternalFileDropHandler: Bool,
        hasLegacyFileDropHandler: Bool
    ) -> Bool {
        if hasExternalFileDropHandler {
            return true
        }
        guard hasLegacyFileDropHandler else {
            return false
        }
        return zone == .center
    }

    nonisolated static func acceptedDropZone(
        _ zone: DropZone,
        isFileDropOnly: Bool,
        hasExternalFileDropHandler: Bool,
        hasLegacyFileDropHandler: Bool
    ) -> DropZone? {
        if isFileDropOnly,
           !acceptsFileDrop(
               zone: zone,
               hasExternalFileDropHandler: hasExternalFileDropHandler,
               hasLegacyFileDropHandler: hasLegacyFileDropHandler
           ) {
            return nil
        }
        return zone
    }

    /// Whether the drag is for files, not a tab.
    func shouldHandleFileDrop(_ pasteboard: NSPasteboard, zone: DropZone = .center) -> Bool {
        let hasTabTransfer = Self.hasTabTransfer(pasteboard)
        return Self.shouldHandleFileDrop(
            hasTabTransfer: hasTabTransfer,
            hasFileURL: pasteboard.types?.contains(.fileURL) == true,
            permitsTabTransfer: permitsTabTransfer(hasTabTransfer: hasTabTransfer, zone: zone)
        )
    }

    private static func hasTabTransfer(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.types?.contains(TabDragTransferRegistry.pasteboardType) == true
    }

    nonisolated static func isFileDropOnly(hasTabTransfer: Bool, hasFileURL: Bool) -> Bool {
        hasFileURL && !hasTabTransfer
    }

    nonisolated static func shouldHandleFileDrop(
        hasTabTransfer: Bool,
        hasFileURL: Bool,
        permitsTabTransfer: Bool
    ) -> Bool {
        hasFileURL && (!hasTabTransfer || !permitsTabTransfer)
    }

    private func permitsTabTransfer(hasTabTransfer: Bool, zone: DropZone) -> Bool {
        guard hasTabTransfer else { return false }
        let sourcePaneId = controller.tabDragSession?.sourcePaneId
        if zone == .center, sourcePaneId == pane.id {
            return true
        }
        return bonsplitController.configuration.allowCrossPaneTabMove
    }

    nonisolated static func shouldUseLocalTabDrag(
        hasTabTransfer: Bool,
        hasFileURL: Bool,
        hasLocalTabDrag: Bool
    ) -> Bool {
        hasLocalTabDrag && !isFileDropOnly(hasTabTransfer: hasTabTransfer, hasFileURL: hasFileURL)
    }

    private func destination(
        for zone: DropZone
    ) -> BonsplitController.ExternalTabDropRequest.Destination? {
        if zone == .center {
            return .insert(targetPane: pane.id, targetIndex: nil)
        }
        guard let orientation = zone.orientation else { return nil }
        return .split(
            targetPane: pane.id,
            orientation: orientation,
            insertFirst: zone.insertsFirst
        )
    }

    private func performFileDrop(from pasteboard: NSPasteboard, zone: DropZone) -> Bool {
        guard let destination = destination(for: zone) else { return false }
        let urls = Self.fileURLs(from: pasteboard)
        guard !urls.isEmpty else { return false }

        if let handler = bonsplitController.onExternalFileDrop {
            return handler(BonsplitController.ExternalFileDropRequest(urls: urls, destination: destination))
        }

        if case .insert = destination {
            return controller.onFileDrop?(urls, pane.id) ?? false
        }
        return false
    }

    nonisolated static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) ?? []
        return objects.compactMap { object -> URL? in
            if let url = object as? URL {
                return url.isFileURL ? url : nil
            }
            if let url = object as? NSURL {
                let bridged = url as URL
                return bridged.isFileURL ? bridged : nil
            }
            return nil
        }
    }

    nonisolated static func hasReadableFileURLs(from pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> Bool {
        !fileURLs(from: pasteboard).isEmpty
    }

    private func resolveTransfer(from pasteboard: NSPasteboard) -> TabDragTransfer? {
        controller.tabDragTransferRegistry.resolve(from: pasteboard)
    }
}
