@testable import ProxicaCore
import Foundation

func profileClaudeFiles() {
    let root = SessionEnvironment.current.claudeProjects
    let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "jsonl" && !$0.path.contains("/subagents/") }
    var head = 0.0, tail = 0.0, headBytes = 0
    var worst: [(Double, String)] = []
    for f in files {
        var t = Date(); var n = 0
        LineReader.forEachHeadLine(of: f, maxBytes: 2 << 20) { l in n += l.count; return true }
        let h = Date().timeIntervalSince(t); head += h; headBytes += n
        t = Date(); _ = LineReader.tailLines(of: f); let tl = Date().timeIntervalSince(t); tail += tl
        t = Date(); _ = ClaudeSource.parse(f); let p = Date().timeIntervalSince(t)
        worst.append((p, f.lastPathComponent))
    }
    print(String(format: "files=%d fullHead(2MB) %.0fms (%d MB)  tail %.0fms", files.count, head*1000, headBytes >> 20, tail*1000))
    for (t, n) in worst.sorted(by: { $0.0 > $1.0 }).prefix(5) { print(String(format: "  parse %.0fms %@", t*1000, n as NSString)) }
}
