import Foundation

public final class CursorMonitor: @unchecked Sendable {
    public let stateDatabaseURL: URL
    private let sqliteReader: SQLiteReader
    private let cacheLock = NSLock()
    private var lastSuccessfulResults: [ObservedConversation] = []
    private var lastSuccessfulAt: Date?
    private let cacheTTL: TimeInterval = 30.0
    private static let maxRunningAge: TimeInterval = 15 * 60

    public init(
        stateDatabaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb", isDirectory: false),
        sqliteReader: SQLiteReader = SQLiteReader()
    ) {
        self.stateDatabaseURL = stateDatabaseURL
        self.sqliteReader = sqliteReader
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        guard FileManager.default.fileExists(atPath: stateDatabaseURL.path) else {
            return []
        }

        let headerSQL = """
        SELECT composerId, workspaceId, createdAt, lastUpdatedAt, isArchived, isSubagent, value
        FROM composerHeaders
        WHERE COALESCE(isArchived, 0) = 0
          AND COALESCE(isSubagent, 0) = 0
          AND COALESCE(lastUpdatedAt, createdAt) IS NOT NULL
        ORDER BY COALESCE(lastUpdatedAt, createdAt) DESC
        LIMIT 35
        """
        let cutoff = now.timeIntervalSince1970 - 48 * 3600
        var parsedHeaders: [(id: String, baseTs: TimeInterval, headerDict: [String: Any])] = []
        var diskDataById: [String: [String: Any]] = [:]

        if let rows = sqliteReader.queryOptional(databasePath: stateDatabaseURL.path, sql: headerSQL) {
            var candidateIds: [String] = []
            for row in rows {
                guard let cid = row["composerId"]?.stringValue, !cid.isEmpty,
                      cid != "empty-state-draft" else {
                    continue
                }
                let headerDict = Self.parseJSONObject(row["value"]?.stringValue)
                if (headerDict["isDraft"] as? Bool) == true
                    || (headerDict["isArchived"] as? Bool) == true
                    || (headerDict["isSubagent"] as? Bool) == true
                    || (headerDict["isBestOfNSubcomposer"] as? Bool) == true {
                    continue
                }

                let rawCandidates: [Double?] = [
                    row["lastUpdatedAt"]?.doubleValue,
                    (headerDict["lastUpdatedAt"] as? Double) ?? (headerDict["lastUpdatedAt"] as? Int).map(Double.init),
                    row["createdAt"]?.doubleValue,
                    (headerDict["createdAt"] as? Double) ?? (headerDict["createdAt"] as? Int).map(Double.init)
                ]
                let validTs = rawCandidates.compactMap { v -> TimeInterval? in
                    guard let v, v.isFinite, v > 0 else { return nil }
                    return v > 1e12 ? (v / 1_000.0) : v
                }
                guard let baseTs = validTs.max(), baseTs >= cutoff else { continue }

                parsedHeaders.append((cid, baseTs, headerDict))
                if Self.isSafeKeyToken(cid) {
                    candidateIds.append(cid)
                }
            }

            if !candidateIds.isEmpty {
                let quotedKeys = candidateIds.prefix(35).map { "'composerData:\($0)'" }.joined(separator: ",")
                let kvSQL = "SELECT key, value FROM cursorDiskKV WHERE key IN (\(quotedKeys))"
                if let kvRows = sqliteReader.queryOptional(databasePath: stateDatabaseURL.path, sql: kvSQL) {
                    for kv in kvRows {
                        guard let key = kv["key"]?.stringValue, key.hasPrefix("composerData:") else { continue }
                        let cid = String(key.dropFirst("composerData:".count))
                        let rawStr = kv["value"]?.stringValue
                            ?? kv["value"]?.dataValue.flatMap { String(data: $0, encoding: .utf8) }
                        diskDataById[cid] = Self.parseJSONObject(rawStr)
                    }
                }
            }
        } else if let legacyKVRows = sqliteReader.queryOptional(
            databasePath: stateDatabaseURL.path,
            sql: "SELECT key, value FROM cursorDiskKV WHERE key LIKE 'composerData:%' LIMIT 120"
        ) {
            // Fallback for older Cursor versions where `composerHeaders` table does not exist yet
            var legacyEntries: [(id: String, baseTs: TimeInterval, disk: [String: Any])] = []
            for kv in legacyKVRows {
                guard let key = kv["key"]?.stringValue, key.hasPrefix("composerData:") else { continue }
                let cid = String(key.dropFirst("composerData:".count))
                guard !cid.isEmpty, cid != "empty-state-draft" else { continue }
                let rawStr = kv["value"]?.stringValue
                    ?? kv["value"]?.dataValue.flatMap { String(data: $0, encoding: .utf8) }
                let disk = Self.parseJSONObject(rawStr)
                if (disk["isDraft"] as? Bool) == true
                    || (disk["isArchived"] as? Bool) == true
                    || (disk["isSubagent"] as? Bool) == true
                    || (disk["isBestOfNSubcomposer"] as? Bool) == true {
                    continue
                }
                let rawCandidates: [Double?] = [
                    (disk["lastUpdatedAt"] as? Double) ?? (disk["lastUpdatedAt"] as? Int).map(Double.init),
                    (disk["createdAt"] as? Double) ?? (disk["createdAt"] as? Int).map(Double.init)
                ]
                let validTs = rawCandidates.compactMap { v -> TimeInterval? in
                    guard let v, v.isFinite, v > 0 else { return nil }
                    return v > 1e12 ? (v / 1_000.0) : v
                }
                guard let baseTs = validTs.max(), baseTs >= cutoff else { continue }
                legacyEntries.append((cid, baseTs, disk))
            }
            legacyEntries.sort { $0.baseTs > $1.baseTs }
            for entry in legacyEntries.prefix(35) {
                parsedHeaders.append((entry.id, entry.baseTs, [:]))
                diskDataById[entry.id] = entry.disk
            }
        } else {
            cacheLock.lock()
            let isFresh = lastSuccessfulAt.map { now.timeIntervalSince($0) <= cacheTTL } ?? false
            let cached = isFresh ? lastSuccessfulResults : []
            cacheLock.unlock()
            return cached
        }

        var results: [ObservedConversation] = []
        results.reserveCapacity(parsedHeaders.count)

        for entry in parsedHeaders {
            let disk = diskDataById[entry.id] ?? [:]
            let diskUpdRaw = (disk["lastUpdatedAt"] as? Double) ?? (disk["lastUpdatedAt"] as? Int).map(Double.init)
            let diskTs = diskUpdRaw.flatMap { ($0.isFinite && $0 > 0) ? ($0 > 1e12 ? $0 / 1_000.0 : $0) : nil } ?? 0
            let effectiveUpdatedAt = Date(timeIntervalSince1970: max(entry.baseTs, diskTs))
            guard let resolved = Self.classifyComposer(
                header: entry.headerDict,
                diskData: disk,
                updatedAt: effectiveUpdatedAt,
                now: now
            ) else {
                continue
            }

            let rawTitle = Self.nonEmptyString(entry.headerDict["name"] as? String)
                ?? Self.nonEmptyString(disk["name"] as? String)
                ?? Self.nonEmptyString(entry.headerDict["subtitle"] as? String)
                ?? Self.nonEmptyString(disk["subtitle"] as? String)
            let title = DateParsing.cleanTitle(rawTitle, fallback: "Cursor Agent 对话")
            let projectName = Self.extractProjectName(header: entry.headerDict, diskData: disk)

            results.append(ObservedConversation(
                app: .cursor,
                conversationId: entry.id,
                title: title,
                subtitle: resolved.subtitle,
                rawStatus: resolved.status,
                updatedAt: effectiveUpdatedAt,
                projectName: projectName
            ))
        }

        cacheLock.lock()
        lastSuccessfulResults = results
        lastSuccessfulAt = now
        cacheLock.unlock()
        return results
    }

    public static func classifyComposer(
        header: [String: Any],
        diskData: [String: Any],
        updatedAt: Date,
        now: Date = Date()
    ) -> (status: RawConversationStatus, subtitle: String)? {
        let stamp = updatedAt.timeIntervalSince1970
        let age = now.timeIntervalSince(updatedAt)

        let hasBlocking = (header["hasBlockingPendingActions"] as? Bool) == true
            || (diskData["hasBlockingPendingActions"] as? Bool) == true
        let hasPendingPlan = (header["hasPendingPlan"] as? Bool) == true
            || (diskData["hasPendingPlan"] as? Bool) == true
        let hasUnread = (header["hasUnreadMessages"] as? Bool) == true
            || (diskData["hasUnreadMessages"] as? Bool) == true

        let statusStr = (
            nonEmptyString(diskData["status"] as? String)
            ?? nonEmptyString(header["status"] as? String)
            ?? ""
        ).lowercased()

        let generatingIds = (diskData["generatingBubbleIds"] as? [Any]) ?? []

        // 1. Explicit approval / plan confirmation waiting -> RED
        if hasBlocking {
            return (.needsInput(reason: "等待你审批操作", stamp: stamp), "等待你审批操作")
        }
        if hasPendingPlan {
            return (.needsInput(reason: "等待你确认计划", stamp: stamp), "等待你确认计划")
        }
        if ["waiting", "waiting_for_approval", "needs_input", "paused_for_approval", "awaiting_approval"].contains(statusStr) {
            return (.needsInput(reason: "等待你确认操作", stamp: stamp), "等待你确认操作")
        }

        // 2. Active generation / running -> YELLOW
        let activeStatuses: Set<String> = ["running", "generating", "streaming", "in_progress", "pending"]
        if (!generatingIds.isEmpty || activeStatuses.contains(statusStr)), age <= maxRunningAge {
            return (.running, "正在执行任务")
        }

        // 3. Aborted / cancelled -> IDLE
        if ["aborted", "cancelled", "canceled"].contains(statusStr) {
            return (.idle(stamp: stamp), "")
        }

        // 4. Completed / unread -> GREEN (after brief 3s settle window)
        let hasRealActivity = hasUnread
            || ["completed", "done", "success"].contains(statusStr)
            || nonEmptyString(header["name"] as? String) != nil
            || nonEmptyString(diskData["name"] as? String) != nil
            || ((header["hasBeenInSidebar"] as? Bool) == true)
            || ((header["totalLinesAdded"] as? Int) ?? 0) > 0

        if hasRealActivity {
            if age < 3.0 {
                return (.running, "正在收尾")
            }
            return (.completed(stamp: stamp), "已完成，待查看")
        }

        return nil
    }

    private static func extractProjectName(header: [String: Any], diskData: [String: Any]) -> String? {
        if let repos = (header["trackedGitRepos"] as? [String]) ?? (diskData["trackedGitRepos"] as? [String]),
           let first = repos.first, !first.isEmpty {
            return URL(fileURLWithPath: first).lastPathComponent
        }
        if let ws = (header["workspaceIdentifier"] as? [String: Any]) ?? (diskData["workspaceIdentifier"] as? [String: Any]),
           let uri = ws["uri"] as? String, !uri.isEmpty {
            return URL(string: uri)?.lastPathComponent ?? URL(fileURLWithPath: uri).lastPathComponent
        }
        return nil
    }

    private static func parseJSONObject(_ raw: String?) -> [String: Any] {
        guard let raw, let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    private static func nonEmptyString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func isSafeKeyToken(_ token: String) -> Bool {
        token.range(of: #"^[A-Za-z0-9_.:-]+$"#, options: .regularExpression) != nil
    }
}
