import AppKit

/// Shows a spinner in the macOS tab while a new tab starts, and the folder
/// name if the shell never sets a title. Patch 0007 makes upstream start
/// windows with `placeholder` instead of its "👻 Ghostty" / "👻" titles, so
/// no ghost ever reaches the tab bar.
@MainActor
final class ProxicaTabTitles {
    static let shared = ProxicaTabTitles()

    /// The title upstream shows until the shell sets one (patch 0007).
    nonisolated static let placeholder = ""

    /// How long a new tab may show the spinner before falling back.
    private static let loadingLimit: TimeInterval = 3

    private final class Tracked {
        weak var window: NSWindow?
        var observation: NSKeyValueObservation?
        var loadingSince: Date?
        /// Past its start: a placeholder now gets the fallback at once.
        var settled = false
        /// Set while Proxica itself writes the title, to ignore that change.
        var writing = false
    }

    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var cancellables: [NSObjectProtocol] = []
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            cancellables.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scan() }
            })
        }
        // Tabs opened in the background never become key; pick them up too,
        // and end spinners that ran out of time.
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        scan()
    }

    private func scan() {
        var alive = Set<ObjectIdentifier>()
        for controller in TerminalController.all {
            guard let window = controller.window else { continue }
            let id = ObjectIdentifier(window)
            alive.insert(id)
            let entry = tracked[id] ?? track(window, id: id)
            update(entry)
        }
        tracked = tracked.filter { alive.contains($0.key) }
    }

    private func track(_ window: NSWindow, id: ObjectIdentifier) -> Tracked {
        let entry = Tracked()
        entry.window = window
        entry.observation = window.observe(\.title, options: [.new]) { [weak self, weak entry] _, _ in
            DispatchQueue.main.async {
                guard let self, let entry, !entry.writing else { return }
                self.update(entry)
            }
        }
        tracked[id] = entry
        return entry
    }

    private func update(_ entry: Tracked) {
        guard let window = entry.window else { return }
        guard Self.isPlaceholder(window.title) else {
            // A real title arrived.
            if entry.loadingSince != nil { stopSpinner(window) }
            entry.loadingSince = nil
            entry.settled = true
            return
        }

        if !entry.settled {
            let since = entry.loadingSince ?? Date()
            if entry.loadingSince == nil {
                entry.loadingSince = since
                showSpinner(window)
                write("", to: window, entry: entry)
            }
            guard Date().timeIntervalSince(since) >= Self.loadingLimit else { return }
            entry.settled = true
        }
        // The shell never set a title: name the tab after its folder.
        stopSpinner(window)
        entry.loadingSince = nil
        write(Self.fallbackTitle(window), to: window, entry: entry)
    }

    /// The blank placeholder, plus upstream's ghosts in case one slips past
    /// patch 0007 (for example a titlebar style's own label).
    private static func isPlaceholder(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t == "👻" || t == "👻 Ghostty"
    }

    private static func fallbackTitle(_ window: NSWindow) -> String {
        if let url = window.representedURL {
            let name = FolderName.short(url.path)
            if !name.isEmpty { return name }
        }
        return "Terminal"
    }

    private func write(_ title: String, to window: NSWindow, entry: Tracked) {
        guard window.title != title else { return }
        entry.writing = true
        window.title = title
        entry.writing = false
    }

    private func showSpinner(_ window: NSWindow) {
        guard ProxicaTabAccessory.find(NSProgressIndicator.self, in: window) == nil else { return }
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        spinner.setAccessibilityLabel("Starting")
        ProxicaTabAccessory.add(spinner, size: NSSize(width: 14, height: 14), to: window)
    }

    private func stopSpinner(_ window: NSWindow) {
        guard let spinner = ProxicaTabAccessory.find(NSProgressIndicator.self, in: window) else { return }
        spinner.stopAnimation(nil)
        ProxicaTabAccessory.remove(spinner)
    }

    /// True while the start-up spinner shows in this window's tab.
    static func isLoading(_ window: NSWindow) -> Bool {
        ProxicaTabAccessory.find(NSProgressIndicator.self, in: window) != nil
    }
}
