import Foundation

/// A chat started from Proxica that has no transcript yet.
///
/// CLIs write a transcript only after the first prompt, so a chat opened and
/// closed without one would leave no trace. Proxica records it when it
/// starts it, lists it as a new chat, and drops the draft once the CLI's own
/// session appears.
struct SessionDraft: Equatable {
    var cli: CLIKind
    /// The id passed with `--session-id`, for CLIs that take one; the real
    /// session will have the same id.
    var sessionId: String?
    /// For other CLIs, a Proxica-made id ("draft-…").
    var draftId: String
    var folder: String
    var createdAt: Date

    var key: String { DiscoveredSession.key(cli: cli, cliSessionId: sessionId ?? draftId) }

    init(cli: CLIKind, sessionId: String?, folder: String, createdAt: Date = Date(),
         draftId: String = "draft-" + UUID().uuidString.lowercased()) {
        self.cli = cli
        self.sessionId = sessionId
        self.draftId = draftId
        self.folder = folder
        self.createdAt = createdAt
    }

    /// The row the sidebar shows for it.
    var session: DiscoveredSession {
        var s = DiscoveredSession(cli: cli, cliSessionId: sessionId ?? draftId, cwd: folder, title: "New chat",
                                  firstPrompt: nil, updatedAt: createdAt,
                                  transcriptURL: URL(fileURLWithPath: "/dev/null"), projectHash: nil, origin: nil)
        s.isPending = true
        return s
    }
}

enum DraftResolver {
    struct Outcome {
        /// Rows to list: drafts not represented by anything else.
        var rows: [DiscoveredSession]
        /// Drafts the CLI's own session has replaced; delete them.
        var superseded: [SessionDraft]
    }

    /// - Parameters:
    ///   - scanned: this scan's sessions, including running new chats
    ///     without a transcript (`isPending`).
    ///   - newKeys: sessions seen for the first time in this scan.
    static func resolve(_ drafts: [SessionDraft], scanned: [DiscoveredSession], newKeys: Set<String>) -> Outcome {
        let byKey = Dictionary(scanned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // New sessions without a known id, per CLI and folder, oldest first,
        // each claimed by one draft.
        var fresh: [String: [DiscoveredSession]] = [:]
        for s in scanned where !s.isPending && newKeys.contains(s.id) {
            fresh[s.cli.rawValue + "|" + (s.cwd ?? ""), default: []].append(s)
        }

        var rows: [DiscoveredSession] = []
        var superseded: [SessionDraft] = []
        for draft in drafts.sorted(by: { $0.createdAt < $1.createdAt }) {
            if draft.sessionId != nil {
                guard let found = byKey[draft.key] else { rows.append(draft.session); continue }
                // A transcript now exists; while it runs without one, the
                // running row stands in for the draft.
                if !found.isPending { superseded.append(draft) }
                continue
            }
            let place = draft.cli.rawValue + "|" + draft.folder
            if var candidates = fresh[place], !candidates.isEmpty {
                candidates.removeFirst()
                fresh[place] = candidates
                superseded.append(draft)
                continue
            }
            let runningHere = scanned.contains { $0.isPending && $0.process != nil && $0.cli == draft.cli && $0.cwd == draft.folder }
            if !runningHere { rows.append(draft.session) }
        }
        return Outcome(rows: rows, superseded: superseded)
    }
}
