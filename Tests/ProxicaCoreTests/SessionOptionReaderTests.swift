import XCTest
@testable import ProxicaCore

final class SessionOptionReaderTests: XCTestCase {
    private func session(_ cli: CLIKind, _ url: URL, cwd: String? = "/p") -> DiscoveredSession {
        DiscoveredSession(cli: cli, cliSessionId: "x", cwd: cwd, title: "t", firstPrompt: nil, updatedAt: Date(),
                          transcriptURL: url, origin: nil, process: nil)
    }

    func testClaudeModelRemoteControlAndPermissionMode() throws {
        let home = try FakeHome()
        let url = try home.write(".claude/projects/-p/x.jsonl", lines: [
            ["type": "permission-mode", "permissionMode": "acceptEdits"],
            Rec.claudeUser("hello", cwd: "/p", mode: "acceptEdits"),
            Rec.claudeUser("<command-name>/model</command-name>", cwd: "/p"),
            Rec.claudeUser("<local-command-stdout>Set model to `Opus 5.5` and saved as your default for new sessions · Fast mode ON</local-command-stdout>", cwd: "/p"),
            Rec.claudeUser("<command-name>/model</command-name>", cwd: "/p"),
            Rec.claudeUser("<local-command-stdout>Set model to `Fable 5.1` and saved as your default for new sessions</local-command-stdout>", cwd: "/p"),
            ["type": "system", "subtype": "local_command", "content": "<command-name>/remote-control</command-name>"],
            Rec.claudeUser("go", cwd: "/p", mode: "plan"),
            Rec.claudeUser("go on", cwd: "/p", mode: "auto"),
            // Stale: Claude doesn't update these on shift+tab.
            ["type": "permission-mode", "permissionMode": "acceptEdits"],
        ])
        let changes = SessionOptionReader.changes(in: session(.claude, url))
        XCTAssertEqual(changes.map(\.name), ["model", "remote-control", "permission-mode"])
        XCTAssertEqual(changes[0].setting.value, "fable")
        XCTAssertEqual(changes[0].displayValue, "Fable 5.1")
        XCTAssertEqual(changes[1].setting.arity, .boolean)
        XCTAssertEqual(changes[2].setting.value, "auto")
        XCTAssertEqual(changes[2].displayValue, "Auto")
    }

    func testClaudeIgnoresPlanModeAndUnknownModels() throws {
        let home = try FakeHome()
        let url = try home.write(".claude/projects/-p/y.jsonl", lines: [
            Rec.claudeUser("hi", cwd: "/p", mode: "default"),
            Rec.claudeUser("<local-command-stdout>Set model to `Default (recommended)`</local-command-stdout>", cwd: "/p"),
            Rec.claudeUser("plan it", cwd: "/p", mode: "plan"),
        ])
        XCTAssertEqual(SessionOptionReader.changes(in: session(.claude, url)), [])

        // "default" in the transcript is `--permission-mode manual`.
        let manual = try home.write(".claude/projects/-p/z.jsonl", lines: [
            Rec.claudeUser("hi", cwd: "/p", mode: "auto"),
            Rec.claudeUser("now ask me", cwd: "/p", mode: "default"),
        ])
        XCTAssertEqual(SessionOptionReader.changes(in: session(.claude, manual)).map(\.setting.value), ["manual"])
    }

    func testEffortCommandAndCurrentEffort() throws {
        let home = try FakeHome()
        let url = try home.write(".claude/projects/-p/e.jsonl", lines: [
            Rec.claudeUser("hi", cwd: "/p"),
            ["type": "assistant", "effort": "medium", "message": ["role": "assistant", "content": "ok"]],
            Rec.claudeUser("<local-command-stdout>Set effort level to max (this session only): Maximum capability</local-command-stdout>", cwd: "/p"),
            ["type": "assistant", "effort": "max", "message": ["role": "assistant", "content": "ok"]],
        ])
        let s = session(.claude, url)
        XCTAssertEqual(SessionOptionReader.changes(in: s), [ObservedOption(name: "effort", setting: .init(value: "max", arity: .single), label: nil)])
        XCTAssertEqual(SessionOptionReader.currentEffort(in: s), "max")

        let codex = try home.write(".codex/sessions/2026/01/01/rollout-e.jsonl", lines: [
            ["type": "turn_context", "payload": ["model": "gpt-5.6", "effort": "low"]],
            ["type": "turn_context", "payload": ["model": "gpt-5.6", "effort": "high"]],
        ])
        XCTAssertEqual(SessionOptionReader.currentEffort(in: session(.codex, codex)), "high")
        XCTAssertNil(SessionOptionReader.currentEffort(in: session(.gemini, url)))
    }

    func testCodexChangesAgainstFirstTurn() throws {
        let home = try FakeHome()
        func turn(_ model: String, _ approval: String, _ sandbox: String) -> [String: Any] {
            ["type": "turn_context", "payload": ["model": model, "approval_policy": approval,
                                                 "sandbox_policy": ["type": sandbox]]]
        }
        let url = try home.write(".codex/sessions/2026/01/01/rollout-a.jsonl", lines: [
            ["type": "session_meta", "payload": ["id": "x", "cwd": "/p"]],
            turn("gpt-5.6-sol", "on-request", "workspace-write"),
            turn("gpt-5.6-sol", "on-request", "workspace-write"),
            turn("gpt-5.6", "never", "workspace-write"),
        ])
        let changes = SessionOptionReader.changes(in: session(.codex, url))
        XCTAssertEqual(changes.map { $0.name + "=" + $0.setting.value }, ["ask-for-approval=never", "model=gpt-5.6"])
        XCTAssertEqual(changes[0].displayValue, "Never")

        // Back to the starting values: nothing changed.
        let same = try home.write(".codex/sessions/2026/01/01/rollout-b.jsonl", lines: [
            turn("gpt-5.6-sol", "on-request", "workspace-write"),
            turn("gpt-5.6", "never", "read-only"),
            turn("gpt-5.6-sol", "on-request", "workspace-write"),
        ])
        XCTAssertEqual(SessionOptionReader.changes(in: session(.codex, same)), [])
    }

    func testGeminiModelChange() throws {
        let home = try FakeHome()
        let url = try home.write(".gemini/tmp/p/chats/session-1.jsonl", lines: [
            ["sessionId": "x", "projectHash": "h"],
            ["type": "user", "content": "hi"],
            ["type": "gemini", "model": "gemini-3.8-flash", "content": "hello"],
            ["type": "gemini", "model": "gemini-3.8-pro", "content": "more"],
        ])
        let changes = SessionOptionReader.changes(in: session(.gemini, url))
        XCTAssertEqual(changes, [ObservedOption(name: "model", setting: .init(value: "gemini-3.8-pro", arity: .single), label: nil)])
    }

    func testPromptsOnlyWhenSavedOptionsDiffer() throws {
        let home = try FakeHome()
        let url = try home.write("t.jsonl", text: "")
        let s = session(.claude, url)
        let model = ObservedOption(name: "model", setting: .init(value: "fable", arity: .single), label: "Fable 5.1")
        let remote = ObservedOption(name: "remote-control", setting: .init(value: "", arity: .boolean), label: "on")

        var p = CLIProfile(cli: .claude)
        // Nothing saved yet: both changes can be pinned to the folder.
        let fresh = OptionPrompt.prompts(for: s, changes: [model, remote], profile: p)
        XCTAssertEqual(fresh.map(\.option.name), ["model", "remote-control"])
        XCTAssertNil(fresh[0].savedLabel)

        p.settings["model"] = .init(value: "opus", arity: .single)
        p.settings["remote-control"] = .init(value: "", arity: .boolean)
        let prompts = OptionPrompt.prompts(for: s, changes: [model, remote], profile: p)
        XCTAssertEqual(prompts.map(\.option.name), ["model"])
        XCTAssertEqual(prompts[0].savedLabel, "opus")
        XCTAssertEqual(prompts[0].id, "claude:x|model=fable")

        p.settings["model"]?.value = "fable"
        XCTAssertEqual(OptionPrompt.prompts(for: s, changes: [model, remote], profile: p), [])
        XCTAssertEqual(OptionPrompt.prompts(for: session(.claude, url, cwd: nil), changes: [model], profile: CLIProfile(cli: .claude)), [])
    }
}
