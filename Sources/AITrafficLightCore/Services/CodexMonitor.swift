import Foundation

public final class CodexMonitor: @unchecked Sendable {
    public let baseDirectory: URL
    private let sqliteReader: SQLiteReader
    private let tailReader: TailFileReader
    private struct RolloutParseCacheKey: Hashable {
        let path: String
        let mtime: TimeInterval
        let size: UInt64
    }

    private enum RolloutLifecycleFacts {
        case needsInput(reason: String, stamp: TimeInterval)
        case activeRun(fileMtime: TimeInterval)
        case completed(stamp: TimeInterval)
        case idle

        func resolve(now: Date, fallbackUpdatedAt: TimeInterval) -> (status: RawConversationStatus, subtitle: String) {
            switch self {
            case .needsInput(let reason, let stamp):
                return (.needsInput(reason: reason, stamp: stamp), reason)
            case .activeRun(let fileMtime):
                if now.timeIntervalSince1970 - fileMtime <= 2 * 3600 {
                    return (.running, "正在执行任务")
                }
                return (.idle(stamp: fallbackUpdatedAt), "")
            case .completed(let stamp):
                if now.timeIntervalSince1970 - stamp < 3.0 {
                    return (.running, "正在收尾")
                }
                return (.completed(stamp: stamp), "已完成，待查看")
            case .idle:
                return (.idle(stamp: fallbackUpdatedAt), "")
            }
        }
    }

    private struct CachedRolloutEntry {
        let facts: RolloutLifecycleFacts
        var lastAccessTick: UInt64
    }

    private let cacheLock = NSLock()
    private var lastSuccessfulResults: [ObservedConversation] = []
    private var lastSuccessfulAt: Date?
    private var rolloutParseCache: [RolloutParseCacheKey: CachedRolloutEntry] = [:]
    private var rolloutCacheTick: UInt64 = 0
    private let maxRolloutCacheEntries = 96
    private let cacheTTL: TimeInterval = 30.0

    public init(
        baseDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true),
        sqliteReader: SQLiteReader = SQLiteReader(),
        tailReader: TailFileReader = TailFileReader()
    ) {
        self.baseDirectory = baseDirectory
        self.sqliteReader = sqliteReader
        self.tailReader = tailReader
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        guard let dbPath = resolveStateDatabasePath() else {
            return []
        }

        let sql = """
        SELECT id,
               coalesce(nullif(name,''), nullif(title,''), preview, first_user_message) AS display_title,
               rollout_path,
               updated_at,
               updated_at_ms,
               cwd
        FROM threads
        WHERE archived = 0
          AND (attached_thread_parent_id IS NULL OR attached_thread_parent_id = '')
          AND (thread_source IS NULL OR thread_source != 'subagent')
          AND source NOT LIKE '{"subagent"%'
        ORDER BY updated_at DESC
        LIMIT 35
        """
        guard let rows = sqliteReader.queryOptional(databasePath: dbPath, sql: sql) else {
            cacheLock.lock()
            let isFresh = lastSuccessfulAt.map { now.timeIntervalSince($0) <= cacheTTL } ?? false
            let cached = isFresh ? lastSuccessfulResults : []
            cacheLock.unlock()
            return cached
        }
        var results: [ObservedConversation] = []
        results.reserveCapacity(rows.count)

        for (index, row) in rows.enumerated() {
            guard let id = row["id"]?.stringValue, !id.isEmpty else { continue }
            let rawTitle = row["display_title"]?.stringValue
            let title = DateParsing.cleanTitle(rawTitle, fallback: "Codex 对话")
            let updatedSeconds: TimeInterval
            if let ms = row["updated_at_ms"]?.doubleValue, ms > 0 {
                updatedSeconds = ms / 1000.0
            } else if let sec = row["updated_at"]?.doubleValue, sec > 0 {
                updatedSeconds = sec
            } else {
                updatedSeconds = now.timeIntervalSince1970
            }
            let updatedAt = Date(timeIntervalSince1970: updatedSeconds)
            let cwd = row["cwd"]?.stringValue
            let projectName = cwd.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }

            let rolloutPath = row["rollout_path"]?.stringValue ?? ""
            let isRecent = index < 20 || now.timeIntervalSince(updatedAt) < 24 * 3600

            var rawStatus: RawConversationStatus = .idle(stamp: updatedSeconds)
            var subtitle = ""

            if isRecent, !rolloutPath.isEmpty {
                let parsed = parseRolloutCached(
                    atPath: rolloutPath,
                    now: now,
                    fallbackUpdatedAt: updatedSeconds
                )
                rawStatus = parsed.status
                subtitle = parsed.subtitle
            }

            results.append(ObservedConversation(
                app: .codex,
                conversationId: id,
                title: title,
                subtitle: subtitle,
                rawStatus: rawStatus,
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

    private func resolveStateDatabasePath() -> String? {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: baseDirectory.path) else {
            return nil
        }
        let candidates = items.filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
        guard !candidates.isEmpty else {
            let fallback = baseDirectory.appendingPathComponent("state_5.sqlite").path
            return FileManager.default.fileExists(atPath: fallback) ? fallback : nil
        }
        let sorted = candidates.sorted { a, b in
            let numA = Int(a.replacingOccurrences(of: "state_", with: "").replacingOccurrences(of: ".sqlite", with: "")) ?? 0
            let numB = Int(b.replacingOccurrences(of: "state_", with: "").replacingOccurrences(of: ".sqlite", with: "")) ?? 0
            return numA > numB
        }
        return baseDirectory.appendingPathComponent(sorted[0]).path
    }

    private func parseRolloutCached(
        atPath path: String,
        now: Date,
        fallbackUpdatedAt: TimeInterval
    ) -> (status: RawConversationStatus, subtitle: String) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return (.idle(stamp: fallbackUpdatedAt), "")
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? fallbackUpdatedAt
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let key = RolloutParseCacheKey(path: path, mtime: mtime, size: size)

        cacheLock.lock()
        if var cached = rolloutParseCache[key] {
            rolloutCacheTick &+= 1
            cached.lastAccessTick = rolloutCacheTick
            rolloutParseCache[key] = cached
            cacheLock.unlock()
            return cached.facts.resolve(now: now, fallbackUpdatedAt: fallbackUpdatedAt)
        }
        cacheLock.unlock()

        let (lines, fileMtime) = tailReader.readTailLinesUntilMatch(
            atPath: path,
            initialBytes: 65_536,
            maxBytes: 16_777_216,
            matchAnyOf: ["\"task_started\"", "\"task_complete\"", "\"turn_aborted\""]
        )
        let facts = Self.extractRolloutFacts(lines: lines, fileMtime: fileMtime ?? mtime)

        cacheLock.lock()
        rolloutCacheTick &+= 1
        if rolloutParseCache.count >= maxRolloutCacheEntries, rolloutParseCache[key] == nil,
           let victim = rolloutParseCache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick }) {
            rolloutParseCache.removeValue(forKey: victim.key)
        }
        rolloutParseCache[key] = CachedRolloutEntry(facts: facts, lastAccessTick: rolloutCacheTick)
        cacheLock.unlock()

        return facts.resolve(now: now, fallbackUpdatedAt: fallbackUpdatedAt)
    }

    public static func parseRolloutTail(
        lines: [String],
        fileMtime: TimeInterval,
        now: Date = Date(),
        fallbackUpdatedAt: TimeInterval
    ) -> (status: RawConversationStatus, subtitle: String) {
        let facts = extractRolloutFacts(lines: lines, fileMtime: fileMtime)
        return facts.resolve(now: now, fallbackUpdatedAt: fallbackUpdatedAt)
    }

    private static func extractRolloutFacts(
        lines: [String],
        fileMtime: TimeInterval
    ) -> RolloutLifecycleFacts {
        var lastTaskStartedIdx: Int?
        var lastTaskCompleteIdx: Int?
        var lastTaskCompleteTs: TimeInterval?
        var lastTurnAbortedIdx: Int?
        var lastApprovalEventIdx: Int?
        var lastApprovalReason: String?
        var lastApprovalTs: TimeInterval?
        var lastActiveWorkIdx: Int?

        var openUserInputCalls: [String: (idx: Int, reason: String, ts: TimeInterval)] = [:]
        var pendingAsyncUserInputs: [String: (idx: Int, reason: String, ts: TimeInterval)] = [:]

        for (idx, line) in lines.enumerated() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let topType = (obj["type"] as? String) ?? ""
            let ts = DateParsing.parse(obj["timestamp"] as? String)?.timeIntervalSince1970 ?? fileMtime
            let payload = obj["payload"] as? [String: Any]
            let payloadType = (payload?["type"] as? String) ?? ""

            if topType == "event_msg" {
                let lowerType = payloadType.lowercased()
                if payloadType == "task_started" {
                    lastTaskStartedIdx = idx
                } else if payloadType == "task_complete" {
                    lastTaskCompleteIdx = idx
                    lastTaskCompleteTs = ts
                    openUserInputCalls.removeAll()
                    pendingAsyncUserInputs.removeAll()
                    lastApprovalEventIdx = nil
                } else if payloadType == "turn_aborted" {
                    lastTurnAbortedIdx = idx
                    openUserInputCalls.removeAll()
                    pendingAsyncUserInputs.removeAll()
                    lastApprovalEventIdx = nil
                } else if payloadType == "user_message" || payloadType == "user_input_response" {
                    openUserInputCalls.removeAll()
                    pendingAsyncUserInputs.removeAll()
                    lastApprovalEventIdx = nil
                } else if lowerType.contains("approval") || lowerType.contains("elicitation") || lowerType.contains("user_input_request") || lowerType.contains("plan_approval") {
                    lastApprovalEventIdx = idx
                    lastApprovalReason = "等待你审批确认"
                    lastApprovalTs = ts
                }
            } else if topType == "response_item", let payload {
                if payloadType == "function_call" || payloadType == "custom_tool_call" {
                    lastActiveWorkIdx = idx
                    let name = (payload["name"] as? String) ?? ""
                    let callId = (payload["call_id"] as? String) ?? "idx_\(idx)"
                    if name == "request_user_input_async" {
                        pendingAsyncUserInputs[callId] = (idx: idx, reason: "等待你选择/输入", ts: ts)
                    } else if ["request_user_input", "ask_user_question", "request_permissions"].contains(name) {
                        let reason = (name == "request_permissions") ? "等待你审批确认" : "等待你选择/输入"
                        openUserInputCalls[callId] = (idx: idx, reason: reason, ts: ts)
                    }
                } else if payloadType == "function_call_output" || payloadType == "custom_tool_call_output" {
                    lastActiveWorkIdx = idx
                    if let callId = payload["call_id"] as? String {
                        openUserInputCalls.removeValue(forKey: callId)
                        if pendingAsyncUserInputs[callId] != nil && !Self.isAcceptedAsyncAck(payload["output"]) {
                            pendingAsyncUserInputs.removeValue(forKey: callId)
                        }
                    }
                } else if payloadType == "reasoning" {
                    lastActiveWorkIdx = idx
                } else if payloadType == "message" {
                    let role = payload["role"] as? String
                    let phase = payload["phase"] as? String
                    if role == "user" {
                        openUserInputCalls.removeAll()
                        pendingAsyncUserInputs.removeAll()
                        lastApprovalEventIdx = nil
                    } else if phase == "commentary" {
                        lastActiveWorkIdx = idx
                    }
                }
            }
        }

        // 1. Check unresolved user input call (sync or async) or trailing approval request
        let allPendingInputs = Array(openUserInputCalls.values) + Array(pendingAsyncUserInputs.values)
        if let pendingCall = allPendingInputs.max(by: { $0.idx < $1.idx }) {
            let maxEndIdx = max(lastTaskCompleteIdx ?? -1, lastTurnAbortedIdx ?? -1)
            if pendingCall.idx > maxEndIdx {
                return .needsInput(reason: pendingCall.reason, stamp: pendingCall.ts)
            }
        }

        if let approvalIdx = lastApprovalEventIdx {
            let maxEndIdx = max(lastTaskCompleteIdx ?? -1, lastTurnAbortedIdx ?? -1)
            if approvalIdx > maxEndIdx {
                let reason = lastApprovalReason ?? "等待你审批确认"
                return .needsInput(reason: reason, stamp: lastApprovalTs ?? fileMtime)
            }
        }

        // 2. Active turn or active work occurring after last completion
        let startIdx = lastTaskStartedIdx ?? -1
        let completeIdx = lastTaskCompleteIdx ?? -1
        let abortIdx = lastTurnAbortedIdx ?? -1
        let activeWorkIdx = lastActiveWorkIdx ?? -1

        if (startIdx > completeIdx && startIdx > abortIdx) || (activeWorkIdx > completeIdx && activeWorkIdx > abortIdx) {
            return .activeRun(fileMtime: fileMtime)
        }

        // 3. Completed only when task_complete is the final terminal event and settled >= 3s
        if completeIdx >= 0 && completeIdx > abortIdx {
            let stamp = lastTaskCompleteTs ?? fileMtime
            return .completed(stamp: stamp)
        }

        return .idle
    }

    private static func isAcceptedAsyncAck(_ output: Any?) -> Bool {
        if let str = output as? String {
            let compact = str.replacingOccurrences(of: " ", with: "").lowercased()
            return compact.contains("\"accepted\":true")
        }
        if let dict = output as? [String: Any], let accepted = dict["accepted"] as? Bool {
            return accepted
        }
        return false
    }
}
