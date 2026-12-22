import Foundation

/// Folders that were renamed or moved: old path -> new path.
///
/// CLIs record the folder a session started in and never update it, so after
/// `mv app-old app` every old session still names `.../app-old`. Moves
/// are learned from running sessions (the process's real folder follows the
/// rename) or set with Locate Folder, and apply to subfolders too.
struct FolderMoves: Equatable {
    private(set) var moves: [String: String] = [:]

    init(_ moves: [String: String] = [:]) {
        for (old, new) in moves { add(old: old, new: new) }
    }

    var isEmpty: Bool { moves.isEmpty }

    mutating func add(old: String, new: String) {
        let o = Self.clean(old), n = Self.clean(new)
        guard o != n, !o.isEmpty, !n.isEmpty, o != "/" else { return }
        moves[o] = n
    }

    /// Where `path` is now. Follows chains (a -> b -> c) and applies a
    /// folder's move to everything inside it; the closest moved ancestor wins.
    func apply(_ path: String?) -> String? {
        guard var current = path, !moves.isEmpty else { return path }
        for _ in 0..<8 {
            guard let (old, new) = closestMove(for: current) else { break }
            current = new + current.dropFirst(old.count)
        }
        return current
    }

    private func closestMove(for path: String) -> (String, String)? {
        var candidate = path
        while !candidate.isEmpty, candidate != "/" {
            if let new = moves[candidate] { return (candidate, new) }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
        return nil
    }

    private static func clean(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
