import AppKit
import Combine

/// Owns every long-lived Proxica object. Created once by ProxicaBootstrap.
@MainActor
final class ProxicaServices {
    static let shared = ProxicaServices()

    let registry: SessionRegistry
    let store: MetadataStore?
    let library: SessionLibrary
    let coordinator: SessionCoordinator
    let optionSync: OptionSync
    let sidebar: SidebarState
    let catalog: CatalogService
    private(set) var menus: ProxicaMenus?

    private init() {
        do {
            store = try Self.openStore()
        } catch {
            ProxicaBootstrap.logger.error("metadata store unavailable: \(String(describing: error), privacy: .public)")
            store = nil
        }
        registry = SessionRegistry(store: store)
        library = SessionLibrary(registry: registry, store: store)
        coordinator = SessionCoordinator(registry: registry, library: library)
        optionSync = OptionSync(registry: registry, library: library)
        sidebar = SidebarState()
        // A newly starred folder shows collapsed in Favorites; its sessions
        // are one click away and don't push the rest of the list down.
        library.onFolderStarred = { [sidebar] cli, folder in
            sidebar.collapsed.insert("fav|" + cli.rawValue + "|" + folder)
        }
        catalog = CatalogService(store: store)
    }

    /// Release builds keep the store encrypted with a key from the Keychain.
    /// Debug builds use their own plain file: an ad-hoc signed build changes
    /// signature every build, so the Keychain would prompt on each one.
    private static func openStore() throws -> MetadataStore {
        let url = MetadataStore.defaultURL
        #if DEBUG
        let debugURL = url.deletingLastPathComponent().appendingPathComponent("proxica-debug.sqlite")
        return try MetadataStore(url: debugURL)
        #else
        let key = try StoreKey.loadOrCreate()
        do {
            return try MetadataStore(url: url, key: key)
        } catch MetadataStore.StoreError.cannotDecrypt {
            // A plain file from before encryption, or one encrypted with a
            // key the Keychain no longer has (reset, restore onto another
            // Mac). Keep the file, start a new store: sessions come back from
            // the CLIs' own files.
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let aside = url.path + ".undecryptable-" + stamp
            try? FileManager.default.moveItem(atPath: url.path, toPath: aside)
            for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            ProxicaBootstrap.logger.error("metadata store can't be decrypted; moved to \(aside, privacy: .public)")
            return try MetadataStore(url: url, key: key)
        }
        #endif
    }

    func start() {
        if let store {
            registry.remember(folderHashes: store.geminiRoots())
            registry.onNewFolderHashes = { [weak store] roots in store?.addGeminiRoots(roots) }
            registry.remember(folderMoves: store.folderMoves())
            registry.onNewFolderMoves = { [weak library] moves in library?.recordFolderMoves(moves) }
        }
        registry.start()
        coordinator.start()
        optionSync.start()
        ProxicaTabBadges.shared.start()
        menus = ProxicaMenus(services: self)
        menus?.install()
    }
}

/// Sidebar visibility and layout, shared by every window and persisted.
final class SidebarState: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var isVisible: Bool { didSet { defaults.set(isVisible, forKey: Keys.visible) } }
    @Published var width: CGFloat { didSet { defaults.set(Double(width), forKey: Keys.width) } }
    @Published var showAutomated: Bool { didSet { defaults.set(showAutomated, forKey: Keys.automated) } }
    @Published var showArchived: Bool { didSet { defaults.set(showArchived, forKey: Keys.archived) } }
    /// Show sessions whose transcript the CLI has deleted.
    @Published var showRemoved: Bool { didSet { defaults.set(showRemoved, forKey: Keys.removed) } }
    /// Section keys the user collapsed: "cli:<cli>" or "<cli>|<folder>".
    @Published var collapsed: Set<String> { didSet { defaults.set(Array(collapsed), forKey: Keys.collapsed) } }
    /// Set by Session › Find Session…: the sidebar of that window focuses
    /// its search field.
    @Published var searchRequest: SearchRequest?

    struct SearchRequest: Equatable {
        /// The window whose sidebar should take focus; nil for any.
        var window: ObjectIdentifier?
        var id = UUID()
    }

    static let minWidth: CGFloat = 200
    static let maxWidth: CGFloat = 440

    private enum Keys {
        static let visible = "proxica.sidebar.visible"
        static let width = "proxica.sidebar.width"
        static let automated = "proxica.sidebar.showAutomated"
        static let archived = "proxica.sidebar.showArchived"
        static let removed = "proxica.sidebar.showRemoved"
        static let collapsed = "proxica.sidebar.collapsed"
    }

    init() {
        isVisible = defaults.object(forKey: Keys.visible) as? Bool ?? true
        width = CGFloat(defaults.object(forKey: Keys.width) as? Double ?? 270)
        showAutomated = defaults.bool(forKey: Keys.automated)
        showArchived = defaults.bool(forKey: Keys.archived)
        showRemoved = defaults.bool(forKey: Keys.removed)
        collapsed = Set(defaults.stringArray(forKey: Keys.collapsed) ?? [])
    }

    func toggleCollapsed(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
    }
}
