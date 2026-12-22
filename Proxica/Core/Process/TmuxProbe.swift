import Foundation

/// Asks the user's tmux server which ttys belong to tmux panes and whether
/// any client is attached to each pane's session.
///
/// A CLI running inside tmux keeps running when its terminal window closes;
/// only the tmux client goes away. This probe lets the sidebar say
/// "detached" instead of implying a terminal still shows the session, and
/// lets Proxica re-attach with `tmux attach`.
enum TmuxProbe {
    struct Pane: Hashable {
        /// tmux session name, e.g. "healthfood".
        var session: String
        /// Whether at least one tmux client is attached to that session.
        var attached: Bool
    }

    /// tmux is not on a GUI app's PATH; look where installers put it.
    static let binary: String? = {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/opt/local/bin/tmux", "/usr/bin/tmux"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    /// tty name without "/dev/" -> pane info, for the default tmux server.
    /// Empty when tmux is missing or no server is running.
    static func panes(timeout: TimeInterval = 1) -> [String: Pane] {
        guard let binary else { return [:] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["list-panes", "-a", "-F", "#{pane_tty}\t#{session_name}\t#{session_attached}"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        if process.isRunning { process.terminate(); return [:] }
        guard process.terminationStatus == 0 else { return [:] }

        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return parse(text)
    }

    static func parse(_ text: String) -> [String: Pane] {
        var result: [String: Pane] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let tty = (String(parts[0]) as NSString).lastPathComponent
            result[tty] = Pane(session: String(parts[1]), attached: (Int(parts[2]) ?? 0) > 0)
        }
        return result
    }
}
