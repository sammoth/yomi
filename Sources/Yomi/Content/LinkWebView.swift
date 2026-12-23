import AppKit
import WebKit

/// A web view whose links open in Yomi: its menu for one has the same items
/// as other links, and ⌃⌘-click opens to the right.
///
/// Only WebKit knows which link the menu is for, and it tells when asked to
/// open that in a new window. So the items do as its own item would, and
/// remember what was really wanted.
final class LinkWebView: WKWebView, WKUIDelegate {
    var onOpenLink: ((URL, PanesController.Destination) -> Void)?
    /// The page is Yomi's own, so reloading or downloading does nothing.
    var isOwnPage = false
    private var wanted: PanesController.Destination?
    /// The next menu isn't shown; this is chosen instead (tests).
    static var choice: String?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        uiDelegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        func index(_ name: String) -> Int? { menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifier" + name } }
        let own = index("OpenLinkInNewWindow").map { menu.items[$0] }
        for name in ["OpenLinkInNewWindow", "OpenLink", "DownloadLinkedFile"] + (isOwnPage ? ["CopyLink", "ShareMenu", "Reload"] : []) {
            index(name).map(menu.removeItem(at:))
        }
        if let own {
            let open: @MainActor (PanesController.Destination) -> Void = { [weak self] in
                self?.wanted = $0
                if let action = own.action { NSApp.sendAction(action, to: own.target, from: own) }
            }
            // A ⌃-click comes here, whatever else is held.
            if let destination = PanesController.Destination(event.modifierFlags) {
                menu.removeAllItems()
                open(destination)
                return
            }
            if menu.items.first.map({ !$0.isSeparatorItem }) == true { menu.insertItem(.separator(), at: 0) }
            menu.addOpenItems(at: 0, open)
            menu.insertItem(ActionMenuItem("Open Link") { MainActor.assumeIsolated { open(.currentTab) } }, at: 0)
        }
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        if let choice = Self.choice {
            Self.choice = nil
            NSLog("%@", "Yomi do: web menu \(menu.items.map(\.title))")
            let item = menu.items.first { $0.title == choice }
            menu.removeAllItems()
            if let item, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        }
    }

    /// From that menu, or a link that asks for a new window itself.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let destination = wanted ?? .newTab
        wanted = nil
        if let url = action.request.url { onOpenLink?(url, destination) }
        return nil
    }
}
