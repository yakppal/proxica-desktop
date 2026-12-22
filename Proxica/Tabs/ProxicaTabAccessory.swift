import AppKit

/// Proxica's views in a macOS tab (the start-up spinner, the option badge)
/// go into upstream's tab accessory stack rather than replacing it. That
/// stack holds the tab color dot, the ⌘-number label and the reset-zoom
/// button (TerminalWindow.awakeFromNib); replacing `tab.accessoryView`
/// removed them, so a color picked in the tab menu never showed.
@MainActor
enum ProxicaTabAccessory {
    /// Adds `view` at the front of the window's tab accessory stack.
    static func add(_ view: NSView, size: NSSize, to window: NSWindow) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: size.width),
            view.heightAnchor.constraint(equalToConstant: size.height),
        ])
        stack(window).insertArrangedSubview(view, at: 0)
    }

    /// The first Proxica view of type `T` in the window's tab accessory.
    static func find<T: NSView>(_ type: T.Type, in window: NSWindow) -> T? {
        guard let accessory = window.tab.accessoryView else { return nil }
        if let view = accessory as? T { return view }
        return (accessory as? NSStackView)?.arrangedSubviews.lazy.compactMap { $0 as? T }.first
    }

    static func remove(_ view: NSView) {
        (view.superview as? NSStackView)?.removeArrangedSubview(view)
        view.removeFromSuperview()
    }

    private static func stack(_ window: NSWindow) -> NSStackView {
        if let stack = window.tab.accessoryView as? NSStackView { return stack }
        // Not a TerminalWindow: make a stack of our own.
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        window.tab.accessoryView = stack
        return stack
    }
}
