import Foundation
@testable import ProxicaCore

/// Builds a fake home directory with CLI session files. Synthetic data only:
/// never copy real transcripts into tests.
final class FakeHome {
    let root: URL
    var env: SessionEnvironment { .init(home: root) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("proxica-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(_ relative: String, lines: [[String: Any]]) throws -> URL {
        let body = try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            .joined(separator: "\n") + "\n"
        return try write(relative, text: body)
    }

    @discardableResult
    func write(_ relative: String, json: [String: Any]) throws -> URL {
        try write(relative, text: String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self))
    }

    @discardableResult
    func write(_ relative: String, text: String) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func mkdir(_ relative: String) throws -> String {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }
}

enum Rec {
    static func claudeUser(_ text: String, cwd: String, meta: Bool = false, mode: String? = nil) -> [String: Any] {
        var rec: [String: Any] = ["type": "user", "cwd": cwd, "isMeta": meta, "message": ["role": "user", "content": text]]
        if let mode { rec["permissionMode"] = mode }
        return rec
    }

    static func claudeToolResult(cwd: String) -> [String: Any] {
        ["type": "user", "cwd": cwd, "message": ["role": "user", "content": [["type": "tool_result", "content": "ok"]]]]
    }
}
