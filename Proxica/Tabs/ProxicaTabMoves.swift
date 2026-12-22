import AppKit

/// Moves whole tabs: into another terminal's split, back into a tab group,
/// or out to a window of their own. Used by ProxicaTabDragWatcher to apply
/// Proxica's rules on top of the macOS tab bar's own drag.
@MainActor
enum ProxicaTabMoves {
    /// Moves every pane of `source` next to `destination`, keeping their
    /// layout, and closes the emptied tab. The terminals keep running.
    static func split(_ source: TerminalController, into destination: Ghostty.SurfaceView, zone: TerminalSplitDropZone) {
        ProxicaAnalytics.shared.feature("tab_split")
        guard let target = TerminalController.all.first(where: { c in c.surfaceTree.contains { $0 === destination } }),
              target !== source,
              let moving = source.surfaceTree.root,
              let destinationNode = target.surfaceTree.root?.node(view: destination)
        else { return }

        let direction: SplitTree<Ghostty.SurfaceView>.Direction
        let movingFirst: Bool
        switch zone {
        case .left: (direction, movingFirst) = (.horizontal, true)
        case .right: (direction, movingFirst) = (.horizontal, false)
        case .top: (direction, movingFirst) = (.vertical, true)
        case .bottom: (direction, movingFirst) = (.vertical, false)
        }
        let split: SplitTree<Ghostty.SurfaceView>.Node = .split(.init(
            direction: direction,
            ratio: 0.5,
            left: movingFirst ? moving : destinationNode,
            right: movingFirst ? destinationNode : moving
        ))
        guard let newTree = try? target.surfaceTree.replacing(node: destinationNode, with: split) else { return }

        let focus = source.focusedSurface ?? moving.leftmostLeaf()
        let previousFocus = target.focusedSurface
        // Emptying the tree closes the source tab without undo state, so
        // Undo can't pull the moved terminals back into a closed tab.
        source.surfaceTree = .init()
        target.surfaceTree = newTree
        target.window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { Ghostty.moveFocus(to: focus, from: previousFocus) }
    }

    /// Puts `source` at `index` among the tabs of `targetWindow`'s group,
    /// counted without `source`.
    static func place(_ source: TerminalController, in targetWindow: NSWindow, at index: Int) {
        ProxicaAnalytics.shared.feature("tab_move")
        guard let sourceWindow = source.window else { return }
        let others = (targetWindow.tabGroup?.windows ?? [targetWindow]).filter { $0 !== sourceWindow }
        guard !others.isEmpty else { return }
        let i = min(max(index, 0), others.count)

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        if let group = sourceWindow.tabGroup, group.windows.count > 1 {
            group.removeWindow(sourceWindow)
        }
        if i < others.count {
            others[i].addTabbedWindowSafely(sourceWindow, ordered: .below)
        } else {
            others[others.count - 1].addTabbedWindowSafely(sourceWindow, ordered: .above)
        }
        sourceWindow.makeKeyAndOrderFront(nil)
        NSAnimationContext.endGrouping()
    }
}
