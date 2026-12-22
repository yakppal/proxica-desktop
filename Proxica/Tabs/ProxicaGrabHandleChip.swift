import SwiftUI

/// The pane drag handle at the top of a split pane, drawn as a chip so it
/// shows on any terminal theme. Swapped in for upstream's bare ellipsis by
/// patches/0005-grab-handle-chip.patch; fits upstream's 80 x 12 hit area.
struct ProxicaGrabHandleChip: View {
    let hovering: Bool
    let dragging: Bool

    var body: some View {
        let active = hovering || dragging
        Image(systemName: "ellipsis")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white.opacity(active ? 1 : 0.85))
            .frame(width: active ? 52 : 40, height: 11)
            .background(
                Capsule().fill(active ? Color.accentColor : Color.black.opacity(0.45))
            )
            .overlay(Capsule().stroke(Color.white.opacity(active ? 0 : 0.28), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
            .padding(.top, 1)
            .animation(.easeOut(duration: 0.12), value: active)
            .accessibilityHidden(true)
    }
}
