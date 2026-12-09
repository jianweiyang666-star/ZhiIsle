import Foundation

/// Monitors Alibaba QwenWork (千问办公 / QwenWorkCN & QwenWork) desktop local SQLite (`data/agents.db`).
public final class QwenWorkMonitor: @unchecked Sendable {
    public let databaseURL: URL
    private let candidateDatabaseURLs: [URL]
    private let sqliteReader: SQLiteReader
    private let cacheLock = NSLock()
    private var lastSuccessfulResults: [ObservedConversation] = []
    private var lastSuccessfulAt: Date?
    private let cacheTTL: TimeInterval = 30.0
    private static let maxRunningAge: TimeInterval = 15 * 60

    public static func defaultCandidateDatabaseURLs(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        let appSupport = homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        return ["QwenWorkCN", "QwenWork"].map { dir in
            appSupport
                .appendingPathComponent(dir, isDirectory: true)
                .appendingPathComponent("data/agents.db", isDirectory: false)
        }
    }

    public init(
        databaseURL: URL? = nil,
        sqliteReader: SQLiteReader = SQLiteReader()
    ) {
        if let databaseURL {
            self.databaseURL = databaseURL
            self.candidateDatabaseURLs = [databaseURL]
        } else {
            let defaults = Self.defaultCandidateDatabaseURLs()
            self.databaseURL = defaults[0]
            self.candidateDatabaseURLs = defaults
        }
        self.sqliteReader = sqliteReader
    }

    private func resolveActiveDatabasePath() -> String? {
        let existing = candidateDatabaseURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard existing.count > 1 else {
            return existing.first?.path
        }
        return existing.max { lhs, rhs in
            let lDate = (try? FileManager.default.attributesOfItem(atPath: lhs.path)[.modificationDate] as? Date) ?? .distantPast
            let rDate = (try? FileManager.default.attributesOfItem(atPath: rhs.path)[.modificationDate] as? Date) ?? .distantPast
            return lDate < rDate
        }?.path
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        guard let activeDbPath = resolveActiveDatabasePath() else {
            return []
        }

        let sql = """
        SELECT
            sc.id AS sub_chat_id,
            sc.chat_id AS chat_id,
            sc.name AS sub_name,
            c.name AS chat_name,
            sc.stream_id AS stream_id,
            sc.messages AS inline_messages,
            COALESCE(sc.updated_at, c.updated_at, sc.created_at, c.created_at) AS updated_at,
            c.worktree_path AS worktree_path
        FROM sub_chats sc
        LEFT JOIN chats c ON sc.chat_id = c.id
        WHERE c.deleted_at IS NULL
          AND c.archived_at IS NULL
        ORDER BY updated_at DESC
        LIMIT 35
        """
        let fallbackSQL = """
        SELECT
            sc.id AS sub_chat_id,
            sc.chat_id AS chat_id,
            sc.name AS sub_name,
            c.name AS chat_name,
            COALESCE(sc.updated_at, c.updated_at, sc.created_at, c.created_at) AS updated_at
        FROM sub_chats sc
        LEFT JOIN chats c ON sc.chat_id = c.id
        WHERE c.deleted_at IS NULL
        ORDER BY updated_at DESC
        LIMIT 35
        """
        guard let rows = sqliteReader.queryOptional(databasePath: activeDbPath, sql: sql)
                ?? sqliteReader.queryOptional(databasePath: activeDbPath, sql: fallbackSQL) else {
            cacheLock.lock()
            let isFresh = lastSuccessfulAt.map { now.timeIntervalSince($0) <= cacheTTL } ?? false
            let cached = isFresh ? lastSuccessfulResults : []
            cacheLock.unlock()
            return cached
        }

        // Optional normalized messages table (latest message per sub_chat_id)
        var latestMsgBySubChat: [String: (role: String, parts: String?, metadata: String?, updatedAt: TimeInterval?)] = [:]
        let msgSQL = """
        SELECT m.sub_chat_id, m.role, m.parts, m.metadata, m.updated_at
        FROM messages m
        INNER JOIN (
            SELECT sub_chat_id, MAX(sequence) AS max_seq
            FROM messages
            GROUP BY sub_chat_id
        ) latest ON m.sub_chat_id = latest.sub_chat_id AND m.sequence = latest.max_seq
        LIMIT 80
        """
        if let msgRows = sqliteReader.queryOptional(databasePath: activeDbPath, sql: msgSQL) {
            for r in msgRows {
                guard let subId = r["sub_chat_id"]?.stringValue, !subId.isEmpty else { continue }
                latestMsgBySubChat[subId] = (
                    role: (r["role"]?.stringValue ?? "").lowercased(),
                    parts: r["parts"]?.stringValue,
                    metadata: r["metadata"]?.stringValue,
                    updatedAt: Self.normalizeTimestamp(r["updated_at"]?.doubleValue)
                )
            }
        }

        // Optional running scheduled/background tasks in task_run_logs
        var runningSubChatIds = Set<String>()
        var runningChatIds = Set<String>()
        let runSQL = """
        SELECT chat_id, sub_chat_id, run_at
        FROM task_run_logs
        WHERE lower(COALESCE(status, '')) IN ('running', 'in_progress', 'pending')
        ORDER BY run_at DESC
        LIMIT 30
        """
        if let runRows = sqliteReader.queryOptional(databasePath: activeDbPath, sql: runSQL) {
            for r in runRows {
                if let runTs = Self.normalizeTimestamp(r["run_at"]?.doubleValue),
                   now.timeIntervalSince1970 - runTs <= Self.maxRunningAge {
                    if let sid = r["sub_chat_id"]?.stringValue, !sid.isEmpty { runningSubChatIds.insert(sid) }
                    if let cid = r["chat_id"]?.stringValue, !cid.isEmpty { runningChatIds.insert(cid) }
                }
            }
        }

        let cutoff = now.timeIntervalSince1970 - 48 * 3600
        // Deduplicate multiple sub_chats belonging to the same chat_id by keeping only the most recently active sub_chat
        // so an older completed sub_chat (green, priority 1) can never override a newer running sub_chat (yellow, priority 2).
        var latestCandidateByChatId: [String: (row: [String: SQLiteValue], subId: String, effectiveTs: TimeInterval, msgEntry: (role: String, parts: String?, metadata: String?, updatedAt: TimeInterval?)?)] = [:]

        for row in rows {
            guard let subId = row["sub_chat_id"]?.stringValue, !subId.isEmpty else { continue }
            let chatId = row["chat_id"]?.stringValue ?? subId
            let baseTs = Self.normalizeTimestamp(row["updated_at"]?.doubleValue)
            let msgEntry = latestMsgBySubChat[subId]
            let effectiveTs = max(baseTs ?? 0, msgEntry?.updatedAt ?? 0)
            guard effectiveTs > 0, effectiveTs >= cutoff else { continue }

            if let existing = latestCandidateByChatId[chatId], existing.effectiveTs >= effectiveTs {
                continue
            }
            latestCandidateByChatId[chatId] = (row, subId, effectiveTs, msgEntry)
        }

        let deduped = latestCandidateByChatId.values.sorted { $0.effectiveTs > $1.effectiveTs }
        var results: [ObservedConversation] = []
        results.reserveCapacity(deduped.count)

        for item in deduped {
            let row = item.row
            let subId = item.subId
            let chatId = row["chat_id"]?.stringValue ?? subId
            let updatedAt = Date(timeIntervalSince1970: item.effectiveTs)
            let streamId = row["stream_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isRunLogActive = runningSubChatIds.contains(subId) || runningChatIds.contains(chatId)

            let resolved = Self.classifySession(
                streamId: streamId,
                isRunLogActive: isRunLogActive,
                inlineMessagesJSON: row["inline_messages"]?.stringValue,
                latestNormalizedMessage: item.msgEntry.map { ($0.role, $0.parts, $0.metadata) },
                updatedAt: updatedAt,
                now: now
            )
            guard let resolved else { continue }

            let rawTitle = Self.nonEmptyString(row["chat_name"]?.stringValue)
                ?? Self.nonEmptyString(row["sub_name"]?.stringValue)
            let title = DateParsing.cleanTitle(rawTitle, fallback: "千问办公对话")
            let projectName = Self.nonEmptyString(row["worktree_path"]?.stringValue).map {
                URL(fileURLWithPath: $0).lastPathComponent
            }

            results.append(ObservedConversation(
                app: .qwenWork,
                conversationId: chatId,
                title: title,
                subtitle: resolved.subtitle,
                rawStatus: resolved.status,
                updatedAt: updatedAt,
                projectName: projectName
            ))
        }

        cacheLock.lock()
        lastSuccessfulResults = results
        lastSuccessfulAt = now
        cacheLock.unlock()
        return results
    }

    public static func classifySession(
        streamId: String,
        isRunLogActive: Bool,
        inlineMessagesJSON: String?,
        latestNormalizedMessage: (role: String, partsJSON: String?, metadataJSON: String?)?,
        updatedAt: Date,
        now: Date = Date()
    ) -> (status: RawConversationStatus, subtitle: String)? {
        let stamp = updatedAt.timeIntervalSince1970
        let age = now.timeIntervalSince(updatedAt)

        // Extract last message role, parts array, and metadata from normalized table OR inline JSON array
        var lastRole = ""
        var lastParts: [[String: Any]] = []
        var lastMetadata: [String: Any] = [:]

        if let norm = latestNormalizedMessage, !norm.role.isEmpty {
            lastRole = norm.role.lowercased()
            lastParts = parseJSONArray(norm.partsJSON)
            lastMetadata = parseJSONObject(norm.metadataJSON)
        } else if let inlineArr = parseJSONArray(inlineMessagesJSON).last {
            lastRole = ((inlineArr["role"] as? String) ?? "").lowercased()
            lastParts = (inlineArr["parts"] as? [[String: Any]]) ?? []
            lastMetadata = (inlineArr["metadata"] as? [String: Any]) ?? [:]
        }

        // Inspect tool parts in the last assistant message for waiting approval/question or in-progress execution
        var hasWaitingApproval: String? = nil
        var hasPendingTool = false
        let finishedPartStates: Set<String> = ["result", "output-available", "completed", "done", "error", "output-error", "cancelled"]
        let waitingPartStates: Set<String> = ["approval-requested", "waiting_approval", "pending_approval", "needs_input", "waiting"]

        for part in lastParts {
            let pType = ((part["type"] as? String) ?? "").lowercased()
            let toolName = ((part["toolName"] as? String) ?? "").lowercased()
            let state = ((part["state"] as? String) ?? "").lowercased()

            let isToolPart = pType.hasPrefix("tool-") || pType == "tool-invocation" || !toolName.isEmpty
            guard isToolPart else { continue }

            let isUnfinished = !state.isEmpty && !finishedPartStates.contains(state)
            let isQuestionOrApprovalTool = toolName.contains("askuserquestion")
                || toolName.contains("ask_question")
                || toolName.contains("exitplanmode")
                || toolName.contains("approval")
                || toolName.contains("permission")
                || pType.contains("askuserquestion")
                || pType.contains("exitplanmode")

            if waitingPartStates.contains(state) || (isUnfinished && isQuestionOrApprovalTool) {
                hasWaitingApproval = toolName.contains("plan") ? "等待你确认计划" : "等待你审批/回答"
                break
            }
            if isUnfinished {
                hasPendingTool = true
            }
        }

        // 1. Explicit approval / question waiting -> RED
        if let reason = hasWaitingApproval {
            return (.needsInput(reason: reason, stamp: stamp), reason)
        }

        // 2. Active stream / running log / pending tool / recent user prompt -> YELLOW
        if (!streamId.isEmpty || isRunLogActive || hasPendingTool || lastRole == "user"), age <= maxRunningAge {
            return (.running, "正在执行任务")
        }

        // 3. Assistant finished -> GREEN (after 3s settle window)
        if lastRole == "assistant" {
            let resultSubtype = ((lastMetadata["resultSubtype"] as? String) ?? "").lowercased()
            if resultSubtype.contains("abort") || resultSubtype.contains("cancel") {
                return (.idle(stamp: stamp), "")
            }
            if age < 3.0 {
                return (.running, "正在收尾")
            }
            return (.completed(stamp: stamp), "已完成，待查看")
        }

        return nil
    }

    private static func normalizeTimestamp(_ raw: Double?) -> TimeInterval? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        return raw > 1e12 ? (raw / 1_000.0) : raw
    }

    private static func parseJSONArray(_ raw: String?) -> [[String: Any]] {
        guard let raw, let data = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return arr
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
}
