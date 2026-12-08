import Foundation

public final class AntigravityMonitor: @unchecked Sendable {
    public let baseDirectory: URL
    private let sqliteReader: SQLiteReader
    private let tailReader: TailFileReader
    private let cacheLock = NSLock()
    private var lastSuccessfulResults: [ObservedConversation] = []
    private var lastSuccessfulAt: Date?
    private var lastSubagentWaitingByRoot: [String: (reason: String, stamp: TimeInterval)] = [:]
    private var lastSubagentQueryAt: Date?
    private let cacheTTL: TimeInterval = 30.0

    public init(
        baseDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity", isDirectory: true),
        sqliteReader: SQLiteReader = SQLiteReader(),
        tailReader: TailFileReader = TailFileReader()
    ) {
        self.baseDirectory = baseDirectory
        self.sqliteReader = sqliteReader
        self.tailReader = tailReader
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        let dbPath = baseDirectory.appendingPathComponent("conversation_summaries.db").path
        // Filter out both invoke_subagent children (parent_conversation_id / nesting_depth > 0)
        // AND run_workflow worker subagents (which leave parent_conversation_id empty & nesting_depth = 0,
        // but carry a non-empty agent_name such as "self", "browser", "image-generator").
        let sql = """
        SELECT conversation_id, title, preview, status, not_fully_idle, killed,
               last_modified_time, last_user_input_time, parent_conversation_id, step_count,
               raw_summary
        FROM conversation_summaries
        WHERE killed = 0
          AND (parent_conversation_id IS NULL OR parent_conversation_id = '')
          AND (agent_name IS NULL OR agent_name = '')
          AND (nesting_depth IS NULL OR nesting_depth = 0)
        ORDER BY CASE
                   WHEN status IN ('CASCADE_RUN_STATUS_RUNNING', 'CASCADE_RUN_STATUS_BUSY') OR not_fully_idle != 0 THEN 0
                   ELSE 1
                 END,
                 last_modified_time DESC
        LIMIT 40
        """
        let fallbackSQLWithAgentFilter = """
        SELECT conversation_id, title, preview, status, not_fully_idle, killed,
               last_modified_time, last_user_input_time, parent_conversation_id, step_count
        FROM conversation_summaries
        WHERE killed = 0
          AND (parent_conversation_id IS NULL OR parent_conversation_id = '')
          AND (agent_name IS NULL OR agent_name = '')
          AND (nesting_depth IS NULL OR nesting_depth = 0)
        ORDER BY CASE
                   WHEN status IN ('CASCADE_RUN_STATUS_RUNNING', 'CASCADE_RUN_STATUS_BUSY') OR not_fully_idle != 0 THEN 0
                   ELSE 1
                 END,
                 last_modified_time DESC
        LIMIT 40
        """
        let fallbackSQLWithRawSummary = """
        SELECT conversation_id, title, preview, status, not_fully_idle, killed,
               last_modified_time, last_user_input_time, parent_conversation_id, step_count,
               raw_summary
        FROM conversation_summaries
        WHERE killed = 0 AND (parent_conversation_id IS NULL OR parent_conversation_id = '')
        ORDER BY CASE
                   WHEN status IN ('CASCADE_RUN_STATUS_RUNNING', 'CASCADE_RUN_STATUS_BUSY') OR not_fully_idle != 0 THEN 0
                   ELSE 1
                 END,
                 last_modified_time DESC
        LIMIT 40
        """
        let minimalFallbackSQL = """
        SELECT conversation_id, title, preview, status, not_fully_idle, killed,
               last_modified_time, last_user_input_time, parent_conversation_id, step_count
        FROM conversation_summaries
        WHERE killed = 0 AND (parent_conversation_id IS NULL OR parent_conversation_id = '')
        ORDER BY last_modified_time DESC
        LIMIT 40
        """
        guard let rows = sqliteReader.queryOptional(databasePath: dbPath, sql: sql)
                ?? sqliteReader.queryOptional(databasePath: dbPath, sql: fallbackSQLWithAgentFilter)
                ?? sqliteReader.queryOptional(databasePath: dbPath, sql: fallbackSQLWithRawSummary)
                ?? sqliteReader.queryOptional(databasePath: dbPath, sql: minimalFallbackSQL) else {
            cacheLock.lock()
            let isFresh = lastSuccessfulAt.map { now.timeIntervalSince($0) <= cacheTTL } ?? false
            let cached = isFresh ? lastSuccessfulResults : []
            cacheLock.unlock()
            return cached
        }

        let subagentSQL = """
        SELECT conversation_id, parent_conversation_id, last_modified_time, raw_summary
        FROM conversation_summaries
        WHERE killed = 0
          AND parent_conversation_id IS NOT NULL
          AND parent_conversation_id != ''
          AND (status IN ('CASCADE_RUN_STATUS_RUNNING', 'CASCADE_RUN_STATUS_BUSY') OR not_fully_idle != 0)
        ORDER BY last_modified_time DESC
        LIMIT 50
        """
        var subagentWaitingByRoot: [String: (reason: String, stamp: TimeInterval)] = [:]
        if let subagentRows = sqliteReader.queryOptional(databasePath: dbPath, sql: subagentSQL) {
            var parentByChild: [String: String] = [:]
            parentByChild.reserveCapacity(subagentRows.count)
            for subRow in subagentRows {
                if let childId = subRow["conversation_id"]?.stringValue, !childId.isEmpty,
                   let parentId = subRow["parent_conversation_id"]?.stringValue, !parentId.isEmpty {
                    parentByChild[childId] = parentId
                }
            }

            for subRow in subagentRows {
                guard let parentId = subRow["parent_conversation_id"]?.stringValue, !parentId.isEmpty,
                      let reason = Self.waitingReasonFromRawSummary(subRow["raw_summary"]?.dataValue) else {
                    continue
                }
                var rootId = parentId
                for _ in 0..<8 {
                    if let nextParent = parentByChild[rootId], !nextParent.isEmpty, nextParent != rootId {
                        rootId = nextParent
                    } else {
                        break
                    }
                }
                let subStamp = (DateParsing.parse(subRow["last_modified_time"]?.stringValue) ?? now).timeIntervalSince1970
                if let existing = subagentWaitingByRoot[rootId] {
                    if subStamp > existing.stamp {
                        subagentWaitingByRoot[rootId] = (reason, subStamp)
                    }
                } else {
                    subagentWaitingByRoot[rootId] = (reason, subStamp)
                }
            }
            cacheLock.lock()
            lastSubagentWaitingByRoot = subagentWaitingByRoot
            lastSubagentQueryAt = now
            cacheLock.unlock()
        } else {
            cacheLock.lock()
            let isSubFresh = lastSubagentQueryAt.map { now.timeIntervalSince($0) <= cacheTTL } ?? false
            if isSubFresh {
                subagentWaitingByRoot = lastSubagentWaitingByRoot
            }
            cacheLock.unlock()
        }

        var results: [ObservedConversation] = []
        results.reserveCapacity(rows.count)

        for row in rows {
            guard let conversationId = row["conversation_id"]?.stringValue, !conversationId.isEmpty else {
                continue
            }
            let rawTitle = row["title"]?.stringValue
            let rawPreview = row["preview"]?.stringValue
            let title = DateParsing.cleanTitle(
                (rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? rawTitle : rawPreview,
                fallback: "Antigravity 对话"
            )
            let dbStatus = row["status"]?.stringValue ?? ""
            let notFullyIdle = (row["not_fully_idle"]?.int64Value ?? 0) != 0
            let modifiedDate = DateParsing.parse(row["last_modified_time"]?.stringValue) ?? now
            let age = now.timeIntervalSince(modifiedDate)

            let isActiveInDB = (dbStatus == "CASCADE_RUN_STATUS_RUNNING" || dbStatus == "CASCADE_RUN_STATUS_BUSY" || notFullyIdle)
            var resolvedStatus: RawConversationStatus
            var subtitle: String

            if let directWaitingReason = Self.waitingReasonFromRawSummary(row["raw_summary"]?.dataValue) {
                resolvedStatus = .needsInput(reason: directWaitingReason, stamp: modifiedDate.timeIntervalSince1970)
                subtitle = directWaitingReason
            } else if let subWaiting = subagentWaitingByRoot[conversationId] {
                resolvedStatus = .needsInput(
                    reason: subWaiting.reason,
                    stamp: max(modifiedDate.timeIntervalSince1970, subWaiting.stamp)
                )
                subtitle = subWaiting.reason
            } else if isActiveInDB || age <= 1800 {
                let transcriptPath = baseDirectory
                    .appendingPathComponent("brain", isDirectory: true)
                    .appendingPathComponent(conversationId, isDirectory: true)
                    .appendingPathComponent(".system_generated/logs/transcript.jsonl")
                    .path
                let (lines, fileMtime) = tailReader.readTailLines(atPath: transcriptPath)
                // When SQLite already explicitly reports IDLE, allow only a brief 20s grace window for DB-sync lag
                // so manually cancelled/aborted runs don't stay stuck yellow for 30 minutes.
                let runningWindow: TimeInterval = isActiveInDB ? 1800 : 20
                let transcriptState = Self.detectActiveOrWaitingInTranscript(
                    lines: lines,
                    fileMtime: fileMtime,
                    now: now,
                    maxRunningAge: runningWindow
                )

                switch transcriptState {
                case .needsInput(let reason):
                    let stamp = max(modifiedDate.timeIntervalSince1970, fileMtime ?? 0)
                    resolvedStatus = .needsInput(reason: reason, stamp: stamp)
                    subtitle = reason
                case .running:
                    resolvedStatus = .running
                    subtitle = "正在思考与执行"
                case .none:
                    if isActiveInDB {
                        resolvedStatus = .running
                        subtitle = "正在思考与执行"
                    } else if age < 3.0 {
                        resolvedStatus = .running
                        subtitle = "正在收尾"
                    } else {
                        resolvedStatus = .completed(stamp: modifiedDate.timeIntervalSince1970)
                        subtitle = "已完成，待查看"
                    }
                }
            } else if dbStatus == "CASCADE_RUN_STATUS_IDLE" {
                resolvedStatus = .completed(stamp: modifiedDate.timeIntervalSince1970)
                subtitle = "已完成，待查看"
            } else {
                resolvedStatus = .idle(stamp: modifiedDate.timeIntervalSince1970)
                subtitle = ""
            }

            results.append(ObservedConversation(
                app: .antigravity,
                conversationId: conversationId,
                title: title,
                subtitle: subtitle,
                rawStatus: resolvedStatus,
                updatedAt: modifiedDate
            ))
        }

        cacheLock.lock()
        lastSuccessfulResults = results
        lastSuccessfulAt = now
        cacheLock.unlock()
        return results
    }

    public enum TranscriptState: Equatable {
        case needsInput(reason: String)
        case running
        case none
    }

    public static func detectWaitingInTranscript(lines: [String]) -> String? {
        if case .needsInput(let reason) = detectActiveOrWaitingInTranscript(lines: lines, fileMtime: nil, now: Date()) {
            return reason
        }
        return nil
    }

    public static func detectActiveOrWaitingInTranscript(
        lines: [String],
        fileMtime: TimeInterval? = nil,
        now: Date = Date(),
        maxRunningAge: TimeInterval = 1800
    ) -> TranscriptState {
        guard !lines.isEmpty else { return .none }
        var parsedEntries: [[String: Any]] = []
        parsedEntries.reserveCapacity(min(lines.count, 12))

        for line in lines.suffix(12) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            parsedEntries.append(obj)
        }
        guard let last = parsedEntries.last else { return .none }

        let lastStatus = ((last["status"] as? String) ?? "").uppercased()
        if lastStatus.contains("WAITING") || lastStatus.contains("APPROVAL") {
            return .needsInput(reason: "等待你审批确认")
        }

        let lastType = (last["type"] as? String) ?? ""
        if lastType == "PLANNER_RESPONSE", let toolCalls = last["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
            for call in toolCalls {
                let name = (call["name"] as? String) ?? ""
                if name == "ask_question" {
                    return .needsInput(reason: "等待你选择/回答")
                }
                if Self.toolCallRequestsUserFeedback(call) {
                    return .needsInput(reason: "等待你确认计划")
                }
            }
            // Pending non-question tool calls mean the turn is still executing
            let freshFile = fileMtime.map { now.timeIntervalSince1970 - $0 <= maxRunningAge } ?? true
            if freshFile {
                return .running
            }
        }

        // If the last step is a tool-output GENERIC step right after a PLANNER_RESPONSE
        // that requested plan/user feedback (RequestFeedback/BlockedOnUser) with no USER_INPUT after it
        if lastType == "GENERIC", parsedEntries.count >= 2 {
            let prev = parsedEntries[parsedEntries.count - 2]
            if (prev["type"] as? String) == "PLANNER_RESPONSE",
               let toolCalls = prev["tool_calls"] as? [[String: Any]] {
                for call in toolCalls where Self.toolCallRequestsUserFeedback(call) {
                    return .needsInput(reason: "等待你确认计划")
                }
            }
        }

        if lastStatus == "RUNNING" {
            let freshFile = fileMtime.map { now.timeIntervalSince1970 - $0 <= maxRunningAge } ?? true
            if freshFile {
                return .running
            }
        }

        return .none
    }

    private static func toolCallRequestsUserFeedback(_ call: [String: Any]) -> Bool {
        let name = (call["name"] as? String) ?? ""
        guard ["write_file", "edit_file", "notify_user"].contains(name) else {
            return false
        }
        if let args = extractToolArgs(call) {
            if let req = args["RequestFeedback"] as? Bool, req { return true }
            if let blocked = args["BlockedOnUser"] as? Bool, blocked { return true }
            if let meta = args["ArtifactMetadata"] as? [String: Any],
               let req = meta["RequestFeedback"] as? Bool, req {
                return true
            }
        }
        return false
    }

    private static func extractToolArgs(_ call: [String: Any]) -> [String: Any]? {
        for key in ["arguments", "input", "args"] {
            if let dict = call[key] as? [String: Any] {
                return dict
            }
            if let str = call[key] as? String,
               let data = str.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return dict
            }
        }
        return nil
    }

    /// Extracts raw payloads for `CascadeTrajectorySummary.waiting_steps` (protobuf field 8, wire type 2).
    public static func extractWaitingStepPayloads(from rawSummary: Data) -> [Data] {
        var payloads: [Data] = []
        var offset = 0
        let count = rawSummary.count

        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while offset < count {
                let byte = rawSummary[offset]
                offset += 1
                if shift >= 64 { return nil }
                value |= UInt64(byte & 0x7F) << shift
                if (byte & 0x80) == 0 {
                    return value
                }
                shift += 7
            }
            return nil
        }

        while offset < count {
            guard let tag = readVarint() else { break }
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x07)
            guard fieldNumber > 0 else { break }

            switch wireType {
            case 0: // Varint
                guard readVarint() != nil else { return payloads }
            case 1: // 64-bit
                guard offset + 8 <= count else { return payloads }
                offset += 8
            case 2: // Length-delimited
                guard let lenU64 = readVarint(),
                      lenU64 <= UInt64(count - offset) else {
                    return payloads
                }
                let length = Int(lenU64)
                let slice = rawSummary.subdata(in: offset..<(offset + length))
                offset += length
                if fieldNumber == 8 && !slice.isEmpty {
                    payloads.append(slice)
                }
            case 5: // 32-bit
                guard offset + 4 <= count else { return payloads }
                offset += 4
            default:
                return payloads
            }
        }
        return payloads
    }

    /// Returns a localized waiting reason when `raw_summary` contains pending `waiting_steps` (field 8).
    public static func waitingReasonFromRawSummary(_ rawSummary: Data?) -> String? {
        guard let rawSummary, !rawSummary.isEmpty else { return nil }
        let payloads = extractWaitingStepPayloads(from: rawSummary)
        guard !payloads.isEmpty else { return nil }

        let combined = payloads
            .compactMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .ascii) }
            .joined(separator: " ")
            .lowercased()

        if combined.contains("webview_browser") || combined.contains("browser_") {
            return "等待你审批浏览器操作"
        }
        if combined.contains("run_command") {
            return "等待你审批命令执行"
        }
        if combined.contains("ask_question") {
            return "等待你选择/回答"
        }
        if combined.contains("write_file") || combined.contains("edit_file") || combined.contains("replace_file") {
            return "等待你审批文件修改"
        }
        return "等待你审批操作"
    }
}
