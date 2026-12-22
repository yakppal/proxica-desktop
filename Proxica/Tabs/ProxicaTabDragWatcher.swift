import AppKit

/// Adds Proxica's rules to the macOS tab bar's own tab drag:
/// - over a terminal: the tab joins it as a split (the half it would take is
///   highlighted while dragging);
/// - over another window's tabs: the tab joins that window (macOS);
/// - outside every window: the tab gets a window of its own (macOS);
/// - over the sidebar: nothing happens, the tab goes back where it was.
///
/// macOS runs the tab drag in a private tracking loop with no public hooks,
/// so this watches the pointer during it and, after macOS has finished its
/// own drop, moves the tab where the rules say.
@MainActor
final class ProxicaTabDragWatcher {
    static let shared = ProxicaTabDragWatcher()

    private enum Target: Equatable {
        case split(Ghostty.SurfaceView, TerminalSplitDropZone)
        case sidebar
        /// Tab bars, title bars, the tab's own terminal, outside every window:
        /// macOS's own result stands.
        case native
    }

    private struct Drag {
        weak var window: NSWindow?
        let startFrame: NSRect
        /// The pressed tab, known once the pointer leaves the tab bar.
        weak var source: NSWindow?
        /// Where the tab was, to put it back after a drop on the sidebar.
        weak var group: NSWindowTabGroup?
        var index = 0
        var active = false
        var target: Target = .native
        /// Windows that existed before the drag, to tell macOS's drag image
        /// windows apart afterwards.
        var windowsBefore: Set<ObjectIdentifier> = []
    }

    private var monitor: Any?
    private var timer: Timer?
    private var drag: Drag?
    private let overlay = SplitHighlightWindow()

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.mouseDown(event)
            return event
        }
    }

    // MARK: Tracking

    private func mouseDown(_ event: NSEvent) {
        guard let window = event.window, window.windowController is TerminalController,
              let group = window.tabGroup, group.windows.count > 1, group.isTabBarVisible,
              event.locationInWindow.y > window.contentLayoutRect.maxY
        else { return }
        drag = Drag(window: window, startFrame: window.frame,
                    windowsBefore: Set(NSApp.windows.map(ObjectIdentifier.init)))
        timer?.invalidate()
        // Common modes: the timer keeps firing inside the tab bar's tracking loop.
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard var d = drag, let window = d.window else { return stop() }
        let point = NSEvent.mouseLocation
        if NSEvent.pressedMouseButtons & 1 == 0 { return finish(at: point) }
        // The title bar was dragged to move the window: not a tab drag.
        if window.frame.origin != d.startFrame.origin { return stop() }

        if !d.active {
            if Self.inTabBand(point, of: window) {
                // macOS selects the pressed tab on mouse down.
                d.source = window.tabGroup?.selectedWindow
                d.group = window.tabGroup
                d.index = d.source.flatMap { window.tabGroup?.windows.firstIndex(of: $0) } ?? 0
                drag = d
                return
            }
            d.active = true
        }
        d.target = target(at: point, source: d.source)
        drag = d
        if case .split(let surface, let zone) = d.target {
            overlay.show(over: surface, zone: zone)
            // A drop here makes macOS open the tab as a window first; keep
            // that window invisible so only the new split appears.
            if let source = d.source, !Self.isShown(source) { source.alphaValue = 0 }
            // The highlight shows where the tab goes. The drag image would
            // zoom into a window of its own on drop, before the split.
            setDragImages(since: d.windowsBefore, hidden: true)
        } else {
            overlay.hide()
            d.source?.alphaValue = 1
            setDragImages(since: d.windowsBefore, hidden: false)
        }
    }

    /// True while the tab is the one its window shows.
    private static func isShown(_ window: NSWindow) -> Bool {
        window.isVisible && window.tabGroup?.selectedWindow === window
    }

    private func finish(at point: NSPoint) {
        let d = drag
        stop(restore: false)
        guard let d, d.active, let sourceWindow = d.source,
              let source = sourceWindow.windowController as? TerminalController else { return }
        switch d.target {
        case .split(let surface, let zone):
            // macOS has just made the tab a window of its own; it stays
            // invisible until it closes as it moves into the split.
            sourceWindow.alphaValue = 0
            DispatchQueue.main.async {
                ProxicaTabMoves.split(source, into: surface, zone: zone)
                if sourceWindow.isVisible { sourceWindow.alphaValue = 1 }
            }
            removeDragImages(since: d.windowsBefore)
        case .sidebar:
            sourceWindow.alphaValue = 1
            // Put the tab back in its window, where it was.
            DispatchQueue.main.async {
                guard let group = d.group, let anchor = group.windows.first(where: { $0 !== sourceWindow }),
                      sourceWindow.tabGroup !== group else { return }
                ProxicaTabMoves.place(source, in: anchor, at: d.index)
            }
            removeDragImages(since: d.windowsBefore)
        case .native:
            sourceWindow.alphaValue = 1
        }
    }

    /// macOS animates its tab drag image into the window the tab became.
    /// When Proxica takes the tab elsewhere that animation never ends and the
    /// image stays on screen, so remove windows the drag left behind: at
    /// once, so the zoom does not start, and again in case macOS makes its
    /// animation window a moment later.
    private func removeDragImages(since before: Set<ObjectIdentifier>) {
        for w in dragImages(since: before) { w.orderOut(nil) }
        for delay in [0.1, 0.4, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                for w in self?.dragImages(since: before) ?? [] { w.orderOut(nil) }
            }
        }
    }

    /// Hides or shows the drag image while the pointer is over a terminal.
    /// Only its transparency changes: taking it off screen could end the
    /// drag that macOS is still tracking.
    private func setDragImages(since before: Set<ObjectIdentifier>, hidden: Bool) {
        for w in dragImages(since: before) { w.alphaValue = hidden ? 0 : 1 }
    }

    /// Windows the tab drag created: borderless, not a terminal, not the
    /// split highlight.
    private func dragImages(since before: Set<ObjectIdentifier>) -> [NSWindow] {
        NSApp.windows.filter { w in
            !before.contains(ObjectIdentifier(w)) && w.isVisible && w.styleMask == .borderless
                && !(w.windowController is TerminalController) && !overlay.owns(w)
        }
    }

    /// Ends tracking. The tab is shown again unless a split drop is taking it.
    private func stop(restore: Bool = true) {
        if restore { drag?.source?.alphaValue = 1 }
        timer?.invalidate()
        timer = nil
        drag = nil
        overlay.hide()
    }

    // MARK: Hit testing

    /// The tab bar and title bar: the part of a window above its content.
    private static func inTabBand(_ point: NSPoint, of window: NSWindow) -> Bool {
        let local = window.convertPoint(fromScreen: point)
        return window.frame.contains(point) && local.y > window.contentLayoutRect.maxY
    }

    private func target(at point: NSPoint, source: NSWindow?) -> Target {
        // Front to back, the first terminal window under the pointer.
        guard let window = NSApp.orderedWindows.first(where: {
            $0.isVisible && $0.windowController is TerminalController && $0.frame.contains(point)
        }), let content = window.contentView else { return .native }
        if Self.inTabBand(point, of: window) { return .native }

        let local = window.convertPoint(fromScreen: point)
        var view = content.hitTest(content.convert(local, from: nil))
        while let v = view, !(v is Ghostty.SurfaceView) { view = v.superview }
        guard let surface = view as? Ghostty.SurfaceView else { return .sidebar }

        let sourceTree = (source?.windowController as? TerminalController)?.surfaceTree
        if sourceTree?.contains(where: { $0 === surface }) ?? false { return .native }

        let p = surface.convert(local, from: nil)
        let size = surface.bounds.size
        // Zones are computed with the origin at the top left.
        let topLeft = CGPoint(x: p.x, y: surface.isFlipped ? p.y : size.height - p.y)
        return .split(surface, TerminalSplitDropZone.calculate(at: topLeft, in: size))
    }
}

/// The half of a terminal a dropped tab would take, drawn like the
/// highlight of Ghostty's own pane drag. Never takes clicks or focus.
private final class SplitHighlightWindow {
    private var panel: NSPanel?

    func show(over surface: Ghostty.SurfaceView, zone: TerminalSplitDropZone) {
        guard let window = surface.window else { return hide() }
        let full = window.convertToScreen(surface.convert(surface.bounds, to: nil))
        var rect = full
        switch zone {
        case .left: rect.size.width /= 2
        case .right: rect.size.width /= 2; rect.origin.x += rect.width
        case .top: rect.size.height /= 2; rect.origin.y += rect.height
        case .bottom: rect.size.height /= 2
        }
        let panel = self.panel ?? make()
        panel.setFrame(rect, display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func owns(_ window: NSWindow) -> Bool { window === panel }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .floating
        p.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor
        p.contentView = view
        panel = p
        return p
    }
}
