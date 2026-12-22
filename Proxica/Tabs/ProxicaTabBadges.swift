import AppKit
import Combine
import SwiftUI

/// When the sidebar is hidden, a session with an option to save shows a
/// badge in its macOS tab instead of on its sidebar row. Clicking it opens
/// the same save prompt; it opens once by itself when the change appears.
///
/// Sits in the tab accessory stack (ProxicaTabAccessory) beside the tab
/// color dot; waits while the start-up spinner (ProxicaTabTitles) shows.
@MainActor
final class ProxicaTabBadges {
    static let shared = ProxicaTabBadges()

    private final class Badge: NSButton {
        var prompt: OptionPrompt?
        var popover: NSPopover?
    }

    private var cancellables: Set<AnyCancellable> = []
    private var timer: Timer?
    private var autoShown: Set<String> = []

    func start() {
        guard timer == nil else { return }
        let services = ProxicaServices.shared
        services.optionSync.$pending
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)
        services.sidebar.$isVisible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)
        // Tabs open and close, and the spinner comes and goes.
        let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { Self.shared.sync() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func sync() {
        let services = ProxicaServices.shared
        let hidden = !services.sidebar.isVisible
        var wanted: [ObjectIdentifier: (NSWindow, OptionPrompt)] = [:]
        if hidden {
            for (key, prompt) in services.optionSync.pending {
                for window in services.coordinator.windows(showing: key) {
                    wanted[ObjectIdentifier(window)] = (window, prompt)
                }
            }
        }
        for controller in TerminalController.all {
            guard let window = controller.window else { continue }
            let current = ProxicaTabAccessory.find(Badge.self, in: window)
            if let (_, prompt) = wanted[ObjectIdentifier(window)] {
                if let current {
                    current.prompt = prompt
                } else if !ProxicaTabTitles.isLoading(window) {
                    let badge = makeBadge(prompt)
                    ProxicaTabAccessory.add(badge, size: NSSize(width: 18, height: 18), to: window)
                    if !autoShown.contains(prompt.id), window.isKeyWindow {
                        autoShown.insert(prompt.id)
                        DispatchQueue.main.async { [weak badge] in badge.map { self.show($0) } }
                    }
                }
            } else if let current {
                current.popover?.close()
                ProxicaTabAccessory.remove(current)
            }
        }
    }

    private func makeBadge(_ prompt: OptionPrompt) -> Badge {
        let badge = Badge(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        badge.prompt = prompt
        badge.isBordered = false
        badge.bezelStyle = .smallSquare
        badge.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Option changed in this session")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        badge.contentTintColor = .white
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badge.layer?.cornerRadius = 5
        badge.toolTip = "An option changed in this session"
        badge.target = self
        badge.action = #selector(badgeClicked(_:))
        return badge
    }

    @objc private func badgeClicked(_ sender: Badge) {
        if let popover = sender.popover, popover.isShown {
            popover.close()
        } else {
            show(sender)
        }
    }

    private func show(_ badge: Badge) {
        guard let prompt = badge.prompt, badge.window != nil else { return }
        let optionSync = ProxicaServices.shared.optionSync
        let popover = NSPopover()
        popover.behavior = .transient
        let view = OptionPromptView(
            prompt: prompt,
            onSave: { [weak popover] always in popover?.close(); optionSync.save(prompt, always: always) },
            onNotNow: { [weak popover] in popover?.close(); optionSync.dismiss(prompt) }
        )
        popover.contentViewController = NSHostingController(rootView: view)
        badge.popover = popover
        popover.show(relativeTo: badge.bounds, of: badge, preferredEdge: .maxY)
    }
}
