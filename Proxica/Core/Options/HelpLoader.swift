import Foundation

/// Runs `<cli> --version` and `<cli> --help` the way the user's terminal
/// would, so CLIs installed through nvm, npm, uv, or Homebrew are found.
///
/// A GUI app does not inherit the shell's PATH, so the commands run inside
/// the user's login + interactive shell. Markers around the output separate
/// it from anything the shell's startup files print.
enum HelpLoader {
    struct Output {
        var version: String
        var help: String
    }

    enum Failure: Error, CustomStringConvertible {
        case notInstalled(String)
        case timedOut
        case unreadable

        var description: String {
            switch self {
            case .notInstalled(let bin): return "`\(bin)` was not found in your shell."
            case .timedOut: return "Reading the options took too long."
            case .unreadable: return "The CLI's help output could not be read."
            }
        }
    }

    private static let begin = "__PROXICA_BEGIN__"
    private static let split = "__PROXICA_SPLIT__"
    private static let end = "__PROXICA_END__"

    /// Version only; cheap check whether a cached help text is still valid.
    static func version(of cli: CLIKind, timeout: TimeInterval = 15) -> Result<String, Failure> {
        run("\(cli.binary) --version 2>&1", binary: cli.binary, timeout: timeout).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func load(_ cli: CLIKind, timeout: TimeInterval = 20) -> Result<Output, Failure> {
        let script = "\(cli.binary) --version 2>&1; echo \(split); \(cli.binary) --help 2>&1"
        return run(script, binary: cli.binary, timeout: timeout).flatMap { text in
            let parts = text.components(separatedBy: split + "\n")
            guard parts.count == 2 else { return .failure(.unreadable) }
            let help = parts[1]
            guard help.contains("--") else { return .failure(.unreadable) }
            return .success(Output(version: parts[0].trimmingCharacters(in: .whitespacesAndNewlines), help: help))
        }
    }

    private static func run(_ script: String, binary: String, timeout: TimeInterval) -> Result<String, Failure> {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        let wrapped = "command -v \(binary) >/dev/null 2>&1 || { echo \(begin); echo __PROXICA_MISSING__; echo \(end); exit 0; }; echo \(begin); \(script); echo \(end)"
        process.arguments = ["-l", "-i", "-c", wrapped]
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"
        env["NO_COLOR"] = "1"
        env["COLUMNS"] = "200"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice

        do { try process.run() } catch { return .failure(.unreadable) }

        // Read while waiting so a large help text cannot fill the pipe.
        var data = Data()
        let reader = DispatchQueue(label: "com.yakppal.proxica.help-reader")
        let group = DispatchGroup()
        group.enter()
        reader.async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return .failure(.timedOut)
        }
        process.waitUntilExit()

        let text = String(decoding: data, as: UTF8.self)
        guard let b = text.range(of: begin + "\n"), let e = text.range(of: end, range: b.upperBound..<text.endIndex) else {
            return .failure(.unreadable)
        }
        let body = String(text[b.upperBound..<e.lowerBound])
        if body.hasPrefix("__PROXICA_MISSING__") { return .failure(.notInstalled(binary)) }
        return .success(body)
    }
}
