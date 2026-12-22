import Foundation
import SQLCipher

/// Proxica's own data about sessions: user renames, favorites, archive
/// state, launch options, and Gemini project roots. The CLIs' files stay the
/// source of truth for everything else.
///
/// Stored in ~/Library/Application Support/Proxica/proxica.sqlite with
/// SQLCipher. Given a key, the whole file (and its WAL) is AES-256
/// encrypted; a file that doesn't open with that key (including a plain one)
/// throws `cannotDecrypt`. Without a key it is a plain SQLite file (Debug
/// builds, tests). All access is serialized on one queue.
final class MetadataStore {
    struct SessionMeta: Equatable, Codable {
        var customName: String?
        var pinned = false
        var archived = false
        var lastOpened: Date?
        /// Unused since options moved to folder profiles; kept so older
        /// databases still decode.
        var launchOptions: String?
    }

    enum StoreError: Error, Equatable, CustomStringConvertible {
        case sqlite(String)
        /// The file is encrypted with another key (or none was given).
        case cannotDecrypt
        var description: String {
            switch self {
            case .sqlite(let m): return "sqlite: \(m)"
            case .cannotDecrypt: return "the database can't be decrypted with this key"
            }
        }
    }

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.yakppal.proxica.metadata")

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Proxica", isDirectory: true).appendingPathComponent("proxica.sqlite")
    }

    /// - Parameter key: 32 random bytes to encrypt the file with; nil for a
    ///   plain file.
    init(url: URL = MetadataStore.defaultURL, key: Data? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        db = try Self.open(url, key: key)
        try migrate()
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: Encryption

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// A raw key: used as the AES key directly, so no password derivation.
    private static func keyLiteral(_ key: Data) -> String { "\"x'\(hex(key))'\"" }

    private static func open(_ url: URL, key: Data?) throws -> OpaquePointer? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close_v2(handle)
            throw StoreError.sqlite("open \(url.path)")
        }
        // The key must be the first statement; reading the schema proves it.
        if let key, sqlite3_exec(handle, "PRAGMA key = \(keyLiteral(key));", nil, nil, nil) != SQLITE_OK {
            sqlite3_close_v2(handle)
            throw StoreError.sqlite("set key")
        }
        guard sqlite3_exec(handle, "SELECT count(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close_v2(handle)
            throw StoreError.cannotDecrypt
        }
        return handle
    }

    // MARK: Migrations

    /// Ordered, append-only. Never edit a shipped step; add a new one.
    private static let migrations: [String] = [
        """
        CREATE TABLE session_meta (
            key TEXT PRIMARY KEY,
            custom_name TEXT,
            pinned INTEGER NOT NULL DEFAULT 0,
            archived INTEGER NOT NULL DEFAULT 0,
            last_opened REAL,
            launch_options TEXT
        );
        CREATE TABLE gemini_roots (
            hash TEXT PRIMARY KEY,
            path TEXT NOT NULL
        );
        """,
        """
        CREATE TABLE launch_presets (
            folder TEXT NOT NULL,
            cli TEXT NOT NULL,
            options TEXT NOT NULL,
            PRIMARY KEY (folder, cli)
        );
        """,
        """
        CREATE TABLE sessions (
            key TEXT PRIMARY KEY,
            cli TEXT NOT NULL,
            cli_session_id TEXT NOT NULL,
            cwd TEXT,
            title TEXT NOT NULL,
            first_prompt TEXT,
            updated_at REAL NOT NULL,
            transcript_path TEXT NOT NULL,
            project_hash TEXT,
            origin TEXT,
            available INTEGER NOT NULL DEFAULT 1,
            first_seen REAL NOT NULL,
            last_synced REAL NOT NULL
        );
        CREATE INDEX sessions_updated ON sessions (updated_at DESC);
        """,
        """
        CREATE TABLE flag_catalogs (
            cli TEXT PRIMARY KEY,
            version TEXT NOT NULL,
            help TEXT NOT NULL,
            fetched_at REAL NOT NULL
        );
        DELETE FROM launch_presets;
        """,
        // Favorites replace session pins: pinned sessions carry over, oldest
        // opened first, and the pin flag is cleared.
        """
        CREATE TABLE favorites (
            kind TEXT NOT NULL,
            cli TEXT NOT NULL,
            key TEXT NOT NULL,
            created_at REAL NOT NULL,
            PRIMARY KEY (kind, cli, key)
        );
        INSERT OR IGNORE INTO favorites (kind, cli, key, created_at)
            SELECT 'session', substr(key, 1, instr(key, ':') - 1), substr(key, instr(key, ':') + 1), COALESCE(last_opened, 0)
            FROM session_meta WHERE pinned = 1 AND instr(key, ':') > 1;
        UPDATE session_meta SET pinned = 0;
        DELETE FROM session_meta
            WHERE custom_name IS NULL AND archived = 0 AND last_opened IS NULL AND launch_options IS NULL;
        """,
        // 6: renamed or moved folders (old path -> new path); see FolderMoves.
        """
        CREATE TABLE folder_moves (
            old TEXT PRIMARY KEY,
            new TEXT NOT NULL,
            moved_at REAL NOT NULL
        );
        """,
        // 7: chats started from Proxica that have no transcript yet.
        """
        CREATE TABLE drafts (
            key TEXT PRIMARY KEY,
            cli TEXT NOT NULL,
            session_id TEXT,
            draft_id TEXT NOT NULL,
            folder TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        """,
    ]

    private func migrate() throws {
        try queue.sync {
            try exec("PRAGMA journal_mode=WAL;")
            var version: Int32 = 0
            try query("PRAGMA user_version;") { stmt in version = sqlite3_column_int(stmt, 0) }
            for (i, sql) in Self.migrations.enumerated() where Int32(i) >= version {
                try exec("BEGIN;")
                do {
                    try exec(sql)
                    try exec("PRAGMA user_version = \(i + 1);")
                    try exec("COMMIT;")
                } catch {
                    try? exec("ROLLBACK;")
                    throw error
                }
            }
        }
    }

    // MARK: Session metadata

    func allMeta() -> [String: SessionMeta] {
        queue.sync {
            var result: [String: SessionMeta] = [:]
            try? query("SELECT key, custom_name, pinned, archived, last_opened, launch_options FROM session_meta;") { stmt in
                let key = String(cString: sqlite3_column_text(stmt, 0))
                result[key] = SessionMeta(
                    customName: text(stmt, 1),
                    pinned: sqlite3_column_int(stmt, 2) != 0,
                    archived: sqlite3_column_int(stmt, 3) != 0,
                    lastOpened: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    launchOptions: text(stmt, 5)
                )
            }
            return result
        }
    }

    func setMeta(_ meta: SessionMeta, for key: String) throws {
        try queue.sync {
            // A row that holds nothing is deleted, keeping the table small.
            if meta == SessionMeta() {
                try run("DELETE FROM session_meta WHERE key = ?;", [key])
                return
            }
            try run(
                """
                INSERT INTO session_meta (key, custom_name, pinned, archived, last_opened, launch_options)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET
                    custom_name = excluded.custom_name,
                    pinned = excluded.pinned,
                    archived = excluded.archived,
                    last_opened = excluded.last_opened,
                    launch_options = excluded.launch_options;
                """,
                [key, meta.customName, meta.pinned ? 1 : 0, meta.archived ? 1 : 0, meta.lastOpened?.timeIntervalSince1970, meta.launchOptions]
            )
        }
    }

    // MARK: Favorites

    /// A starred folder (per CLI, like folder options) or session.
    struct Favorite: Equatable, Hashable {
        enum Kind: String { case folder, session }
        var kind: Kind
        var cli: CLIKind
        /// Absolute folder path, or the CLI's own session id.
        var key: String
    }

    /// Every favorite, in the order it was starred.
    func allFavorites() -> [Favorite] {
        queue.sync {
            var result: [Favorite] = []
            try? query("SELECT kind, cli, key FROM favorites ORDER BY created_at, rowid;") { stmt in
                guard let kind = text(stmt, 0).flatMap(Favorite.Kind.init(rawValue:)),
                      let cli = text(stmt, 1).flatMap(CLIKind.init(rawValue:)),
                      let key = text(stmt, 2)
                else { return }
                result.append(Favorite(kind: kind, cli: cli, key: key))
            }
            return result
        }
    }

    func setFavorite(_ f: Favorite, on: Bool) {
        queue.sync {
            if on {
                try? run("INSERT OR IGNORE INTO favorites (kind, cli, key, created_at) VALUES (?, ?, ?, ?);",
                         [f.kind.rawValue, f.cli.rawValue, f.key, Date().timeIntervalSince1970])
            } else {
                try? run("DELETE FROM favorites WHERE kind = ? AND cli = ? AND key = ?;",
                         [f.kind.rawValue, f.cli.rawValue, f.key])
            }
        }
    }

    // MARK: Gemini roots

    func geminiRoots() -> [String: String] {
        queue.sync {
            var result: [String: String] = [:]
            try? query("SELECT hash, path FROM gemini_roots;") { stmt in
                result[String(cString: sqlite3_column_text(stmt, 0))] = String(cString: sqlite3_column_text(stmt, 1))
            }
            return result
        }
    }

    func addGeminiRoots(_ roots: [String: String]) {
        queue.sync {
            for (hash, path) in roots {
                try? run("INSERT OR REPLACE INTO gemini_roots (hash, path) VALUES (?, ?);", [hash, path])
            }
        }
    }

    // MARK: Drafts

    func allDrafts() -> [SessionDraft] {
        queue.sync {
            var result: [SessionDraft] = []
            try? query("SELECT cli, session_id, draft_id, folder, created_at FROM drafts;") { stmt in
                guard let cliRaw = text(stmt, 0), let cli = CLIKind(rawValue: cliRaw),
                      let draftId = text(stmt, 2), let folder = text(stmt, 3) else { return }
                result.append(SessionDraft(cli: cli, sessionId: text(stmt, 1), folder: folder,
                                           createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                                           draftId: draftId))
            }
            return result
        }
    }

    func saveDraft(_ d: SessionDraft) {
        queue.sync {
            try? run("INSERT OR REPLACE INTO drafts (key, cli, session_id, draft_id, folder, created_at) VALUES (?, ?, ?, ?, ?, ?);",
                     [d.key, d.cli.rawValue, d.sessionId, d.draftId, d.folder, d.createdAt.timeIntervalSince1970])
        }
    }

    func deleteDrafts(keys: [String]) {
        queue.sync {
            for key in keys { try? run("DELETE FROM drafts WHERE key = ?;", [key]) }
        }
    }

    // MARK: Folder moves

    func folderMoves() -> [String: String] {
        queue.sync {
            var result: [String: String] = [:]
            try? query("SELECT old, new FROM folder_moves;") { stmt in
                result[String(cString: sqlite3_column_text(stmt, 0))] = String(cString: sqlite3_column_text(stmt, 1))
            }
            return result
        }
    }

    /// Records that `old` is now `new`, and carries folder options and
    /// folder favorites of `old` and its subfolders over to the new path,
    /// unless the new path already has its own.
    func saveFolderMove(old: String, new: String) {
        queue.sync {
            try? run("INSERT OR REPLACE INTO folder_moves (old, new, moved_at) VALUES (?, ?, ?);",
                     [old, new, Date().timeIntervalSince1970])
            // Exact prefix match: LIKE would treat "_" in paths as a wildcard.
            let n = old.count
            try? run("""
                UPDATE OR IGNORE launch_presets SET folder = ? || substr(folder, \(n + 1))
                WHERE folder = ? OR substr(folder, 1, \(n + 1)) = ?;
                """, [new, old, old + "/"])
            try? run("""
                UPDATE drafts SET folder = ? || substr(folder, \(n + 1))
                WHERE folder = ? OR substr(folder, 1, \(n + 1)) = ?;
                """, [new, old, old + "/"])
            try? run("""
                UPDATE OR IGNORE favorites SET key = ? || substr(key, \(n + 1))
                WHERE kind = 'folder' AND (key = ? OR substr(key, 1, \(n + 1)) = ?);
                """, [new, old, old + "/"])
        }
    }

    // MARK: Session index

    /// Every session Proxica has seen, including ones whose transcript the
    /// CLI has since deleted (`isAvailable == false`).
    func allSessions() -> [DiscoveredSession] {
        queue.sync {
            var result: [DiscoveredSession] = []
            try? query("""
                SELECT cli, cli_session_id, cwd, title, first_prompt, updated_at, transcript_path,
                       project_hash, origin, available
                FROM sessions;
                """) { stmt in
                guard let cli = text(stmt, 0).flatMap(CLIKind.init(rawValue:)),
                      let id = text(stmt, 1),
                      let title = text(stmt, 3),
                      let path = text(stmt, 6)
                else { return }
                var row = DiscoveredSession(
                    cli: cli,
                    cliSessionId: id,
                    cwd: text(stmt, 2),
                    title: title,
                    firstPrompt: text(stmt, 4),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    transcriptURL: URL(fileURLWithPath: path),
                    projectHash: text(stmt, 7),
                    origin: text(stmt, 8),
                    process: nil
                )
                row.isAvailable = sqlite3_column_int(stmt, 9) != 0
                result.append(row)
            }
            return result
        }
    }

    /// Inserts or updates rows in one transaction.
    func upsertSessions(_ rows: [DiscoveredSession]) {
        guard !rows.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        queue.sync {
            do {
                try exec("BEGIN;")
                for r in rows {
                    try run("""
                        INSERT INTO sessions (key, cli, cli_session_id, cwd, title, first_prompt, updated_at,
                                              transcript_path, project_hash, origin, available, first_seen, last_synced)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(key) DO UPDATE SET
                            cwd = excluded.cwd, title = excluded.title, first_prompt = excluded.first_prompt,
                            updated_at = excluded.updated_at, transcript_path = excluded.transcript_path,
                            project_hash = excluded.project_hash, origin = excluded.origin,
                            available = excluded.available, last_synced = excluded.last_synced;
                        """,
                        [r.id, r.cli.rawValue, r.cliSessionId, r.cwd, r.title, r.firstPrompt,
                         r.updatedAt.timeIntervalSince1970, r.transcriptURL.path, r.projectHash, r.origin,
                         r.isAvailable ? 1 : 0, now, now])
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
            }
        }
    }

    /// Removes a row entirely (the user deleted the session in Proxica).
    func deleteSession(key: String) {
        queue.sync { try? run("DELETE FROM sessions WHERE key = ?;", [key]) }
    }

    // MARK: Folder profiles

    /// Saved options for a CLI in a folder. The folder "" is the CLI's
    /// "All folders" default profile.
    func profile(cli: CLIKind, folder: String) -> CLIProfile? {
        queue.sync {
            var json: String?
            try? query("SELECT options FROM launch_presets WHERE folder = ? AND cli = ?;", [folder, cli.rawValue]) { stmt in
                json = text(stmt, 0)
            }
            return json.flatMap { try? JSONDecoder().decode(CLIProfile.self, from: Data($0.utf8)) }
        }
    }

    /// Every saved profile, keyed by "<cli>|<folder>".
    func allProfiles() -> [String: CLIProfile] {
        queue.sync {
            var result: [String: CLIProfile] = [:]
            try? query("SELECT folder, cli, options FROM launch_presets;") { stmt in
                guard let folder = text(stmt, 0), let cli = text(stmt, 1), let json = text(stmt, 2),
                      let profile = try? JSONDecoder().decode(CLIProfile.self, from: Data(json.utf8))
                else { return }
                result[cli + "|" + folder] = profile
            }
            return result
        }
    }

    func saveProfile(_ profile: CLIProfile, folder: String) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        queue.sync {
            try? run("INSERT OR REPLACE INTO launch_presets (folder, cli, options) VALUES (?, ?, ?);",
                     [folder, profile.cli.rawValue, String(decoding: data, as: UTF8.self)])
        }
    }

    func deleteProfile(cli: CLIKind, folder: String) {
        queue.sync {
            try? run("DELETE FROM launch_presets WHERE folder = ? AND cli = ?;", [folder, cli.rawValue])
        }
    }

    // MARK: Flag catalogs

    /// Cached `--help` output per CLI and version.
    func cachedHelp(cli: CLIKind) -> (version: String, help: String)? {
        queue.sync {
            var row: (String, String)?
            try? query("SELECT version, help FROM flag_catalogs WHERE cli = ?;", [cli.rawValue]) { stmt in
                if let v = text(stmt, 0), let h = text(stmt, 1) { row = (v, h) }
            }
            return row.map { (version: $0.0, help: $0.1) }
        }
    }

    func saveHelp(cli: CLIKind, version: String, help: String) {
        queue.sync {
            try? run("INSERT OR REPLACE INTO flag_catalogs (cli, version, help, fetched_at) VALUES (?, ?, ?, ?);",
                     [cli.rawValue, version, help, Date().timeIntervalSince1970])
        }
    }

    // MARK: SQLite plumbing (call on `queue`)

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let message = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw StoreError.sqlite(message)
        }
    }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, transient)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ params: [Any?]) throws {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func query(_ sql: String, _ params: [Any?] = [], row: (OpaquePointer?) -> Void) throws {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { row(stmt); continue }
            if rc == SQLITE_DONE { return }
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func text(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL, let c = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: c)
    }
}
