import Combine
import Foundation

/// Every option each CLI supports, read from its own `--help`.
///
/// The parsed help is cached in SQLite per CLI version: the cached copy is
/// shown at once, and a background `--version` check refreshes it only when
/// the CLI was updated.
@MainActor
final class CatalogService: ObservableObject {
    enum State {
        case loading
        case ready(version: String, flags: [FlagSpec])
        case failed(String)
    }

    @Published private(set) var states: [CLIKind: State] = [:]

    private let store: MetadataStore?
    private let queue = DispatchQueue(label: "com.yakppal.proxica.catalog", qos: .userInitiated)
    private var inFlight = Set<CLIKind>()

    init(store: MetadataStore?) {
        self.store = store
    }

    func state(_ cli: CLIKind) -> State { states[cli] ?? .loading }

    /// Loads the cached catalog, then checks the installed version.
    func ensure(_ cli: CLIKind, force: Bool = false) {
        if !force, case .ready = states[cli] { return }
        guard inFlight.insert(cli).inserted else { return }

        let cached = store?.cachedHelp(cli: cli)
        if let cached {
            states[cli] = .ready(version: cached.version, flags: FlagCatalog.parse(cached.help))
        } else {
            states[cli] = .loading
        }

        let store = self.store
        queue.async { [weak self] in
            var result: State
            if let cached, !force, case .success(let version) = HelpLoader.version(of: cli), version == cached.version {
                result = .ready(version: cached.version, flags: FlagCatalog.parse(cached.help))
            } else {
                switch HelpLoader.load(cli) {
                case .success(let out):
                    store?.saveHelp(cli: cli, version: out.version, help: out.help)
                    result = .ready(version: out.version, flags: FlagCatalog.parse(out.help))
                case .failure(let error):
                    // Keep showing a cached catalog when the refresh fails.
                    if let cached {
                        result = .ready(version: cached.version, flags: FlagCatalog.parse(cached.help))
                    } else {
                        result = .failed(error.description)
                    }
                }
            }
            DispatchQueue.main.async {
                self?.states[cli] = result
                self?.inFlight.remove(cli)
            }
        }
    }
}
