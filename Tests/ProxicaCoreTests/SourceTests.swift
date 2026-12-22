import SQLCipher
import XCTest
@testable import ProxicaCore

final class ClaudeSourceTests: XCTestCase {
    func testTitlePriorityAndCwdFromTranscript() throws {
        let home = try FakeHome()
        let id = UUID().uuidString.lowercased()
        // Slug is stale (directory was renamed); cwd inside the file wins.
        try home.write(".claude/projects/-old-name/\(id).jsonl", lines: [
            ["type": "mode", "mode": "normal"],
            Rec.claudeUser("<command-name>/model</command-name>", cwd: "/work/new-name"),
            Rec.claudeUser("injected", cwd: "/work/new-name", meta: true),
            Rec.claudeUser("build the sidebar", cwd: "/work/new-name"),
            Rec.claudeToolResult(cwd: "/work/new-name"),
            ["type": "ai-title", "aiTitle": "Sidebar work"],
            ["type": "last-prompt", "lastPrompt": "and tests"],
        ])

        let sessions = ClaudeSource(env: home.env).scan()
        XCTAssertEqual(sessions.count, 1)
        let s = try XCTUnwrap(sessions.first)
        XCTAssertEqual(s.cliSessionId, id)
        XCTAssertEqual(s.cwd, "/work/new-name")
        XCTAssertEqual(s.title, "Sidebar work")
        XCTAssertEqual(s.firstPrompt, "build the sidebar")
    }

    func testCustomTitleBeatsAITitleAndLatestWins() throws {
        let home = try FakeHome()
        let id = UUID().uuidString
        try home.write(".claude/projects/-p/\(id).jsonl", lines: [
            Rec.claudeUser("hello", cwd: "/p"),
            ["type": "custom-title", "customTitle": "first name"],
            ["type": "ai-title", "aiTitle": "AI title"],
            ["type": "custom-title", "customTitle": "renamed"],
        ])
        XCTAssertEqual(ClaudeSource(env: home.env).scan().first?.title, "renamed")
    }

    func testFallsBackToFirstPromptAndSkipsEmptyAndSubagents() throws {
        let home = try FakeHome()
        let id = UUID().uuidString
        try home.write(".claude/projects/-p/\(id).jsonl", lines: [Rec.claudeUser("  fix   the\nbug  ", cwd: "/p")])
        // No cwd, no prompt: skipped.
        try home.write(".claude/projects/-p/\(UUID().uuidString).jsonl", lines: [["type": "mode", "mode": "normal"]])
        // Subagent transcripts live one level deeper and must be ignored.
        try home.write(".claude/projects/-p/\(id)/subagents/agent-1.jsonl", lines: [Rec.claudeUser("sub", cwd: "/p")])
        // Non-uuid names are not sessions.
        try home.write(".claude/projects/-p/notes.jsonl", lines: [Rec.claudeUser("x", cwd: "/p")])

        let sessions = ClaudeSource(env: home.env).scan()
        XCTAssertEqual(sessions.map(\.title), ["fix the bug"])
    }

    func testTitleFoundWhenTranscriptIsLargerThanTailWindow() throws {
        let home = try FakeHome()
        let id = UUID().uuidString
        var lines: [[String: Any]] = [Rec.claudeUser("start", cwd: "/p"), ["type": "ai-title", "aiTitle": "early title"]]
        let filler = String(repeating: "x", count: 1000)
        for _ in 0..<600 { lines.append(["type": "assistant", "message": ["content": filler]]) }
        lines.append(["type": "ai-title", "aiTitle": "late title"])
        try home.write(".claude/projects/-p/\(id).jsonl", lines: lines)
        XCTAssertEqual(ClaudeSource(env: home.env).scan().first?.title, "late title")
    }

    func testRegistryIgnoresDeadProcesses() throws {
        let home = try FakeHome()
        let live = getpid()
        try home.write(".claude/sessions/\(live).json", json: ["pid": live, "sessionId": "abc", "status": "busy", "cwd": "/p"])
        try home.write(".claude/sessions/999999.json", json: ["pid": 999_999, "sessionId": "dead", "status": "idle"])
        let entries = ClaudeSource(env: home.env).registry()
        XCTAssertEqual(entries.map(\.sessionId), ["abc"])
        XCTAssertEqual(ClaudeSource.activity(fromRegistryStatus: "busy"), .busy)
        XCTAssertEqual(ClaudeSource.activity(fromRegistryStatus: "idle"), .idle)
        XCTAssertEqual(ClaudeSource.activity(fromRegistryStatus: "shell"), .idle)
    }
}

final class CodexSourceTests: XCTestCase {
    func testMetaThreadNameAndPromptFiltering() throws {
        let home = try FakeHome()
        let id = "01a0d7da-b8ae-7123-bdc8-763fdce9b48a"
        try home.write(".codex/sessions/2026/09/25/rollout-2026-09-25T10-00-00-\(id).jsonl", lines: [
            ["type": "session_meta", "payload": ["id": id, "cwd": "/work/test", "source": "cli"]],
            ["type": "response_item", "payload": ["type": "message", "role": "user",
                                                  "content": [["type": "input_text", "text": "<environment_context>\n<cwd>/work/test</cwd>"]]]],
            ["type": "response_item", "payload": ["type": "message", "role": "user",
                                                  "content": [["type": "input_text", "text": "refactor the webhook"]]]],
        ])
        var s = try XCTUnwrap(CodexSource(env: home.env).scan().first)
        XCTAssertEqual(s.cliSessionId, id)
        XCTAssertEqual(s.cwd, "/work/test")
        XCTAssertEqual(s.title, "refactor the webhook")
        XCTAssertEqual(s.origin, "cli")

        try home.write(".codex/session_index.jsonl", lines: [
            ["id": id, "thread_name": "Old name"],
            ["id": id, "thread_name": "Webhook refactor"],
        ])
        s = try XCTUnwrap(CodexSource(env: home.env).scan().first)
        XCTAssertEqual(s.title, "Webhook refactor")
    }

    func testSkipsSubagentThreadsAndNonRollouts() throws {
        let home = try FakeHome()
        try home.write(".codex/sessions/2026/09/25/rollout-a.jsonl", lines: [
            ["type": "session_meta", "payload": ["id": "a", "cwd": "/w", "thread_source": "subagent"]],
        ])
        try home.write(".codex/sessions/2026/09/25/other.jsonl", lines: [
            ["type": "session_meta", "payload": ["id": "b", "cwd": "/w"]],
        ])
        XCTAssertTrue(CodexSource(env: home.env).scan().isEmpty)
    }
}

final class GeminiSourceTests: XCTestCase {
    func testResolvesProjectRootFromHash() throws {
        let home = try FakeHome()
        let project = try home.mkdir("work/shop")
        let hash = GeminiSource.projectHash(for: project)
        try home.write(".gemini/tmp/\(hash)/chats/session-2026-09-02T13-52-4fe6ce02.json", json: [
            "sessionId": "4fe6ce02-5ac0-40f9-a1ea-00fd3ed835a1",
            "projectHash": hash,
            "lastUpdated": "2026-09-02T13:52:54.594Z",
            "messages": [["type": "user", "content": "resize images"], ["type": "gemini", "content": "done"]],
        ])
        // An empty launch is skipped.
        try home.write(".gemini/tmp/\(hash)/chats/session-empty.json", json: [
            "sessionId": "e", "projectHash": hash, "messages": [],
        ])

        let source = GeminiSource(env: home.env)
        var sessions = source.scan()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertNil(sessions[0].cwd)

        // No candidates: nothing is resolved, and nothing is read from disk.
        XCTAssertTrue(source.resolve(hashes: [hash], candidates: []).isEmpty)
        // A known cwd inside the project resolves it through its ancestors.
        let found = source.resolve(hashes: [hash], candidates: [project + "/sub/dir"])
        XCTAssertEqual(found[hash], project)
        XCTAssertFalse(source.locate(hash: hash, folder: "/elsewhere"))
        sessions = source.scan()
        XCTAssertEqual(sessions[0].cwd, project)
        XCTAssertEqual(sessions[0].title, "resize images")
        XCTAssertEqual(sessions[0].updatedAt, ISODate.parse("2026-09-02T13:52:54.594Z"))
    }

    func testNamedProjectJSONLLayout() throws {
        // gemini-cli 0.61: ~/.gemini/tmp/<name>/.project_root plus
        // append-only chats/session-*.jsonl (header, messages, $set patches).
        let home = try FakeHome()
        let project = try home.mkdir("work/shopsae")
        let hash = GeminiSource.projectHash(for: project)
        try home.write(".gemini/tmp/shopsae/.project_root", text: project)
        let sid = "e907aebb-c326-4faa-9333-3eecdeddb3ff"
        let context = [["text": "<session_context>\nThis is the Gemini CLI.\n</session_context>"]]
        try home.write(".gemini/tmp/shopsae/chats/session-2026-09-27T03-54-e907aebb.jsonl", lines: [
            ["sessionId": sid, "projectHash": hash, "startTime": "2026-09-27T03:54:38.224Z",
             "lastUpdated": "2026-09-27T03:54:38.224Z", "kind": "main"],
            ["$set": ["messages": [["id": "0", "type": "user", "content": context]]]],
            ["id": "1", "type": "user", "content": [["text": "what's this project? answer in one phrase."]]],
            ["$set": ["lastUpdated": "2026-09-27T03:54:50.000Z"]],
            ["id": "2", "type": "gemini", "content": "A shop."],
            ["$set": ["lastUpdated": "2026-09-27T03:55:10.500Z"]],
            ["$set": ["summary": "Understand what the ShopSAE project is"]],
        ])
        // The same session also written in the old hashed layout, older.
        try home.write(".gemini/tmp/\(hash)/chats/session-2026-09-27T03-54-e907aebb.json", json: [
            "sessionId": sid, "projectHash": hash, "lastUpdated": "2026-09-27T03:54:38.224Z",
            "messages": [["type": "user", "content": "what's this project? answer in one phrase."]],
        ])
        // A launch with only the injected context is empty; subagents are skipped.
        try home.write(".gemini/tmp/shopsae/chats/session-empty.jsonl", lines: [
            ["sessionId": "empty", "projectHash": hash, "kind": "main"],
            ["$set": ["messages": [["id": "0", "type": "user", "content": context]]]],
        ])
        try home.write(".gemini/tmp/shopsae/chats/session-sub.jsonl", lines: [
            ["sessionId": "sub", "projectHash": hash, "kind": "subagent"],
            ["id": "1", "type": "user", "content": [["text": "sub task"]]],
        ])

        let sessions = GeminiSource(env: home.env).scan()
        XCTAssertEqual(sessions.map(\.cliSessionId), [sid])
        let s = try XCTUnwrap(sessions.first)
        XCTAssertEqual(s.cwd, project)
        XCTAssertEqual(s.firstPrompt, "what's this project? answer in one phrase.")
        // Gemini's own summary names the chat, as `gemini --list-sessions` does.
        XCTAssertEqual(s.title, "Understand what the ShopSAE project is")
        XCTAssertEqual(s.updatedAt, ISODate.parse("2026-09-27T03:55:10.500Z"))
        XCTAssertEqual(s.transcriptURL.pathExtension, "jsonl")
        XCTAssertEqual(SessionCommand.resume(s), "gemini --resume \(sid)")
    }

    func testKnownHashMatchesGeminiCLI() {
        // Gemini CLI names ~/.gemini/tmp/<hash> with the sha256 of the
        // absolute path, lowercase hex (checked against a real machine).
        XCTAssertEqual(
            GeminiSource.projectHash(for: "/Users/alex/work/demo").prefix(16),
            "2690fc586c90704d"
        )
    }
}

final class FolderAccessTests: XCTestCase {
    func testProtectedFolders() {
        let home = "/Users/u"
        for p in ["/Users/u/Documents/x", "/Users/u/Desktop", "/Users/u/Downloads/a/b",
                  "/Users/u/Library/CloudStorage/Dropbox/x", "/Users/u/Library/Mobile Documents/com~apple~CloudDocs/p",
                  "/Volumes/Ext/code"] {
            XCTAssertTrue(FolderAccess.isProtected(p, home: home), p)
        }
        for p in ["/Users/u/work/yp/proxica", "/Users/u", "/Users/u/.claude/projects", "/tmp/x", "/Users/u/Library/Caches"] {
            XCTAssertFalse(FolderAccess.isProtected(p, home: home), p)
        }
    }
}

final class LineReaderTests: XCTestCase {
    func testHeadStopsEarlyAndTailDropsPartialLine() throws {
        let home = try FakeHome()
        let text = (0..<1000).map { "line-\($0)" }.joined(separator: "\n")
        let url = try home.write("f.txt", text: text)

        var seen: [String] = []
        LineReader.forEachHeadLine(of: url, chunkSize: 7) { line in
            seen.append(String(decoding: line, as: UTF8.self))
            return seen.count < 3
        }
        XCTAssertEqual(seen, ["line-0", "line-1", "line-2"])

        let tail = LineReader.tailLines(of: url, maxBytes: 20).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(tail.last, "line-999")
        XCTAssertTrue(tail.allSatisfy { $0.hasPrefix("line-") })
    }

    func testTailNeedleSearchReturnsWholeLinesInOrder() throws {
        let home = try FakeHome()
        let lines = (0..<500).map { i in i % 100 == 7 ? "{\"type\":\"ai-title\",\"n\":\(i)}" : "{\"type\":\"assistant\",\"n\":\(i)}" }
        let url = try home.write("t.jsonl", text: lines.joined(separator: "\n") + "\n")
        let hits = LineReader.tailLines(of: url, maxBytes: 4096, containingAny: [Data(#""type":"ai-title""#.utf8)])
            .map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(hits.last, #"{"type":"ai-title","n":407}"#)
        XCTAssertTrue(hits.allSatisfy { $0.hasPrefix("{") && $0.hasSuffix("}") })
        let all = LineReader.tailLines(of: url, maxBytes: 1 << 20, containingAny: [Data(#""type":"ai-title""#.utf8)])
        XCTAssertEqual(all.count, 5)
    }

    func testTitleCleaning() {
        XCTAssertEqual(TitleText.clean("  a\n\n b\t c "), "a b c")
        XCTAssertEqual(TitleText.clean(String(repeating: "x", count: 200), limit: 10).count, 10)
    }
}

final class MetadataStoreTests: XCTestCase {
    func testRoundTripAndEmptyRowsAreDeleted() throws {
        let home = try FakeHome()
        let url = home.root.appendingPathComponent("p.sqlite")
        var store: MetadataStore? = try MetadataStore(url: url)

        var meta = MetadataStore.SessionMeta()
        meta.customName = "Renamed"
        meta.pinned = true
        meta.lastOpened = Date(timeIntervalSince1970: 1000)
        try store!.setMeta(meta, for: "claude:x")
        store!.addGeminiRoots(["h": "/p"])

        // Reopen: data persists and migrations are idempotent.
        store = nil
        store = try MetadataStore(url: url)
        XCTAssertEqual(store!.allMeta()["claude:x"], meta)
        XCTAssertEqual(store!.geminiRoots(), ["h": "/p"])

        try store!.setMeta(.init(), for: "claude:x")
        XCTAssertNil(store!.allMeta()["claude:x"])
    }

    func testFavoritesKeepStarOrderAndPersist() throws {
        let home = try FakeHome()
        let url = home.root.appendingPathComponent("f.sqlite")
        var store: MetadataStore? = try MetadataStore(url: url)
        let folder = MetadataStore.Favorite(kind: .folder, cli: .codex, key: "/work/shop")
        let session = MetadataStore.Favorite(kind: .session, cli: .claude, key: "abc")
        let sameFolderOtherCLI = MetadataStore.Favorite(kind: .folder, cli: .claude, key: "/work/shop")

        store!.setFavorite(session, on: true)
        store!.setFavorite(folder, on: true)
        store!.setFavorite(sameFolderOtherCLI, on: true)
        // Starring again keeps the original position.
        store!.setFavorite(session, on: true)
        XCTAssertEqual(store!.allFavorites(), [session, folder, sameFolderOtherCLI])

        store = nil
        store = try MetadataStore(url: url)
        store!.setFavorite(folder, on: false)
        XCTAssertEqual(store!.allFavorites(), [session, sameFolderOtherCLI])
    }

    func testPinnedSessionsBecomeFavorites() throws {
        let home = try FakeHome()
        let url = home.root.appendingPathComponent("old.sqlite")
        // A database from before favorites: first migration only.
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE session_meta (key TEXT PRIMARY KEY, custom_name TEXT, pinned INTEGER NOT NULL DEFAULT 0,
                archived INTEGER NOT NULL DEFAULT 0, last_opened REAL, launch_options TEXT);
            CREATE TABLE gemini_roots (hash TEXT PRIMARY KEY, path TEXT NOT NULL);
            INSERT INTO session_meta (key, pinned, last_opened) VALUES ('codex:b', 1, 20), ('claude:a', 1, 10);
            INSERT INTO session_meta (key, custom_name, pinned) VALUES ('gemini:c', 'Named', 1);
            INSERT INTO session_meta (key, custom_name) VALUES ('claude:d', 'Kept');
            INSERT INTO session_meta (key, pinned) VALUES ('qwen:e', 1);
            PRAGMA user_version = 1;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let store = try MetadataStore(url: url)
        XCTAssertEqual(store.allFavorites(), [
            .init(kind: .session, cli: .gemini, key: "c"),
            .init(kind: .session, cli: .qwen, key: "e"),
            .init(kind: .session, cli: .claude, key: "a"),
            .init(kind: .session, cli: .codex, key: "b"),
        ])
        let meta = store.allMeta()
        // Rows keep their other data; only the pin is cleared.
        XCTAssertEqual(Set(meta.keys), ["gemini:c", "codex:b", "claude:a", "claude:d"])
        XCTAssertEqual(meta["claude:a"]?.lastOpened, Date(timeIntervalSince1970: 10))
        XCTAssertFalse(meta.values.contains { $0.pinned })
        XCTAssertEqual(meta["gemini:c"]?.customName, "Named")
    }
}

final class ClaudeStyleCloneTests: XCTestCase {
    func testQoderAndCodeBuddyUseClaudeLayout() throws {
        let home = try FakeHome()
        // Qoder: ~/.qoder/projects/<project>/<session-id>.jsonl (+ <id>/state.json)
        try home.write(".qoder/projects/-work-shop/q-123.jsonl", lines: [
            Rec.claudeUser("add checkout page", cwd: "/work/shop"),
            ["type": "custom-title", "customTitle": "Checkout"],
        ])
        try home.write(".qoder/projects/-work-shop/q-123/state.json", json: ["x": 1])
        // CodeBuddy: subagent files live below the session folder.
        let id = UUID().uuidString
        try home.write(".codebuddy/projects/-work-api/\(id).jsonl", lines: [Rec.claudeUser("fix auth", cwd: "/work/api")])
        try home.write(".codebuddy/projects/-work-api/\(id)/agent-a1.jsonl", lines: [Rec.claudeUser("sub", cwd: "/work/api")])

        let scanner = SessionScanner(env: home.env)
        let result = scanner.scan().sessions
        let qoder = try XCTUnwrap(result.first { $0.cli == .qoder })
        XCTAssertEqual(qoder.cliSessionId, "q-123")
        XCTAssertEqual(qoder.title, "Checkout")
        XCTAssertEqual(qoder.cwd, "/work/shop")
        let buddy = result.filter { $0.cli == .codebuddy }
        XCTAssertEqual(buddy.map(\.title), ["fix auth"])
        XCTAssertEqual(SessionCommand.resume(qoder), "qoder -r q-123")
    }
}

final class QwenSourceTests: XCTestCase {
    func testJSONLChatsWithCustomTitle() throws {
        let home = try FakeHome()
        let cwd = "/Users/u/work/qwen-app"
        let dir = ".qwen/projects/\(QwenSource.sanitize(cwd))/chats"
        XCTAssertEqual(QwenSource.sanitize(cwd), "-Users-u-work-qwen-app")
        let sid = "123e4567-e89b-12d3-a456-426614174000"
        try home.write("\(dir)/\(sid).jsonl", lines: [
            ["uuid": "1", "sessionId": sid, "type": "user", "cwd": cwd,
             "message": ["role": "user", "parts": [["text": "/model"]]]],
            ["uuid": "2", "sessionId": sid, "type": "user", "cwd": cwd,
             "message": ["role": "user", "parts": [["text": "write a parser"]]]],
            ["uuid": "3", "sessionId": sid, "type": "assistant", "cwd": cwd, "message": ["role": "model", "parts": [["text": "ok"]]]],
            ["uuid": "4", "sessionId": sid, "type": "system", "subtype": "custom_title", "cwd": cwd,
             "systemPayload": ["customTitle": "Parser work", "titleSource": "manual"]],
        ])
        let s = try XCTUnwrap(QwenSource(env: home.env).scan().first)
        XCTAssertEqual(s.cli, .qwen)
        XCTAssertEqual(s.cliSessionId, sid)
        XCTAssertEqual(s.cwd, cwd)
        XCTAssertEqual(s.title, "Parser work")
        XCTAssertEqual(s.firstPrompt, "write a parser")
        XCTAssertEqual(SessionCommand.resume(s), "qwen --resume \(sid)")
    }

    func testLegacyHashedLayoutResolvesThroughKnownFolders() throws {
        let home = try FakeHome()
        let project = "/work/legacy"
        let hash = GeminiSource.projectHash(for: project)
        try home.write(".qwen/tmp/\(hash)/chats/session-1.json", json: [
            "sessionId": "old-1", "projectHash": hash, "messages": [["type": "user", "content": "old prompt"]],
        ])
        // A Claude session in the same folder supplies the candidate.
        try home.write(".claude/projects/-work-legacy/\(UUID().uuidString).jsonl", lines: [Rec.claudeUser("x", cwd: project)])
        let result = SessionScanner(env: home.env).scan()
        let s = try XCTUnwrap(result.sessions.first { $0.cli == .qwen })
        XCTAssertEqual(s.cwd, project)
        XCTAssertEqual(result.newFolderHashes[hash], project)
    }
}

final class KimiSourceTests: XCTestCase {
    func testKimiCLILayoutWithWorkDirsMetadata() throws {
        let home = try FakeHome()
        let cwd = "/Users/u/work/moon"
        let key = KimiSource.md5(cwd)
        try home.write(".kimi/kimi.json", json: ["work_dirs": [["path": cwd, "kaos": "local", "last_session_id": "s1"]]])
        try home.write(".kimi/sessions/\(key)/s1/wire.jsonl", lines: [
            ["type": "StepBegin", "payload": ["n": 1]],
            ["type": "TurnBegin", "payload": ["user_input": [["type": "text", "text": "summarize logs"]]]],
        ])
        try home.write(".kimi/sessions/\(key)/s1/context.jsonl", lines: [["role": "user", "content": "summarize logs"]])
        try home.write(".kimi/sessions/\(key)/s1/state.json", json: ["custom_title": NSNull()])
        // Session with a custom title.
        try home.write(".kimi/sessions/\(key)/s2/wire.jsonl", lines: [["type": "TurnBegin", "payload": ["user_input": "hi"]]])
        try home.write(".kimi/sessions/\(key)/s2/state.json", json: ["custom_title": "Greeting"])
        // Empty launch.
        try home.write(".kimi/sessions/\(key)/s3/state.json", json: [:])

        let sessions = KimiSource(env: home.env).scan().sorted { $0.cliSessionId < $1.cliSessionId }
        XCTAssertEqual(sessions.map(\.cliSessionId), ["s1", "s2"])
        XCTAssertEqual(sessions.map(\.title), ["summarize logs", "Greeting"])
        XCTAssertEqual(sessions[0].cwd, cwd)
        XCTAssertEqual(sessions[0].origin, "kimi-cli")
        XCTAssertEqual(SessionCommand.resume(sessions[0]), "kimi -S s1")
    }

    func testWorkDirKeyMatchesKimiCode() {
        // encodeWorkDirKey in @moonshot-ai/kimi-code 2.1.1 (checked with a
        // reimplementation of its JavaScript).
        XCTAssertEqual(KimiSource.workDirKey(for: "/Users/u/work/Moon App"), "wd_moon-app_796edbb5c494")
        XCTAssertEqual(KimiSource.workDirKey(for: "/Users/u/work/Moon App/"), "wd_moon-app_796edbb5c494")
        XCTAssertEqual(KimiSource.workDirKey(for: "/"), "wd_workspace_e3b0c44298fc")
    }

    func testKimiCodeLayout() throws {
        // kimi-code 2.1.1: sessions/<wd_ key>/ses_<id>/ with state.json (v2)
        // and agents/main/wire.jsonl; session_index.jsonl names the folder.
        let home = try FakeHome()
        let cwd = "/Users/u/work/Moon App"
        let key = KimiSource.workDirKey(for: cwd)
        let dir = ".kimi-code/sessions/\(key)"
        try home.write(".kimi-code/session_index.jsonl", lines: [
            ["sessionId": "ses_a", "sessionDir": "/x/\(dir)/ses_a", "workDir": cwd],
            ["sessionId": "ses_b", "sessionDir": "/x/\(dir)/ses_b", "workDir": cwd],
        ])
        try home.write("\(dir)/ses_a/state.json", json: [
            "id": "ses_a", "version": 2, "cwd": cwd, "createdAt": 1_790_000_000_000, "updatedAt": 1_790_000_900_000,
            "archived": false, "title": "Refactor the parser", "titleKind": "generated", "isCustomTitle": false,
            "lastPrompt": "and add tests", "agents": [:], "custom": [:],
        ])
        try home.write("\(dir)/ses_a/agents/main/wire.jsonl", lines: [
            ["type": "metadata", "protocol_version": "1.0"],
            ["type": "turn.prompt", "agentId": "main", "input": [["type": "text", "text": "@notes.md"]],
             "origin": ["kind": "system_trigger", "name": "imported_orphan"]],
            ["type": "turn.prompt", "agentId": "main", "input": [["type": "text", "text": "refactor the parser"]],
             "origin": ["kind": "user"]],
            ["type": "context.append_message", "message": ["role": "user", "content": []]],
        ])
        // Older sessions keep state.json in session-meta/ and may lack cwd:
        // the session index names the folder; lastPrompt stands in for the
        // prompt when there is no wire file.
        try home.write("\(dir)/ses_b/session-meta/state.json", json: [
            "id": "ses_b", "updatedAt": 1_790_000_100_000, "lastPrompt": "hello there",
        ])
        // Child sessions belong to their parent; empty launches are skipped.
        try home.write("\(dir)/ses_child/state.json", json: [
            "id": "ses_child", "cwd": cwd, "title": "Subtask",
            "custom": ["parent_session_id": "ses_a", "child_session_kind": "child"],
        ])
        try home.write("\(dir)/ses_empty/state.json", json: ["id": "ses_empty", "version": 2, "cwd": cwd])

        let sessions = KimiSource(env: home.env).scan().sorted { $0.cliSessionId < $1.cliSessionId }
        XCTAssertEqual(sessions.map(\.cliSessionId), ["ses_a", "ses_b"])
        let a = sessions[0], b = sessions[1]
        XCTAssertEqual(a.cwd, cwd)
        XCTAssertEqual(a.title, "Refactor the parser")
        XCTAssertEqual(a.firstPrompt, "refactor the parser")
        XCTAssertEqual(a.updatedAt, Date(timeIntervalSince1970: 1_790_000_900))
        XCTAssertEqual(a.origin, "kimi-code")
        XCTAssertEqual(SessionCommand.resume(a), "kimi -S ses_a")
        XCTAssertEqual(b.cwd, cwd)
        XCTAssertEqual(b.title, "hello there")

        // A folder picked by hand is checked against the wd_ key.
        XCTAssertTrue(SessionScanner(env: home.env).locate(hash: key, folder: cwd))
        XCTAssertFalse(SessionScanner(env: home.env).locate(hash: key, folder: "/elsewhere"))
    }
}

final class TmuxProbeTests: XCTestCase {
    func testParsesPaneList() {
        let panes = TmuxProbe.parse("/dev/ttys020\thealthfood\t0\n/dev/ttys031\twork\t2\nbad line\n")
        XCTAssertEqual(panes["ttys020"], TmuxProbe.Pane(session: "healthfood", attached: false))
        XCTAssertEqual(panes["ttys031"], TmuxProbe.Pane(session: "work", attached: true))
        XCTAssertEqual(panes.count, 2)
    }
}

final class SessionIndexTests: XCTestCase {
    private func session(_ id: String, _ title: String, updated: TimeInterval) -> DiscoveredSession {
        DiscoveredSession(cli: .claude, cliSessionId: id, cwd: "/p", title: title, firstPrompt: nil,
                          updatedAt: Date(timeIntervalSince1970: updated),
                          transcriptURL: URL(fileURLWithPath: "/t/\(id).jsonl"), origin: "cli", process: nil)
    }

    func testMergeWritesOnlyChangesAndKeepsHistory() {
        var running = session("a", "A", updated: 10)
        running.process = SessionProcess(pid: 1, tty: "ttys001", activity: .busy)
        let first = SessionSync.merge(index: [:], scanned: [running, session("b", "B", updated: 5)])
        XCTAssertEqual(first.changed.count, 2)
        XCTAssertNil(first.index["claude:a"]?.process, "process state is never stored")
        XCTAssertEqual(first.merged.first?.process?.pid, 1, "but it is shown")

        // Same scan again: nothing to write.
        let second = SessionSync.merge(index: first.index, scanned: [running, session("b", "B", updated: 5)])
        XCTAssertTrue(second.changed.isEmpty)

        // b's transcript is gone: kept as unavailable history, written once.
        let third = SessionSync.merge(index: second.index, scanned: [session("a", "A2", updated: 11)])
        XCTAssertEqual(Set(third.changed.map(\.id)), ["claude:a", "claude:b"])
        XCTAssertEqual(third.index["claude:b"]?.isAvailable, false)
        XCTAssertEqual(third.merged.map(\.id), ["claude:a", "claude:b"])
        let fourth = SessionSync.merge(index: third.index, scanned: [session("a", "A2", updated: 11)])
        XCTAssertTrue(fourth.changed.isEmpty)
    }

    func testNewChatBeforeFirstPromptIsListedButNotStored() throws {
        let home = try FakeHome()
        let live = getpid()
        let id = UUID().uuidString.lowercased()
        // Claude registered the chat but has not written a transcript yet.
        try home.write(".claude/sessions/\(live).json", json: [
            "pid": live, "sessionId": id, "status": "idle", "cwd": "/p",
            "entrypoint": "cli", "startedAt": 1_790_000_000_000,
        ])
        // Other CLIs come from the real process table; only look at Claude.
        let scanned = SessionScanner(env: home.env).scan().sessions.filter { $0.cli == .claude }
        let pending = try XCTUnwrap(scanned.first)
        XCTAssertTrue(pending.isPending)
        XCTAssertEqual(pending.cliSessionId, id)
        XCTAssertEqual(pending.cwd, "/p")
        XCTAssertEqual(pending.process?.pid, live)

        let sync = SessionSync.merge(index: [:], scanned: scanned)
        XCTAssertNil(sync.index["claude:\(id)"], "a new chat is never stored")
        XCTAssertTrue(sync.changed.isEmpty)
        XCTAssertEqual(sync.merged.map(\.id), ["claude:\(id)"])

        // First prompt: the transcript takes over under the same id.
        try home.write(".claude/projects/-p/\(id).jsonl", lines: [Rec.claudeUser("hello", cwd: "/p")])
        let after = SessionScanner(env: home.env).scan().sessions.filter { $0.cli == .claude }
        XCTAssertEqual(after.map(\.id), ["claude:\(id)"])
        XCTAssertFalse(after[0].isPending)
        XCTAssertEqual(after[0].process?.pid, live)
    }

    func testStoreRoundTripsIndex() throws {
        let home = try FakeHome()
        let store = try MetadataStore(url: home.root.appendingPathComponent("i.sqlite"))
        var gone = session("b", "B", updated: 5)
        gone.isAvailable = false
        store.upsertSessions([session("a", "A", updated: 10), gone])
        store.upsertSessions([session("a", "A renamed", updated: 12)])
        let rows = Dictionary(uniqueKeysWithValues: store.allSessions().map { ($0.id, $0) })
        XCTAssertEqual(rows["claude:a"]?.title, "A renamed")
        XCTAssertEqual(rows["claude:a"]?.updatedAt, Date(timeIntervalSince1970: 12))
        XCTAssertEqual(rows["claude:b"]?.isAvailable, false)
        store.deleteSession(key: "claude:b")
        XCTAssertNil(store.allSessions().first { $0.id == "claude:b" })
    }

}

final class FlagCatalogTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func spec(_ specs: [FlagSpec], _ name: String) throws -> FlagSpec {
        try XCTUnwrap(specs.first { $0.name == name }, "missing --\(name)")
    }

    func testClaudeHelp() throws {
        let specs = FlagCatalog.parse(try fixture("claude-help"))
        XCTAssertGreaterThan(specs.count, 60)
        XCTAssertEqual(try spec(specs, "dangerously-skip-permissions").arity, .boolean)
        XCTAssertEqual(try spec(specs, "add-dir").arity, .multiple)
        XCTAssertEqual(try spec(specs, "model").arity, .single)
        let mode = try spec(specs, "permission-mode")
        XCTAssertTrue(mode.choices.contains("bypassPermissions"))
        XCTAssertTrue(mode.choices.contains("plan"))
        XCTAssertFalse(mode.help.contains("choices"))
        // Alias line "--allowedTools, --allowed-tools <tools...>" keeps the
        // kebab-case name, and its description sits on the next line.
        let allowed = try spec(specs, "allowed-tools")
        XCTAssertTrue(allowed.spellings.contains("--allowedTools"))
        XCTAssertFalse(allowed.help.isEmpty)
        XCTAssertEqual(try spec(specs, "background").name, "background")
        // The Commands section after Options is not parsed as flags.
        XCTAssertNil(specs.first { $0.name == "mcp" })
    }

    func testCodexHelp() throws {
        let specs = FlagCatalog.parse(try fixture("codex-help"))
        XCTAssertEqual(try spec(specs, "sandbox").choices, ["read-only", "workspace-write", "danger-full-access"])
        XCTAssertEqual(try spec(specs, "ask-for-approval").choices.first, "on-request")
        XCTAssertEqual(try spec(specs, "enable").arity, .repeated)
        XCTAssertEqual(try spec(specs, "search").arity, .boolean)
        XCTAssertEqual(try spec(specs, "model").spellings, ["-m", "--model"])
    }

    func testGeminiHelp() throws {
        let specs = FlagCatalog.parse(try fixture("gemini-help"))
        XCTAssertEqual(try spec(specs, "yolo").arity, .boolean)
        XCTAssertEqual(try spec(specs, "model").arity, .single)
        XCTAssertEqual(try spec(specs, "include-directories").arity, .multiple)
        XCTAssertEqual(try spec(specs, "approval-mode").choices, ["default", "auto_edit", "yolo"])
        XCTAssertTrue(try spec(specs, "prompt").deprecated)
        XCTAssertEqual(try spec(specs, "yolo").help.contains("[boolean]"), false)
    }

    func testCurationHidesScriptFlagsAndGroups() throws {
        let specs = FlagCatalog.parse(try fixture("claude-help"))
        let groups = FlagCuration.claude.visible(specs)
        let names = Set(groups.flatMap { $0.1.map(\.name) })
        XCTAssertFalse(names.contains("print"))
        XCTAssertFalse(names.contains("resume"))
        XCTAssertFalse(names.contains("output-format"))
        XCTAssertTrue(names.contains("dangerously-skip-permissions"))
        XCTAssertEqual(groups.first?.0, .permissions)
    }
}

final class CLIProfileTests: XCTestCase {
    private func session(_ cli: CLIKind) -> DiscoveredSession {
        DiscoveredSession(cli: cli, cliSessionId: "x", cwd: "/p", title: "t", firstPrompt: nil, updatedAt: Date(),
                          transcriptURL: URL(fileURLWithPath: "/t"), origin: nil, process: nil)
    }

    func testRenderingAndClaudeResumeRules() {
        var p = CLIProfile(cli: .claude)
        p.settings["model"] = .init(value: "opus", arity: .single)
        p.settings["permission-mode"] = .init(value: "acceptEdits", arity: .single)
        p.settings["add-dir"] = .init(value: "../shared, ~/notes", arity: .multiple)
        p.settings["dangerously-skip-permissions"] = .init(value: "", arity: .boolean)
        p.settings["worktree"] = .init(value: "", arity: .boolean)

        let (new, key) = SessionCommand.new(.claude, profile: p)
        XCTAssertNotNil(key)
        XCTAssertTrue(new.hasSuffix("--add-dir ../shared '~/notes' --dangerously-skip-permissions --model opus --permission-mode acceptEdits --worktree"), new)

        // Resume: model and acceptEdits are restored by Claude; worktree is
        // new-only; skip-permissions and add-dir must be passed again.
        XCTAssertEqual(SessionCommand.resume(session(.claude), profile: p),
                       "claude --resume x --add-dir ../shared '~/notes' --dangerously-skip-permissions")
        p.alwaysApply.insert("model")
        p.settings["permission-mode"]?.value = "plan"
        XCTAssertEqual(SessionCommand.resume(session(.claude), profile: p),
                       "claude --resume x --add-dir ../shared '~/notes' --dangerously-skip-permissions --model opus --permission-mode plan")
        XCTAssertTrue(p.isPermissive)
    }

    func testNewSessionIsNamedAfterItsFolder() {
        let (plain, _) = SessionCommand.new(.claude, profile: nil, sessionId: "x", folder: "/Users/me/work/my app")
        XCTAssertEqual(plain, "claude --session-id x --name 'my app'")
        XCTAssertEqual(SessionCommand.new(.qoder, profile: nil, sessionId: "x", folder: "/w/api").0,
                       "qoder --session-id x --name api")

        // A name set in the options wins; an empty one falls back.
        var p = CLIProfile(cli: .claude)
        p.settings["name"] = .init(value: "Billing", arity: .single)
        XCTAssertEqual(SessionCommand.new(.claude, profile: p, sessionId: "x", folder: "/w/api").0,
                       "claude --session-id x --name Billing")
        p.settings["name"]?.value = " "
        XCTAssertEqual(SessionCommand.new(.claude, profile: p, sessionId: "x", folder: "/w/api").0,
                       "claude --session-id x --name api")
        p.settings["name"] = nil
        p.extraArguments = "-n Mine"
        XCTAssertEqual(SessionCommand.new(.claude, profile: p, sessionId: "x", folder: "/w/api").0,
                       "claude --session-id x -n Mine")

        // CLIs without a display-name flag, and resumes, are unchanged.
        XCTAssertEqual(SessionCommand.new(.codex, profile: nil, folder: "/w/api").0, "codex")
        XCTAssertEqual(SessionCommand.resume(session(.claude), profile: nil), "claude --resume x")
    }

    func testCodexRepeatedFlagsGoBeforeId() {
        var p = CLIProfile(cli: .codex)
        p.settings["enable"] = .init(value: "a,b", arity: .repeated)
        p.settings["sandbox"] = .init(value: "workspace-write", arity: .single)
        XCTAssertEqual(SessionCommand.resume(session(.codex), profile: p),
                       "codex resume --enable a --enable b --sandbox workspace-write x")
        XCTAssertFalse(p.isPermissive)
        p.settings["ask-for-approval"] = .init(value: "never", arity: .single)
        XCTAssertTrue(p.isPermissive)
    }

    func testProfilesPersist() throws {
        let home = try FakeHome()
        let store = try MetadataStore(url: home.root.appendingPathComponent("p.sqlite"))
        var p = CLIProfile(cli: .gemini)
        p.settings["yolo"] = .init(value: "", arity: .boolean)
        store.saveProfile(p, folder: "/w")
        store.saveProfile(CLIProfile(cli: .gemini), folder: "")
        XCTAssertEqual(store.profile(cli: .gemini, folder: "/w"), p)
        XCTAssertEqual(store.allProfiles().count, 2)
        store.deleteProfile(cli: .gemini, folder: "/w")
        XCTAssertNil(store.profile(cli: .gemini, folder: "/w"))
        store.saveHelp(cli: .gemini, version: "0.20.2", help: "Options:\n  --yolo  x  [boolean]")
        XCTAssertEqual(store.cachedHelp(cli: .gemini)?.version, "0.20.2")
    }
}

final class AppearanceTests: XCTestCase {
    func testConfigLinesAndParseRoundTrip() {
        var a = TerminalAppearance()
        a.fontFamily = "JetBrains Mono"; a.fontSize = 13.5; a.theme = "Catppuccin Mocha"
        a.cursorStyle = "bar"; a.cursorBlink = false; a.paddingX = 8; a.lineHeight = 10; a.backgroundOpacity = 0.9
        let lines = a.configLines()
        XCTAssertEqual(lines.prefix(2), ["font-family = \"\"", "font-family = \"JetBrains Mono\""])
        XCTAssertTrue(lines.contains("adjust-cell-height = 10%"))
        XCTAssertTrue(lines.contains("font-size = 13.5"))
        XCTAssertEqual(TerminalAppearance.parse(lines.joined(separator: "\n")), a)
    }

    func testOverlayInherits() {
        var base = TerminalAppearance(); base.fontFamily = "Menlo"; base.fontSize = 12
        var folder = TerminalAppearance(); folder.fontSize = 16
        let eff = folder.over(base)
        XCTAssertEqual(eff.fontFamily, "Menlo")
        XCTAssertEqual(eff.fontSize, 16)
    }

    func testManagedBlockKeepsUserLines() {
        let user = "# my settings\nkeybind = cmd+k=clear_screen\nfont-size = 11\n"
        var a = TerminalAppearance(); a.fontSize = 14
        let once = ConfigBlock.write(a, into: user)
        XCTAssertTrue(once.hasPrefix(user))
        XCTAssertTrue(once.contains(ConfigBlock.begin))
        XCTAssertEqual(ConfigBlock.effective(in: once).fontSize, 14, "block sits last and wins")
        XCTAssertEqual(ConfigBlock.managed(in: once).fontSize, 14)

        // Rewriting replaces the block instead of adding another.
        a.fontSize = 15
        let twice = ConfigBlock.write(a, into: once)
        XCTAssertEqual(twice.components(separatedBy: ConfigBlock.begin).count, 2)
        XCTAssertEqual(ConfigBlock.effective(in: twice).fontSize, 15)
        XCTAssertTrue(twice.hasPrefix(user))

        // Clearing everything removes the block.
        let cleared = ConfigBlock.write(TerminalAppearance(), into: twice)
        XCTAssertFalse(cleared.contains(ConfigBlock.begin))
        XCTAssertEqual(ConfigBlock.effective(in: cleared).fontSize, 11)
    }

    func testProfileWithoutAppearanceStillDecodes() throws {
        let old = #"{"cli":"claude","settings":{},"alwaysApply":[],"extraArguments":""}"#
        let p = try JSONDecoder().decode(CLIProfile.self, from: Data(old.utf8))
        XCTAssertNil(p.appearance)
    }
}

final class TerminalThemeTests: XCTestCase {
    func testParseKeepsUnknownKeysAndRoundTrips() {
        let text = """
        palette = 2=#A6E3A1
        palette = 12=89b4fa
        background = 1e1e2e
        foreground = #cdd6f4
        cursor-color = #f5e0dc
        cursor-text = #11111b
        selection-background = #585b70
        selection-foreground = #cdd6f4
        """
        let t = TerminalTheme.parse(text)
        XCTAssertEqual(t.palette[2], "#a6e3a1")
        XCTAssertEqual(t.palette[12], "#89b4fa")
        XCTAssertEqual(t.palette[0], TerminalTheme.xtermPalette[0])
        XCTAssertEqual(t.background, "#1e1e2e")
        XCTAssertEqual(t.cursor, "#f5e0dc")
        XCTAssertEqual(t.selection, "#585b70")
        XCTAssertEqual(t.extras.map(\.key), ["cursor-text", "selection-foreground"])
        XCTAssertNil(t.name)
        XCTAssertTrue(t.isDark)

        var named = t
        named.name = "Mocha, greener"
        XCTAssertEqual(TerminalTheme.parse(named.text()), named)
    }

    func testContrastAndFileNames() {
        XCTAssertEqual(TerminalTheme.contrast("#ffffff", "#000000") ?? 0, 21, accuracy: 0.01)
        XCTAssertEqual(TerminalTheme.contrast("#777777", "#777777") ?? 0, 1, accuracy: 0.01)
        XCTAssertNil(TerminalTheme.contrast("red", "#000000"))
        XCTAssertFalse(TerminalTheme.parse("background = #ffffff").isDark)

        XCTAssertEqual(TerminalTheme.fileName(for: "  light:dark/mix "), "light-dark-mix")
        XCTAssertEqual(TerminalTheme.fileName(for: "..hidden"), "hidden")
        XCTAssertEqual(TerminalTheme.fileName(for: "   "), "Theme")
    }
}

final class FolderMoveTests: XCTestCase {
    func testMovesApplyToSubfoldersAndChains() {
        let moves = FolderMoves(["/w/app-old": "/w/app", "/w/app/old": "/w/app/new"])
        XCTAssertEqual(moves.apply("/w/app-old"), "/w/app")
        XCTAssertEqual(moves.apply("/w/app-old/src"), "/w/app/src")
        XCTAssertEqual(moves.apply("/w/app-old/old/x"), "/w/app/new/x", "follows a chain")
        XCTAssertEqual(moves.apply("/w/app-oldx"), "/w/app-oldx", "a sibling with a longer name is not inside")
        XCTAssertEqual(moves.apply("/w/other"), "/w/other")
        XCTAssertNil(moves.apply(nil))
        XCTAssertTrue(FolderMoves(["/": "/x", "/a": "/a/"]).isEmpty, "root and no-op moves are ignored")
    }

    func testStoreCarriesFolderOptionsAndFavorites() throws {
        let home = try FakeHome()
        let store = try MetadataStore(url: home.root.appendingPathComponent("m.sqlite"))
        store.saveProfile(CLIProfile(cli: .claude), folder: "/w/plat_oon")
        store.saveProfile(CLIProfile(cli: .claude), folder: "/w/plat_oon/sub")
        store.saveProfile(CLIProfile(cli: .codex), folder: "/w/platXoon")
        var own = CLIProfile(cli: .codex)
        own.extraArguments = "--own"
        store.saveProfile(CLIProfile(cli: .codex), folder: "/w/plat_oon")
        store.saveProfile(own, folder: "/w/proxica")
        store.setFavorite(.init(kind: .folder, cli: .claude, key: "/w/plat_oon"), on: true)

        store.saveFolderMove(old: "/w/plat_oon", new: "/w/proxica")

        let profiles = store.allProfiles()
        XCTAssertNotNil(profiles["claude|/w/proxica"])
        XCTAssertNotNil(profiles["claude|/w/proxica/sub"])
        XCTAssertNotNil(profiles["codex|/w/platXoon"], "\"_\" is not a wildcard")
        XCTAssertEqual(profiles["codex|/w/proxica"]?.extraArguments, "--own", "the new folder's own options win")
        XCTAssertEqual(store.allFavorites().map(\.key), ["/w/proxica"])
        XCTAssertEqual(store.folderMoves(), ["/w/plat_oon": "/w/proxica"])
    }

    func testRunningSessionTeachesTheMove() throws {
        let home = try FakeHome()
        let live = home.root.appendingPathComponent("proxica").path
        try FileManager.default.createDirectory(atPath: live, withIntermediateDirectories: true)
        let gone = home.root.appendingPathComponent("app-old").path
        let running = UUID().uuidString.lowercased(), stopped = UUID().uuidString.lowercased()
        try home.write(".claude/projects/-app-old/\(running).jsonl", lines: [Rec.claudeUser("build it", cwd: gone)])
        try home.write(".claude/projects/-app-old/\(stopped).jsonl", lines: [Rec.claudeUser("older", cwd: gone + "/app")])
        try home.write(".claude/sessions/\(getpid()).json", json: [
            "pid": getpid(), "sessionId": running, "status": "idle", "cwd": live,
        ])

        let result = SessionScanner(env: home.env).scan()
        XCTAssertEqual(result.newFolderMoves, [gone: live])
        let byId = Dictionary(uniqueKeysWithValues: result.sessions.filter { $0.cli == .claude }.map { ($0.cliSessionId, $0) })
        XCTAssertEqual(byId[running]?.cwd, live)
        XCTAssertEqual(byId[stopped]?.cwd, live + "/app", "sessions from subfolders move too")
    }
}

final class SessionDraftTests: XCTestCase {
    private func scanned(_ cli: CLIKind, _ id: String, folder: String, pending: Bool = false, running: Bool = false) -> DiscoveredSession {
        var s = DiscoveredSession(cli: cli, cliSessionId: id, cwd: folder, title: "t", firstPrompt: nil,
                                  updatedAt: Date(), transcriptURL: URL(fileURLWithPath: "/t"), projectHash: nil, origin: nil)
        s.isPending = pending
        if running { s.process = SessionProcess(pid: 1, tty: "ttys001", activity: .idle) }
        return s
    }

    func testDraftWithIdIsListedUntilItsTranscriptAppears() {
        let d = SessionDraft(cli: .claude, sessionId: "abc", folder: "/w")
        // Never prompted, not running: listed as a new chat.
        var out = DraftResolver.resolve([d], scanned: [], newKeys: [])
        XCTAssertEqual(out.rows.map(\.id), ["claude:abc"])
        XCTAssertTrue(out.rows[0].isPending)
        XCTAssertNil(out.rows[0].process)
        XCTAssertTrue(out.superseded.isEmpty)

        // Running without a transcript: the running row stands in.
        out = DraftResolver.resolve([d], scanned: [scanned(.claude, "abc", folder: "/w", pending: true, running: true)], newKeys: [])
        XCTAssertTrue(out.rows.isEmpty)
        XCTAssertTrue(out.superseded.isEmpty)

        // First prompt: the CLI's session replaces the draft.
        out = DraftResolver.resolve([d], scanned: [scanned(.claude, "abc", folder: "/w")], newKeys: ["claude:abc"])
        XCTAssertEqual(out.superseded, [d])
        XCTAssertTrue(out.rows.isEmpty)
    }

    func testDraftWithoutIdIsClaimedByTheNextNewSessionThere() {
        let older = SessionDraft(cli: .codex, sessionId: nil, folder: "/w", createdAt: Date(timeIntervalSince1970: 1))
        let newer = SessionDraft(cli: .codex, sessionId: nil, folder: "/w", createdAt: Date(timeIntervalSince1970: 2))
        let elsewhere = SessionDraft(cli: .codex, sessionId: nil, folder: "/x")
        let old = scanned(.codex, "old", folder: "/w")
        let fresh = scanned(.codex, "new", folder: "/w")

        let out = DraftResolver.resolve([newer, older, elsewhere], scanned: [old, fresh], newKeys: ["codex:new"])
        XCTAssertEqual(out.superseded, [older], "one new session claims one draft, oldest first")
        XCTAssertEqual(Set(out.rows.map(\.id)), [newer.key, elsewhere.key])

        // A running new chat in that folder stands in for the draft.
        let running = DraftResolver.resolve([newer], scanned: [scanned(.codex, "new-7", folder: "/w", pending: true, running: true)], newKeys: [])
        XCTAssertTrue(running.rows.isEmpty)
    }

    func testDraftsPersistAndFollowFolderMoves() throws {
        let home = try FakeHome()
        let store = try MetadataStore(url: home.root.appendingPathComponent("d.sqlite"))
        let a = SessionDraft(cli: .claude, sessionId: "abc", folder: "/w/old", createdAt: Date(timeIntervalSince1970: 10))
        let b = SessionDraft(cli: .gemini, sessionId: nil, folder: "/w/other", createdAt: Date(timeIntervalSince1970: 20))
        store.saveDraft(a)
        store.saveDraft(b)
        store.saveFolderMove(old: "/w/old", new: "/w/new")
        let loaded = Dictionary(uniqueKeysWithValues: store.allDrafts().map { ($0.key, $0) })
        XCTAssertEqual(loaded[a.key]?.folder, "/w/new")
        XCTAssertEqual(loaded[b.key], b)
        store.deleteDrafts(keys: [a.key])
        XCTAssertEqual(store.allDrafts().map(\.key), [b.key])
    }
}
