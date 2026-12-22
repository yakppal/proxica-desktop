import Darwin
import Foundation

/// A snapshot of processes, read with sysctl and libproc (no `ps`/`lsof`
/// subprocesses), so it is cheap enough to refresh every few seconds.
struct ProcessInfoEntry: Hashable {
    var pid: Int32
    var ppid: Int32
    /// Kernel command name, at most 16 characters ("claude", "node", "codex").
    var command: String
    /// Controlling terminal without "/dev/", e.g. "ttys012".
    var tty: String?
    var startTime: Date
}

enum ProcessTable {
    static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// All processes of the current user.
    static func snapshot() -> [ProcessInfoEntry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }

        // Processes can appear between the two calls; leave headroom.
        size += size / 8
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else { return [] }
        let actual = size / MemoryLayout<kinfo_proc>.stride

        var ttyNames: [dev_t: String?] = [:]
        return procs.prefix(actual).map { kp in
            let command = cString(from: kp.kp_proc.p_comm)
            let tdev = kp.kp_eproc.e_tdev
            var tty: String?
            if tdev != -1 {
                if let cached = ttyNames[tdev] {
                    tty = cached
                } else {
                    tty = devname(tdev, S_IFCHR).map { String(cString: $0) }
                    ttyNames[tdev] = tty
                }
            }
            let tv = kp.kp_proc.p_starttime
            return ProcessInfoEntry(
                pid: kp.kp_proc.p_pid,
                ppid: kp.kp_eproc.e_ppid,
                command: command,
                tty: tty,
                startTime: Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
            )
        }
    }

    /// Full argv of a process (KERN_PROCARGS2). Empty when not permitted.
    static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // Skip the executable path and the NUL padding after it.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }

        var args: [String] = []
        while args.count < Int(argc), index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args
    }

    /// Current working directory of a process.
    static func cwd(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let s = cString(from: info.pvi_cdir.vip_path)
        return s.isEmpty ? nil : s
    }

    /// Decodes a fixed-size C char array (imported as a tuple) up to its NUL.
    static func cString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}

/// Running CLI processes that are not in Claude's registry.
struct CLIProcess: Hashable {
    var cli: CLIKind
    var pid: Int32
    var tty: String?
    var cwd: String?
    /// Session id named on the command line (`codex resume <id>`,
    /// `gemini --resume <id>`), when present.
    var sessionIdArgument: String?
    /// Resumes or continues an earlier session rather than starting one.
    var resumes = false
    var startTime: Date
}

enum CLIProcessFinder {
    /// How to recognize each CLI's interactive process.
    struct Matcher {
        var cli: CLIKind
        /// Kernel command names of a native binary.
        var commands: Set<String>
        /// For script CLIs run by an interpreter (node, python, bun): an
        /// argument ending in one of these, or containing a package id.
        var scriptSuffixes: [String]
        var packageIds: [String]
        /// Flags whose value is a session id.
        var sessionFlags: [String]
        /// Flags (or subcommands) that continue an earlier session. A
        /// `--session-id` for a new chat is not one of them.
        var resumeFlags: Set<String> = ["resume", "--resume", "-r", "--continue", "-c", "--last", "--session", "-S"]
        /// Arguments that mean a non-interactive run or a helper process.
        var excluded: Set<String>
    }

    static let matchers: [Matcher] = [
        Matcher(cli: .codex, commands: ["codex"], scriptSuffixes: [], packageIds: [],
                sessionFlags: ["resume"],
                excluded: ["app-server", "mcp", "mcp-server", "exec-server", "remote-control", "proto", "exec"]),
        Matcher(cli: .gemini, commands: ["gemini"], scriptSuffixes: ["/gemini"], packageIds: ["@google/gemini-cli"],
                sessionFlags: ["--resume", "-r"], excluded: ["-p", "--prompt", "--list-sessions"]),
        Matcher(cli: .qwen, commands: ["qwen"], scriptSuffixes: ["/qwen"], packageIds: ["@qwen-code/"],
                sessionFlags: ["--resume", "-r"], excluded: ["-p", "--prompt", "--list-sessions"]),
        Matcher(cli: .kimi, commands: ["kimi"], scriptSuffixes: ["/kimi"], packageIds: ["kimi_cli", "kimi-cli", "kimi-code"],
                sessionFlags: ["-S", "--session", "-r", "--resume"], excluded: ["--print", "-p", "--prompt", "acp", "mcp"]),
        Matcher(cli: .qoder, commands: ["qoder", "qodercli"], scriptSuffixes: ["/qoder", "/qodercli"], packageIds: ["qodercli", "@qoder"],
                sessionFlags: ["-r", "--resume", "--session-id"], excluded: ["-p", "--print", "--list-sessions"]),
        Matcher(cli: .codebuddy, commands: ["codebuddy"], scriptSuffixes: ["/codebuddy"], packageIds: ["codebuddy-code"],
                sessionFlags: ["-r", "--resume", "--session-id"], excluded: ["-p", "--print"]),
    ]

    private static let interpreters: Set<String> = ["node", "bun", "deno"]

    private static func isInterpreter(_ command: String) -> Bool {
        interpreters.contains(command) || command.lowercased().hasPrefix("python")
    }

    /// Finds interactive CLI processes other than Claude Code, which has
    /// its own registry.
    static func find(in table: [ProcessInfoEntry]) -> [CLIProcess] {
        var result: [CLIProcess] = []
        for p in table {
            let direct = matchers.filter { $0.commands.contains(p.command) }
            guard !direct.isEmpty || isInterpreter(p.command) else { continue }

            let args = ProcessTable.arguments(of: p.pid)
            // Look at the first few arguments only: the script path, not
            // file names the CLI was asked to open.
            let head = args.prefix(3)
            let matcher = direct.first ?? matchers.first { m in
                head.contains { a in m.scriptSuffixes.contains { a.hasSuffix($0) } || m.packageIds.contains { a.contains($0) } }
            }
            guard let m = matcher else { continue }
            // Exclusions apply to the subcommand position and to flags, not
            // to prompt text passed as an argument.
            let rest = args.dropFirst(isInterpreter(p.command) ? 2 : 1)
            if let sub = rest.first, m.excluded.contains(sub) { continue }
            if rest.contains(where: { $0.hasPrefix("-") && m.excluded.contains($0) }) { continue }

            result.append(CLIProcess(
                cli: m.cli, pid: p.pid, tty: p.tty, cwd: ProcessTable.cwd(of: p.pid),
                sessionIdArgument: m.sessionFlags.lazy.compactMap { value(after: $0, in: args) }.first,
                resumes: rest.contains { m.resumeFlags.contains($0) },
                startTime: p.startTime))
        }

        // Launchers often re-exec the CLI as a child (node relaunching
        // itself, npm shims). Keep the innermost process of each chain.
        let matched = Dictionary(result.map { ($0.pid, $0.cli) }, uniquingKeysWith: { a, _ in a })
        let parentOfMatch = Set(table.filter { matched[$0.pid] != nil && matched[$0.ppid] == matched[$0.pid] }.map(\.ppid))
        return result.filter { !parentOfMatch.contains($0.pid) }
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let v = args[i + 1]
        return v.hasPrefix("-") ? nil : v
    }
}
