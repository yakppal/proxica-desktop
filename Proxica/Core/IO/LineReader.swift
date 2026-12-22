import Foundation

/// Reads lines from the start or the end of large files without loading
/// them whole. Claude transcripts reach tens of megabytes, and the sidebar
/// only needs a few records near either end.
enum LineReader {
    /// Calls `body` for each complete line from the start of the file until
    /// `body` returns false or `maxBytes` have been read.
    static func forEachHeadLine(
        of url: URL,
        maxBytes: Int = 1 << 20,
        chunkSize: Int = 256 * 1024,
        _ body: (Data) -> Bool
    ) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }

        // Bytes carried over from the previous chunk (a line cut in half).
        var carry = Data()
        var consumed = 0
        while consumed < maxBytes {
            let want = min(chunkSize, maxBytes - consumed)
            guard let chunk = try? handle.read(upToCount: want), !chunk.isEmpty else {
                if !carry.isEmpty { _ = body(carry) }
                return
            }
            consumed += chunk.count

            var stop = false
            var tailStart = 0
            chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                let count = raw.count
                var lineStart = 0
                while lineStart < count {
                    guard let hit = memchr(base + lineStart, 0x0A, count - lineStart) else { break }
                    let nl = base.distance(to: UnsafeRawPointer(hit))
                    var line: Data
                    if carry.isEmpty {
                        line = Data(bytes: base + lineStart, count: nl - lineStart)
                    } else {
                        line = carry
                        line.append(base.advanced(by: lineStart).assumingMemoryBound(to: UInt8.self), count: nl - lineStart)
                        carry = Data()
                    }
                    lineStart = nl + 1
                    if !line.isEmpty, !body(line) { stop = true; return }
                }
                tailStart = lineStart
            }
            if stop { return }
            if tailStart < chunk.count {
                carry.append(chunk[chunk.startIndex + tailStart ..< chunk.endIndex])
            }
        }
    }

    /// Returns the complete lines within the last `maxBytes` of the file,
    /// newest last. A partial first line is dropped.
    static func tailLines(of url: URL, maxBytes: Int = 256 * 1024) -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        guard let size = try? handle.seekToEnd() else { return [] }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.readToEnd(), !data.isEmpty
        else { return [] }

        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
        if start > 0, !lines.isEmpty {
            // The first line was cut by the seek unless the byte before
            // `start` happened to be a newline; dropping it is always safe.
            lines.removeFirst()
        }
        return lines
    }

    /// Lines within the last `maxBytes` of the file that contain any of the
    /// needles, oldest first. Finds needle hits with memmem and expands
    /// each hit to its line, so unrelated lines are never split or copied.
    static func tailLines(of url: URL, maxBytes: Int = 256 * 1024, containingAny needles: [Data]) -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.readToEnd(), !data.isEmpty
        else { return [] }

        var ranges: [Range<Int>] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let count = raw.count
            for needle in needles {
                needle.withUnsafeBytes { (n: UnsafeRawBufferPointer) in
                    guard let nb = n.baseAddress else { return }
                    var offset = 0
                    while offset < count,
                          let hit = memmem(base + offset, count - offset, nb, n.count) {
                        let pos = base.distance(to: UnsafeRawPointer(hit))
                        var lineStart = pos
                        while lineStart > 0, bytes[lineStart - 1] != 0x0A { lineStart -= 1 }
                        let rest = count - pos
                        let nl = memchr(base + pos, 0x0A, rest)
                        let lineEnd = nl.map { base.distance(to: UnsafeRawPointer($0)) } ?? count
                        // A line cut by the seek is incomplete; skip it.
                        if !(lineStart == 0 && start > 0) {
                            ranges.append(lineStart..<lineEnd)
                        }
                        offset = lineEnd + 1
                    }
                }
            }
        }
        let unique = Set(ranges).sorted { $0.lowerBound < $1.lowerBound }
        return unique.map { data.subdata(in: $0) }
    }

    /// Whether a raw line contains any of the needles. Used to skip JSON
    /// parsing of the vast majority of transcript lines.
    static func contains(_ line: Data, anyOf needles: [Data]) -> Bool {
        needles.contains { line.range(of: $0) != nil }
    }

    /// Parses one JSON object line. Returns nil for anything else.
    static func json(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }
}
