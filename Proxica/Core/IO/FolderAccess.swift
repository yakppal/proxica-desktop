import Foundation

/// Keeps Proxica from touching folders that macOS guards with privacy
/// prompts (Desktop, Documents, Downloads, iCloud Drive, cloud storage
/// providers, media libraries). Background code must never read them; only
/// a direct user action, like opening a session there, may.
enum FolderAccess {
    private static let protectedHomeChildren: Set<String> = [
        "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Public",
    ]

    /// Whether reading `path` can raise a macOS privacy prompt.
    static func isProtected(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let p = (path as NSString).standardizingPath
        guard p.hasPrefix(home + "/") else {
            return p.hasPrefix("/Volumes/")
        }
        let rest = p.dropFirst(home.count + 1)
        let first = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        if protectedHomeChildren.contains(first) { return true }
        if first == "Library" {
            // iCloud Drive, File Provider clouds (Dropbox, Google Drive, ...),
            // and other apps' containers.
            return rest.hasPrefix("Library/Mobile Documents")
                || rest.hasPrefix("Library/CloudStorage")
                || rest.hasPrefix("Library/Containers")
                || rest.hasPrefix("Library/Group Containers")
        }
        return false
    }

    /// Whether `path` is an existing folder, without prompting: protected
    /// locations are assumed to exist until the user opens them.
    static func folderExists(_ path: String) -> Bool {
        if isProtected(path) { return true }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
