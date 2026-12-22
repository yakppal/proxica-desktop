// Accessibility helper for scripted demo recordings.
//
//   ax dump <pid> [maxDepth]          print the accessibility tree
//   ax find <pid> <text>              print "x y w h" of the element whose title or
//                                     label is <text>; failing that, the first one
//                                     whose title, label, value or tooltip contains it
//   ax window <pid> <x> <y> <w> <h>   bring the app forward, move and resize its window;
//                                     fails unless the window ends up exactly there
//   ax field <pid> <value>            put <value> in the first text field
//   ax others <x> <y> <w> <h> <pid>...
//                                     name the apps, other than these pids, with a window
//                                     anywhere in that rectangle, in front or behind;
//                                     fails if there are any
//   ax frame <pid>                    print "x y w h" of the window
//   ax covered <pid>                  name the apps whose windows cover any part of the
//                                     window; fails if there are any
//
// An open sheet is searched before the window under it.
//   ax toggle <pid> <text>            print "x y w h" of the checkbox on the row of <text>
//   ax tabs <pid>                     print "x y w h title" for each tab, left to right
//   ax value <pid> <text>             print the value of that element (1 for a ticked box)
//   ax actions <pid> <text>           list the accessibility actions of that element
//   ax perform <pid> <text> <action>  perform one, by name or by a part of its name
//
// Needs Accessibility permission for the terminal that runs it.
import ApplicationServices
import Foundation

func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
    return v as? T
}

func frame(_ e: AXUIElement) -> CGRect? {
    var p: CFTypeRef?, s: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p) == .success,
          AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &s) == .success
    else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt)
    AXValueGetValue(s as! AXValue, .cgSize, &sz)
    return CGRect(origin: pt, size: sz)
}

func strings(_ e: AXUIElement, _ names: [String]) -> [String] {
    names.compactMap { attr(e, $0) as String? }.filter { !$0.isEmpty }
}

let nameAttributes = [kAXTitleAttribute, kAXDescriptionAttribute]
let allAttributes = nameAttributes + [kAXValueAttribute, kAXIdentifierAttribute, kAXHelpAttribute]

func children(_ e: AXUIElement) -> [AXUIElement] {
    attr(e, kAXChildrenAttribute) ?? []
}

func dump(_ e: AXUIElement, depth: Int, max: Int) {
    let role: String = attr(e, kAXRoleAttribute) ?? "?"
    let f = frame(e).map { String(format: "[%.0f %.0f %.0f %.0f]", $0.minX, $0.minY, $0.width, $0.height) } ?? ""
    let text = strings(e, allAttributes).map { $0.replacingOccurrences(of: "\n", with: "⏎") }.joined(separator: " | ")
    print(String(repeating: "  ", count: depth) + "\(role) \(f) \(text)")
    guard depth < max else { return }
    for c in children(e) { dump(c, depth: depth + 1, max: max) }
}

/// Elements that are on screen: rows scrolled out of view report no size.
func visible(_ e: AXUIElement) -> Bool {
    guard let f = frame(e) else { return false }
    return f.width > 0 && f.height > 0
}

func find(_ e: AXUIElement, where match: (AXUIElement) -> Bool) -> AXUIElement? {
    let role: String? = attr(e, kAXRoleAttribute)
    if role != "AXWindow", role != "AXApplication", visible(e), match(e) { return e }
    for c in children(e) {
        if let hit = find(c, where: match) { return hit }
    }
    return nil
}

/// Open sheets, the innermost first.
func sheets(_ e: AXUIElement) -> [AXUIElement] {
    var found: [AXUIElement] = []
    for c in children(e) {
        found = sheets(c) + found
        if (attr(c, kAXRoleAttribute) as String?) == "AXSheet" { found.append(c) }
    }
    return found
}

/// The element named `text`, else the first one that mentions it.
func locate(_ text: String, in app: AXUIElement) -> AXUIElement? {
    let named: (AXUIElement) -> Bool = { strings($0, nameAttributes).contains { $0.caseInsensitiveCompare(text) == .orderedSame } }
    let mentions: (AXUIElement) -> Bool = { strings($0, allAttributes).contains { $0.localizedCaseInsensitiveContains(text) } }
    for scope in sheets(app) + [app] {
        if let hit = find(scope, where: named) ?? find(scope, where: mentions) { return hit }
    }
    return nil
}

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let args = CommandLine.arguments
// Windows of other apps in a screen rectangle, whatever their order: while
// the recorded app restarts, anything behind it would be on camera.
if args.count >= 7, args[1] == "others", let x = Double(args[2]), let y = Double(args[3]),
   let w = Double(args[4]), let h = Double(args[5]) {
    let area = CGRect(x: x, y: y, width: w, height: h)
    let mine = Set(args[6...].compactMap { Int32($0) })
    let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    var names: [String] = []
    for info in onScreen {
        guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
              let owner = info[kCGWindowOwnerPID as String] as? Int32, !mine.contains(owner),
              (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
              (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
        else { continue }
        let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
        if rect.intersects(area) { names.append(info[kCGWindowOwnerName as String] as? String ?? "?") }
    }
    guard names.isEmpty else { fail("in the way: " + Array(Set(names)).sorted().joined(separator: ", "), code: 1) }
    exit(0)
}
guard args.count >= 3, let pid = Int32(args[2]) else { fail("usage: ax dump|find|window <pid> ...", code: 2) }
guard AXIsProcessTrusted() else { fail("no Accessibility permission for this terminal", code: 3) }

let app = AXUIElementCreateApplication(pid)
// SwiftUI builds its accessibility tree only once a client asks for it.
AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
let windows: [AXUIElement] = attr(app, kAXWindowsAttribute) ?? []

switch args[1] {
case "dump":
    for w in windows { dump(w, depth: 0, max: args.count > 3 ? Int(args[3]) ?? 30 : 30) }
case "find":
    guard args.count >= 4 else { fail("usage: ax find <pid> <text>", code: 2) }
    let text = args[3]
    guard let hit = locate(text, in: app), let f = frame(hit) else { fail("not found: \(text)", code: 1) }
    print(String(format: "%.0f %.0f %.0f %.0f", f.minX, f.minY, f.width, f.height))
case "toggle":
    guard args.count >= 4 else { fail("usage: ax toggle <pid> <text>", code: 2) }
    guard let label = locate(args[3], in: app), let row = frame(label) else { fail("not found: \(args[3])", code: 1) }
    var boxes: [CGRect] = []
    func collect(_ e: AXUIElement) {
        if (attr(e, kAXRoleAttribute) as String?) == "AXCheckBox", visible(e), let f = frame(e) { boxes.append(f) }
        for c in children(e) { collect(c) }
    }
    collect(sheets(app).first ?? app)
    guard let box = boxes.filter({ abs($0.midY - row.midY) < 20 }).min(by: { abs($0.midY - row.midY) < abs($1.midY - row.midY) })
    else { fail("no checkbox on the row of: \(args[3])", code: 1) }
    print(String(format: "%.0f %.0f %.0f %.0f", box.minX, box.minY, box.width, box.height))
case "tabs":
    var tabs: [AXUIElement] = []
    func collect(_ e: AXUIElement, inTabBar: Bool) {
        let role: String? = attr(e, kAXRoleAttribute)
        if inTabBar, role == "AXRadioButton" { tabs.append(e) }
        for c in children(e) { collect(c, inTabBar: inTabBar || role == "AXTabGroup") }
    }
    collect(app, inTabBar: false)
    for t in tabs {
        guard let f = frame(t) else { continue }
        print(String(format: "%.0f %.0f %.0f %.0f", f.minX, f.minY, f.width, f.height), strings(t, nameAttributes).first ?? "")
    }
case "value":
    guard args.count >= 4 else { fail("usage: ax value <pid> <text>", code: 2) }
    guard let hit = locate(args[3], in: app) else { fail("not found: \(args[3])", code: 1) }
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(hit, kAXValueAttribute as CFString, &value)
    print(value.map { "\($0)" } ?? "")
case "actions", "perform":
    guard args.count >= 4 else { fail("usage: ax actions|perform <pid> <text> [action]", code: 2) }
    let text = args[3]
    guard let hit = locate(text, in: app) else { fail("not found: \(text)", code: 1) }
    var names: CFArray?
    AXUIElementCopyActionNames(hit, &names)
    let actions = (names as? [String]) ?? []
    if args[1] == "actions" {
        actions.forEach { print($0) }
    } else {
        guard args.count >= 5, let action = actions.first(where: { $0 == args[4] })
            ?? actions.first(where: { $0.localizedCaseInsensitiveContains(args[4]) })
        else { fail("no such action; have: \(actions)", code: 1) }
        exit(AXUIElementPerformAction(hit, action as CFString) == .success ? 0 : 1)
    }
case "window":
    guard args.count >= 7, let x = Double(args[3]), let y = Double(args[4]),
          let w = Double(args[5]), let h = Double(args[6])
    else { fail("usage: ax window <pid> <x> <y> <w> <h>", code: 2) }
    guard let window = windows.first(where: { (attr($0, kAXSubroleAttribute) as String?) == "AXStandardWindow" })
    else { fail("no window", code: 1) }
    var p = CGPoint(x: x, y: y)
    var s = CGSize(width: w, height: h)
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    // The size first: the app moves its window when it is resized.
    let wanted = CGRect(origin: p, size: s)
    for _ in 0..<5 {
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
        usleep(200_000)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
        usleep(300_000)
        if frame(window) == wanted { exit(0) }
    }
    fail("the window is at \(frame(window).map { "\($0)" } ?? "?"), not \(wanted)", code: 1)
case "covered":
    guard let window = windows.first(where: { (attr($0, kAXSubroleAttribute) as String?) == "AXStandardWindow" }),
          let area = frame(window)
    else { fail("no window", code: 1) }
    // Front to back.
    let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    var covering: [String] = []
    var reached = false
    for info in onScreen {
        guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
        let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
        if (info[kCGWindowOwnerPID as String] as? Int32) == pid {
            if rect == area { reached = true; break }
            continue
        }
        // Layer 0 holds apps' windows; above it are the pointer and the
        // system's own overlays, which are there all the time.
        let layer = info[kCGWindowLayer as String] as? Int ?? 0
        let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
        guard layer == 0 || owner == "Notification Center" else { continue }
        if (info[kCGWindowAlpha as String] as? Double ?? 1) > 0, rect.intersects(area) {
            covering.append(info[kCGWindowOwnerName as String] as? String ?? "?")
        }
    }
    guard reached else { fail("the window is not on screen", code: 1) }
    guard covering.isEmpty else { fail("covered by: " + covering.joined(separator: ", "), code: 1) }
case "field":
    guard args.count >= 4 else { fail("usage: ax field <pid> <value>", code: 2) }
    var field: AXUIElement?
    for scope in sheets(app) + [app] {
        field = find(scope) { (attr($0, kAXRoleAttribute) as String?) == "AXTextField" }
        if field != nil { break }
    }
    guard let field else { fail("no text field", code: 1) }
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    exit(AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, args[3] as CFString) == .success ? 0 : 1)
case "frame":
    guard let window = windows.first(where: { (attr($0, kAXSubroleAttribute) as String?) == "AXStandardWindow" }),
          let f = frame(window)
    else { fail("no window", code: 1) }
    print(String(format: "%.0f %.0f %.0f %.0f", f.minX, f.minY, f.width, f.height))
default:
    fail("usage: ax dump|find|window <pid> ...", code: 2)
}
