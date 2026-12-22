import SwiftUI

/// Wraps each terminal window's SwiftUI root with the session sidebar.
///
/// This is the only place upstream Ghostty calls into Proxica UI, through
/// patches/0001-terminal-window-sidebar.patch in TerminalController.
struct ProxicaWindowContent<Content: View>: View {
    weak var controller: TerminalController?
    @ObservedObject private var sidebar = ProxicaServices.shared.sidebar
    private let content: Content

    init(controller: TerminalController?, @ViewBuilder content: () -> Content) {
        self.controller = controller
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) {
            if sidebar.isVisible {
                ProxicaSidebarView(controller: controller)
                    .frame(width: sidebar.width)
                SidebarResizeHandle(width: $sidebar.width)
            } else {
                CollapsedSidebarRail()
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            }
            content
        }
        .overlay { RestoreOverlayHost(status: ProxicaServices.shared.coordinator.restoreStatus) }
    }
}

/// What remains of the sidebar when it is hidden: a button to bring it back
/// and one dot per running session, so activity stays visible.
private struct CollapsedSidebarRail: View {
    @ObservedObject private var sidebar = ProxicaServices.shared.sidebar
    @ObservedObject private var registry = ProxicaServices.shared.registry

    var body: some View {
        let running = registry.sessions.filter { $0.process != nil }
        VStack(spacing: 10) {
            Button {
                sidebar.isVisible = true
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help("Show Sidebar (⌃⌘S)")
            .accessibilityLabel("Show sidebar")

            VStack(spacing: 6) {
                ForEach(running.prefix(12)) { s in
                    StatusDot(activity: s.activity, detached: s.process?.attached == false)
                        .help("\(s.cli.displayName) · \(s.activity.rawValue) · \(s.title)")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(running.count) sessions running")
            Spacer()
        }
        .padding(.top, 10)
        .frame(width: 28)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    }
}

/// A thin divider that resizes the sidebar when dragged. The edge follows
/// the pointer itself, and the resize cursor stays for the whole drag.
private struct SidebarResizeHandle: View {
    @Binding var width: CGFloat

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .overlay(
                SidebarResizeGrip(width: $width)
                    .frame(width: 8)
            )
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 20 : -20
                width = min(max(width + step, SidebarState.minWidth), SidebarState.maxWidth)
            }
    }
}

private struct SidebarResizeGrip: NSViewRepresentable {
    @Binding var width: CGFloat

    func makeNSView(context: Context) -> SidebarResizeGripView {
        let view = SidebarResizeGripView()
        view.onResize = { width = $0 }
        view.currentWidth = { width }
        return view
    }

    func updateNSView(_ view: SidebarResizeGripView, context: Context) {
        view.onResize = { width = $0 }
        view.currentWidth = { width }
        view.window?.invalidateCursorRects(for: view)
    }
}

final class SidebarResizeGripView: NSView {
    var onResize: ((CGFloat) -> Void)?
    var currentWidth: (() -> CGFloat)?
    /// Pointer x minus the sidebar width at mouse down, so the spot that
    /// was grabbed stays under the pointer.
    private var grabOffset: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor(for: currentWidth?() ?? SidebarState.minWidth))
    }

    override func mouseDown(with event: NSEvent) {
        grabOffset = event.locationInWindow.x - (currentWidth?() ?? 0)
        cursor(for: currentWidth?() ?? 0).set()
    }

    override func mouseDragged(with event: NSEvent) {
        let proposed = event.locationInWindow.x - grabOffset
        let width = min(max(proposed, SidebarState.minWidth), SidebarState.maxWidth)
        onResize?(width)
        cursor(for: width).set()
    }

    override func mouseUp(with event: NSEvent) {
        window?.invalidateCursorRects(for: self)
    }

    /// At a limit, the cursor shows the only way the edge can still go.
    private func cursor(for width: CGFloat) -> NSCursor {
        if width <= SidebarState.minWidth { return .resizeRight }
        if width >= SidebarState.maxWidth { return .resizeLeft }
        return .resizeLeftRight
    }
}
