// Clicks with the button held for a moment, so that the screen recording's
// "show clicks" circle is on screen long enough to be seen. cliclick presses
// and releases in the same instant, and the circle lasts under one frame.
//
//   press <x> <y> [count]     count 2 is a double click (default 1)
import CoreGraphics
import Foundation

let args = CommandLine.arguments.dropFirst().compactMap { Double($0) }
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: press <x> <y> [count]\n".utf8))
    exit(2)
}
let point = CGPoint(x: args[0], y: args[1])
let count = args.count > 2 ? Int(args[2]) : 1

func post(_ type: CGEventType, state: Int) {
    let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
    // The press's number in a series: 2 on the second press makes it a
    // double click.
    event.setIntegerValueField(.mouseEventClickState, value: Int64(state))
    event.post(tap: .cghidEventTap)
}

for n in 1...max(1, count) {
    post(.leftMouseDown, state: n)
    usleep(150_000)
    post(.leftMouseUp, state: n)
    if n < count { usleep(90_000) }
}
