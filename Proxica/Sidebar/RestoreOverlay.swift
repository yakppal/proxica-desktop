import AppKit
import SwiftUI

/// Progress of reopening restored sessions after a relaunch. Nil when
/// nothing is being restored.
@MainActor
final class RestoreStatus: ObservableObject {
    struct Progress: Equatable {
        var done: Int
        var total: Int
    }

    @Published var progress: Progress?
    var skip: () -> Void = {}
}

/// Covers a window while its restored sessions reopen, so nothing is typed
/// into a tab before its CLI is back. Clears itself when the coordinator
/// reports every session done; Skip ends it early.
struct RestoreOverlayHost: View {
    @ObservedObject var status: RestoreStatus
    @State private var cardSize: CGSize = .zero
    @State private var window: NSWindow?

    var body: some View {
        if let progress = status.progress {
            ZStack {
                Rectangle()
                    .fill(.black.opacity(0.35))
                    .contentShape(Rectangle())
                    .onTapGesture {}
                KeySink().frame(width: 0, height: 0)
                VStack(spacing: 12) {
                    ProxicaMark()
                        .frame(width: 120, height: 60)
                        .accessibilityHidden(true)
                    ProgressView().controlSize(.large)
                    Text("Restoring sessions…").font(.headline)
                    Text("\(min(progress.done + 1, progress.total)) of \(progress.total)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button("Skip") { status.skip() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { cardSize = g.size }
                        .onChange(of: g.size) { cardSize = $0 }
                })
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Restoring sessions, \(progress.done) of \(progress.total) done")
                .offset(alertOffset)
            }
            .background(WindowReader(window: $window))
            .transition(.opacity)
        }
    }

    /// Moves the card from the middle of the window to where macOS shows an
    /// alert of its size, as the quit dialog is: centered on the screen, a
    /// quarter of the free height above it and three quarters below
    /// (NSWindow.center()). Kept inside the window.
    private var alertOffset: CGSize {
        guard let window, let screen = window.screen, cardSize != .zero else { return .zero }
        let area = window.convertToScreen(window.contentLayoutRect)
        let visible = screen.visibleFrame
        let target = CGPoint(x: visible.midX,
                             y: visible.minY + (visible.height - cardSize.height) * 0.75 + cardSize.height / 2)
        let maxX = max(0, (area.width - cardSize.width) / 2)
        let maxY = max(0, (area.height - cardSize.height) / 2)
        // SwiftUI measures down from the top; the screen, up from the bottom.
        return CGSize(width: min(max(target.x - area.midX, -maxX), maxX).rounded(),
                      height: min(max(area.midY - target.y, -maxY), maxY).rounded())
    }
}

/// Hands the window a SwiftUI view is in to a binding.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    final class Probe: NSView {
        var onWindow: (NSWindow?) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow(window)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onWindow = { w in DispatchQueue.main.async { window = w } }
        return probe
    }

    func updateNSView(_ nsView: Probe, context: Context) {}
}

/// Proxica's mark on its own: the blue beam of the app icon with its glow,
/// without the plate. Artwork and colors are those of scripts/make-icon.swift;
/// each edge of the beam is one curve through the icon's contour points.
struct ProxicaMark: View {
    private static let blue = Color(red: 0x2A / 255, green: 0x9D / 255, blue: 1)
    private static let center = Color(red: 0x6C / 255, green: 0xC6 / 255, blue: 1)

    var body: some View {
        Canvas { context, size in
            // The icon's 512 x 512 artwork, cropped to x 56...456, y 156...356.
            let scale = min(size.width / 400, size.height / 200)
            let origin = CGPoint(x: (size.width - 400 * scale) / 2, y: (size.height - 200 * scale) / 2)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: origin.x + (x - 56) * scale, y: origin.y + (y - 156) * scale)
            }

            // Glow: an ellipse 189 x 103.5 around the middle of the artwork.
            var glow = context
            let middle = point(256, 256)
            glow.translateBy(x: middle.x, y: middle.y)
            glow.scaleBy(x: 1, y: 103.5 / 189)
            let radius = 189 * scale
            glow.fill(
                Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)),
                with: .radialGradient(Gradient(colors: [Self.blue.opacity(0.24), Self.blue.opacity(0)]),
                                      center: .zero, startRadius: 0, endRadius: radius))

            // Beam: 17 units thick in the middle, a point at each end.
            var beam = Path()
            beam.move(to: point(72, 289.66))
            beam.addQuadCurve(to: point(440, 289.66), control: point(256, 173.34))
            beam.addLine(to: point(440, 290.34))
            beam.addQuadCurve(to: point(72, 290.34), control: point(256, 206.66))
            beam.closeSubpath()
            let stops: [Gradient.Stop] = [
                .init(color: Self.blue.opacity(0.3), location: 0),
                .init(color: Self.blue.opacity(0.95), location: 0.3),
                .init(color: Self.center, location: 0.5),
                .init(color: Self.blue.opacity(0.95), location: 0.7),
                .init(color: Self.blue.opacity(0.3), location: 1),
            ]
            context.fill(beam, with: .linearGradient(Gradient(stops: stops),
                                                     startPoint: point(72, 0), endPoint: point(440, 0)))
        }
    }
}

/// Holds keyboard focus while the overlay is up and drops key presses.
/// Menu shortcuts still work: they go through performKeyEquivalent.
private struct KeySink: NSViewRepresentable {
    final class SinkView: NSView {
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {}
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // After SwiftUI has placed us; Ghostty refocuses the terminal
            // only when the window itself is first responder.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    func makeNSView(context: Context) -> SinkView { SinkView() }
    func updateNSView(_ nsView: SinkView, context: Context) {}
}
