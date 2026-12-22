// Prints every AI session Proxica can find, grouped by folder.
//
//   swift run proxica-scan            grouped list
//   swift run proxica-scan --json     machine-readable
//   swift run proxica-scan --time     scan timing only
@testable import ProxicaCore
import Foundation

let args = CommandLine.arguments.dropFirst()
let scanner = SessionScanner()

if args.contains("--flags") {
    for cli in [CLIKind.claude, .codex, .gemini] {
        let t = Date()
        switch HelpLoader.load(cli) {
        case .success(let out):
            let specs = FlagCatalog.parse(out.help)
            let visible = FlagCuration.for(cli).visible(specs)
            print(String(format: "%@ %@: %d flags, %d shown in %d groups (%.1fs)", cli.rawValue as NSString, out.version as NSString,
                         specs.count, visible.reduce(0) { $0 + $1.1.count }, visible.count, Date().timeIntervalSince(t)))
            for (g, items) in visible { print("   \(g.rawValue): \(items.map(\.name).joined(separator: " "))") }
        case .failure(let e):
            print("\(cli.rawValue): \(e)")
        }
    }
    exit(0)
}
if args.contains("--profile-files") { profileClaudeFiles(); exit(0) }
if args.contains("--profile") {
    func time<T>(_ label: String, _ f: () -> T) -> T {
        let t = Date(); let v = f()
        print(String(format: "%-22@ %6.0f ms", label as NSString, Date().timeIntervalSince(t) * 1000))
        return v
    }
    for pass in ["cold", "warm"] {
        print("-- \(pass)")
        let c = time("claude.scan") { scanner.claude.scan() }
        let x = time("codex.scan") { scanner.codex.scan() }
        let g = time("gemini.scan") { scanner.gemini.scan() }
        _ = time("gemini.resolve") { scanner.gemini.resolve(hashes: Set(g.compactMap(\.projectHash)), candidates: (c + x).compactMap(\.cwd)) }
        _ = time("claude.registry") { scanner.claude.registry() }
        let table = time("process snapshot") { ProcessTable.snapshot() }
        _ = time("cli process finder") { CLIProcessFinder.find(in: table) }
    }
    exit(0)
}

let t0 = Date()
let result = scanner.scan()
let cold = Date().timeIntervalSince(t0)
let t1 = Date()
_ = scanner.scan()
let warm = Date().timeIntervalSince(t1)

if args.contains("--time") {
    print(String(format: "sessions=%d cold=%.0fms warm=%.0fms", result.sessions.count, cold * 1000, warm * 1000))
    exit(0)
}

if args.contains("--json") {
    let rows = result.sessions.map { s -> [String: Any] in
        var row: [String: Any] = [
            "id": s.id, "cli": s.cli.rawValue, "title": s.title,
            "updatedAt": ISO8601DateFormatter().string(from: s.updatedAt),
            "activity": s.activity.rawValue,
        ]
        row["cwd"] = s.cwd
        row["tty"] = s.process?.tty
        return row
    }
    let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    exit(0)
}

let relative = RelativeDateTimeFormatter()
relative.unitsStyle = .abbreviated
let home = FileManager.default.homeDirectoryForCurrentUser.path

let groups = Dictionary(grouping: result.sessions) { $0.cwd ?? "(unknown folder)" }
let ordered = groups.keys.sorted { a, b in
    (groups[a]!.map(\.updatedAt).max()!) > (groups[b]!.map(\.updatedAt).max()!)
}
for folder in ordered {
    let shown = folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
    print("\n\(shown)")
    for s in groups[folder]! {
        var status = s.activity == .stopped ? "" : " [\(s.activity.rawValue)\(s.process?.tty.map { " \($0)" } ?? "")\(s.process?.tmuxSession.map { " tmux:\($0)\(s.process?.attached == false ? " detached" : "")" } ?? "")]"
        if s.origin == "vscode" { status += " (vscode)" }
        print("  \(s.cli.shortName.padding(toLength: 6, withPad: " ", startingAt: 0)) \(relative.localizedString(for: s.updatedAt, relativeTo: Date()).padding(toLength: 9, withPad: " ", startingAt: 0)) \(s.title.prefix(70))\(status)")
    }
}
print(String(format: "\n%d sessions · cold scan %.0f ms · warm %.0f ms", result.sessions.count, cold * 1000, warm * 1000))
if !result.newFolderHashes.isEmpty {
    print("resolved hashed folders: \(result.newFolderHashes.values.sorted())")
}
