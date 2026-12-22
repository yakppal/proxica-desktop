import SwiftUI

// Replacements for upstream's status visuals, swapped in by
// patches/0004-status-views.patch: upstream shows the Ghostty ghost on its
// error screens and a bare "Loading" label while the terminal starts.

/// Icon for the terminal's failure screens (app failed to start, renderer
/// failed, surface failed to initialize).
struct ProxicaErrorIcon: View {
    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
            .font(.system(size: 56))
            .frame(width: 96, height: 96)
            .accessibilityLabel("Error")
    }
}

/// Shown while the terminal engine is starting.
struct ProxicaLoadingView: View {
    var body: some View {
        ProgressView()
            .controlSize(.large)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Loading")
    }
}
