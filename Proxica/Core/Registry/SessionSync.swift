import Foundation

/// Merges a fresh scan of the CLI folders into the cached index.
///
/// Pure logic, so it can be tested without a database: the registry keeps
/// the previous index in memory, calls `merge`, writes `changed` to SQLite,
/// and publishes `merged`.
enum SessionSync {
    struct Outcome {
        /// Index after this scan, without live process state.
        var index: [String: DiscoveredSession]
        /// Rows to write: new, updated, or newly unavailable.
        var changed: [DiscoveredSession]
        /// What the sidebar shows: scanned sessions (with processes), new
        /// chats without a transcript yet, and unavailable history rows.
        var merged: [DiscoveredSession]
    }

    static func merge(index previous: [String: DiscoveredSession], scanned: [DiscoveredSession]) -> Outcome {
        var index = previous
        var changed: [DiscoveredSession] = []
        var seen = Set<String>()

        for s in scanned where !s.isPending {
            var row = s
            row.process = nil
            row.isAvailable = true
            seen.insert(row.id)
            if index[row.id] != row {
                index[row.id] = row
                changed.append(row)
            }
        }

        // Rows whose transcript disappeared become history.
        for (key, row) in index where row.isAvailable && !seen.contains(key) {
            var gone = row
            gone.isAvailable = false
            index[key] = gone
            changed.append(gone)
        }

        let history = index.values.filter { !$0.isAvailable }
        let merged = (scanned + history).sorted { $0.updatedAt > $1.updatedAt }
        return Outcome(index: index, changed: changed, merged: merged)
    }
}
