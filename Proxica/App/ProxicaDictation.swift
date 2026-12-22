import AppKit

/// Makes macOS Voice Control dictate into the terminal.
///
/// Voice Control only enables its dictation grammar when the focused
/// element's AXValue is settable; otherwise it treats the element as
/// read-only and drops free speech ("did not match any grammars"), showing a
/// red icon at the cursor. Upstream's surface exposes a read-only AXValue.
///
/// Voice Control never writes AXValue. It delivers the words through the
/// input method (setMarkedText, then insertText), which the surface already
/// sends to the pty as typed input. So writes are ignored: a terminal's
/// screen can't be replaced wholesale, only typed into.
extension Ghostty.SurfaceView {
    override func setAccessibilityValue(_ value: Any?) {}
}
