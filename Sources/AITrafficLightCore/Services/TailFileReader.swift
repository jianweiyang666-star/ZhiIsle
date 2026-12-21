import Foundation

public final class TailFileReader: @unchecked Sendable {
    private struct CacheKey: Hashable {
        let path: String
        let mtime: TimeInterval
        let size: UInt64
        let maxBytes: UInt64
        let isHead: Bool
    }

    private struct CacheEntry {
        let lines: [String]
        let estimatedBytes: Int
        var lastAccessTick: UInt64
    }

    private let lock = NSLock()
    private var cache: [CacheKey: CacheEntry] = [:]
    private var totalCachedBytes: Int = 0
    private var accessCounter: UInt64 = 0
    private let maxCachedFiles: Int
    private let maxCachedBytes: Int

    public init(maxCachedFiles: Int = 128, maxCachedBytes: Int = 24 * 1024 * 1024) {
        self.maxCachedFiles = max(1, maxCachedFiles)
        self.maxCachedBytes = max(1024, maxCachedBytes)
    }

    public var currentCachedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCachedBytes
    }

    public func readTailLines(atPath path: String, maxBytes: UInt64 = 65_536) -> (lines: [String], mtime: TimeInterval?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return ([], nil)
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        return readTailLines(atPath: path, mtime: mtime, size: size, maxBytes: maxBytes)
    }

    /// Expands backward (`initialBytes` -> 4x -> ... -> `maxBytes`) only when none of `matchAnyOf`
    /// markers appear in the current chunk, ensuring lifecycle markers in multi-MB rollouts are found.
    public func readTailLinesUntilMatch(
        atPath path: String,
        initialBytes: UInt64 = 65_536,
        maxBytes: UInt64 = 16_777_216,
        matchAnyOf markers: [String]
    ) -> (lines: [String], mtime: TimeInterval?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return ([], nil)
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0

        var window = initialBytes
        while true {
            let cappedWindow = min(window, maxBytes)
            let result = readTailLines(atPath: path, mtime: mtime, size: size, maxBytes: cappedWindow)
            if size <= cappedWindow || cappedWindow >= maxBytes || markers.isEmpty {
                return result
            }
            let matched = result.lines.reversed().contains { line in
                markers.contains { marker in line.contains(marker) }
            }
            if matched {
                return result
            }
            window = cappedWindow * 4
        }
    }

    private func readTailLines(atPath path: String, mtime: TimeInterval, size: UInt64, maxBytes: UInt64) -> (lines: [String], mtime: TimeInterval?) {
        let effectiveMaxBytes = min(maxBytes, max(size, 1))
        let key = CacheKey(path: path, mtime: mtime, size: size, maxBytes: effectiveMaxBytes, isHead: false)

        lock.lock()
        if var cached = cache[key] {
            accessCounter &+= 1
            cached.lastAccessTick = accessCounter
            cache[key] = cached
            lock.unlock()
            return (cached.lines, mtime)
        }
        lock.unlock()

        guard let handle = FileHandle(forReadingAtPath: path) else {
            return ([], mtime)
        }
        defer { try? handle.close() }

        let offset: UInt64 = size > maxBytes ? (size - maxBytes) : 0
        if offset > 0 {
            do {
                try handle.seek(toOffset: offset)
            } catch {
                return ([], mtime)
            }
        }

        let data: Data
        do {
            data = try handle.readToEnd() ?? Data()
        } catch {
            return ([], mtime)
        }

        // Slice past the first newline at byte level BEFORE UTF-8 decoding so seeking into
        // the middle of a multi-byte UTF-8 sequence does not corrupt the remaining lines.
        var slice = data
        var droppedPartialFirstLine = false
        if offset > 0 {
            if let firstNL = data.firstIndex(of: 0x0A) {
                slice = data[data.index(after: firstNL)...]
                droppedPartialFirstLine = true
            }
        }

        let rawText = String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
        var lines = rawText.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if offset > 0, !droppedPartialFirstLine, !lines.isEmpty {
            lines.removeFirst()
        }

        let entryBytes = slice.count
        if entryBytes <= maxCachedBytes / 2 {
            lock.lock()
            accessCounter &+= 1
            if let existing = cache[key] {
                totalCachedBytes = max(0, totalCachedBytes - existing.estimatedBytes)
            }
            while (totalCachedBytes + entryBytes > maxCachedBytes || cache.count >= maxCachedFiles),
                  let victim = cache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick }) {
                totalCachedBytes = max(0, totalCachedBytes - victim.value.estimatedBytes)
                cache.removeValue(forKey: victim.key)
            }
            cache[key] = CacheEntry(lines: lines, estimatedBytes: entryBytes, lastAccessTick: accessCounter)
            totalCachedBytes += entryBytes
            lock.unlock()
        }

        return (lines, mtime)
    }

    /// Reads the first few KB of a file for title/metadata fallback if needed (cached by path/mtime/size).
    public func readHeadLines(atPath path: String, maxBytes: Int = 16_384) -> [String] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return []
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let cap = UInt64(max(1, maxBytes))
        let key = CacheKey(path: path, mtime: mtime, size: size, maxBytes: min(cap, max(size, 1)), isHead: true)

        lock.lock()
        if var cached = cache[key] {
            accessCounter &+= 1
            cached.lastAccessTick = accessCounter
            cache[key] = cached
            lock.unlock()
            return cached.lines
        }
        lock.unlock()

        guard let handle = FileHandle(forReadingAtPath: path) else {
            return []
        }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()

        // Trim incomplete trailing line at byte level BEFORE UTF-8 decoding.
        var slice = data
        var trimmedPartialLast = false
        if data.count == maxBytes, let lastNL = data.lastIndex(of: 0x0A) {
            slice = data[..<lastNL]
            trimmedPartialLast = true
        }

        let rawText = String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
        var lines = rawText.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if data.count == maxBytes, !trimmedPartialLast, !lines.isEmpty {
            lines.removeLast()
        }

        let entryBytes = slice.count
        if entryBytes <= maxCachedBytes / 2 {
            lock.lock()
            accessCounter &+= 1
            if let existing = cache[key] {
                totalCachedBytes = max(0, totalCachedBytes - existing.estimatedBytes)
            }
            while (totalCachedBytes + entryBytes > maxCachedBytes || cache.count >= maxCachedFiles),
                  let victim = cache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick }) {
                totalCachedBytes = max(0, totalCachedBytes - victim.value.estimatedBytes)
                cache.removeValue(forKey: victim.key)
            }
            cache[key] = CacheEntry(lines: lines, estimatedBytes: entryBytes, lastAccessTick: accessCounter)
            totalCachedBytes += entryBytes
            lock.unlock()
        }

        return lines
    }
}
