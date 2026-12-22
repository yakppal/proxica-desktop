// A plain black rectangle behind the recorded window, so the window's
// rounded corners show black instead of the desktop or another app.
//
//   backdrop <x> <y> <w> <h>     top-left origin, in points; runs until killed
//
// SIGUSR1 lifts it above every normal window, to cover the rectangle while
// the recorded app restarts: when an app quits, macOS brings another app's
// windows forward. SIGUSR2 puts it back among normal windows, where the
// recorded app, once raised, covers it again.
import AppKit

let v = CommandLine.arguments.dropFirst().compactMap { Double($0) }
guard v.count == 4, let screen = NSScreen.screens.first else {
    FileHandle.standardError.write(Data("usage: backdrop <x> <y> <w> <h>\n".utf8))
    exit(2)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// AppKit measures from the bottom of the main display.
let rect = NSRect(x: v[0], y: screen.frame.height - v[1] - v[3], width: v[2], height: v[3])
let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
window.backgroundColor = .black
window.hasShadow = false
window.ignoresMouseEvents = true
window.orderFrontRegardless()

func on(_ sig: Int32, _ level: NSWindow.Level) -> DispatchSourceSignal {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        window.level = level
        window.orderFrontRegardless()
    }
    source.resume()
    return source
}
let sources = [on(SIGUSR1, .floating), on(SIGUSR2, .normal)]
app.run()
