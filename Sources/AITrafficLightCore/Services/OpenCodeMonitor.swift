import Foundation

/// Monitors OpenCode (v1.2+ SQLite `~/.local/share/opencode/opencode.db` with legacy JSON storage fallback).
public final class OpenCodeMonitor: @unchecked Sendable {
    public let baseDirectory: URL
    private let sqliteReader: SQLiteReader
    private let cacheLock = NSLock()
    private var lastSuccessfulResults: [ObservedConversation] = []
    private var lastSuccessfulAt: Date?
    private let cacheTTL: TimeInterval = 30.0
    private static let maxRunningAge: TimeInterval = 15 * 60

    public static func defaultBaseDirectory() -> URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("opencode", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/opencode", isDirectory: true)
    }

    public init(
        baseDirectory: URL = OpenCodeMonitor.defaultBaseDirectory(),
        sqliteReader: SQLiteReader = SQLiteReader()
    ) {
        self.baseDirectory = baseDirectory
        self.sqliteReader = sqliteReader
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        let dbPath = baseDirectory.appendingPathComponent("opencode.db", isDirectory: false).path
        if FileManager.default.fileExists(atPath: dbPath) {
            return pollSQLite(dbPath: dbPath, now: now)
        }
        let storageDir = baseDirectory.appendingPathComponent("storage", isDirectory: true)
        if FileManager.default.fileExists(atPath: storageDir.path) {
            return pollLegacyStorage(storageDir: storageDir, now: now)
        }
        return []
    }

    private func pollSQLite(dbPath: String, now: Date) -> [ObservedConversation] {
        let sessionSQL = """
        SELECT id, title, directory, time_created, time_updated, parent_id
        FROM session
        WHERE parent_id IS NULL OR parent_id = ''
        ORDER BY time_updated DESC
        LIMIT 30
        """
        guard let sessionRows = sqliteReader.queryOptional(databasePath: dbPath, sql: sessionSQL) else {
            cacheLock.lock()
            let isFresh = lastSuccessfulAt.map { now.timeIntervalSince($0) <= cacheTTL } ?? false
            let cached = isFresh ? lastSuccessfulResults : []
            cacheLock.unlock()
            return cached
        }

        let cutoff = now.timeIntervalSince1970 - 48 * 3600
        var results: [ObservedConversation] = []
        results.reserveCapacity(sessionRows.count)

        for row in sessionRows {
            guard let sessionId = row["id"]?.stringValue, !sessionId.isEmpty,
                  Self.isSafeToken(sessionId) else { continue }
            guard let updatedTs = Self.parseTimestamp(row["time_updated"]) ?? Self.parseTimestamp(row["time_created"]),
                  updatedTs >= cutoff else { continue }

            let msgSQL = """
            SELECT id, data, time_created, time_updated
            FROM message
            WHERE session_id = '\(sessionId)'
            ORDER BY time_created DESC
            LIMIT 2
            """
            let msgRows = sqliteReader.queryOptional(databasePath: dbPath, sql: msgSQL) ?? []
            guard let latestMsg = msgRows.first else { continue }

            let msgData = Self.parseJSONObject(latestMsg["data"]?.stringValue)
            var partDicts: [[String: Any]] = []
            if let msgId = latestMsg["id"]?.stringValue, Self.isSafeToken(msgId) {
                let partSQL = """
                SELECT data
                FROM part
                WHERE message_id = '\(msgId)'
                ORDER BY time_created DESC
                LIMIT 8
                """
                let partRows = sqliteReader.queryOptional(databasePath: dbPath, sql: partSQL) ?? []
                partDicts = partRows.compactMap { Self.parseJSONObject($0["data"]?.stringValue) }
            }

            let msgTs = Self.parseTimestamp(latestMsg["time_updated"]) ?? Self.parseTimestamp(latestMsg["time_created"])
            let effectiveTs = max(updatedTs, msgTs ?? 0)
            let updatedAt = Date(timeIntervalSince1970: effectiveTs)

            guard let resolved = Self.classifyMessage(
                messageData: msgData,
                parts: partDicts,
                updatedAt: updatedAt,
                now: now
            ) else { continue }

            let dir = row["directory"]?.stringValue
            let projectName = dir.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
            let title = DateParsing.cleanTitle(row["title"]?.stringValue, fallback: projectName ?? "OpenCode 对话")

            results.append(ObservedConversation(
                app: .openCode,
                conversationId: sessionId,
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

    private func pollLegacyStorage(storageDir: URL, now: Date) -> [ObservedConversation] {
        let sessionRoot = storageDir.appendingPathComponent("session", isDirectory: true)
        guard let projectDirs = try? FileManager.default.contentsOfDirectory(
            at: sessionRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var sessionFiles: [(url: URL, mtime: TimeInterval)] = []
        for dir in projectDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for file in files where file.pathExtension == "json" {
                let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
                sessionFiles.append((file, mtime))
            }
        }
        sessionFiles.sort { $0.mtime > $1.mtime }

        let cutoff = now.timeIntervalSince1970 - 48 * 3600
        var results: [ObservedConversation] = []
        for item in sessionFiles.prefix(20) where item.mtime >= cutoff {
            guard let data = try? Data(contentsOf: item.url),
                  let ses = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sesId = ses["id"] as? String, !sesId.isEmpty else { continue }
            if let parentId = ses["parentID"] as? String, !parentId.isEmpty { continue }

            let msgDir = storageDir.appendingPathComponent("message", isDirectory: true).appendingPathComponent(sesId, isDirectory: true)
            guard let msgFiles = try? FileManager.default.contentsOfDirectory(
                at: msgDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ), !msgFiles.isEmpty else { continue }

            let sortedMsgs = msgFiles
                .filter { $0.pathExtension == "json" }
                .map { url -> (URL, TimeInterval) in
                    let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
                    return (url, m)
                }
                .sorted { $0.1 > $1.1 }
            guard let latest = sortedMsgs.first,
                  let mData = try? Data(contentsOf: latest.0),
                  let msgObj = try? JSONSerialization.jsonObject(with: mData) as? [String: Any] else { continue }

            let updatedAt = Date(timeIntervalSince1970: max(item.mtime, latest.1))
            guard let resolved = Self.classifyMessage(messageData: msgObj, parts: [], updatedAt: updatedAt, now: now) else {
                continue
            }
            let dir = ses["directory"] as? String
            let projectName = dir.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
            let title = DateParsing.cleanTitle(ses["title"] as? String, fallback: projectName ?? "OpenCode 对话")
            results.append(ObservedConversation(
                app: .openCode,
                conversationId: sesId,
                title: title,
                subtitle: resolved.subtitle,
                rawStatus: resolved.status,
                updatedAt: updatedAt,
                projectName: projectName
            ))
        }
        return results
    }

    public static func classifyMessage(
        messageData: [String: Any],
        parts: [[String: Any]],
        updatedAt: Date,
        now: Date = Date()
    ) -> (status: RawConversationStatus, subtitle: String)? {
        let stamp = updatedAt.timeIntervalSince1970
        let age = now.timeIntervalSince(updatedAt)
        let role = ((messageData["role"] as? String) ?? "").lowercased()
        let finish = ((messageData["finish"] as? String) ?? "").lowercased()
        let timeDict = messageData["time"] as? [String: Any]
        let hasCompletedTime = (timeDict?["completed"] as? Double) != nil || (timeDict?["completed"] as? Int) != nil
        let hasError = messageData["error"] != nil

        var waitingReason: String? = nil
        var hasPendingTool = false

        for part in parts {
            let pType = ((part["type"] as? String) ?? "").lowercased()
            let tool = ((part["tool"] as? String) ?? "").lowercased()
            let stateDict = part["state"] as? [String: Any]
            let status = ((stateDict?["status"] as? String) ?? (part["status"] as? String) ?? "").lowercased()

            if ["waiting", "approval", "permission", "needs_input", "awaiting_approval"].contains(status) {
                waitingReason = "等待你审批操作"
                break
            }
            if (tool == "question" || tool.contains("ask_user") || tool.contains("ask_question")),
               ["pending", "running"].contains(status) {
                waitingReason = "等待你选择/回答"
                break
            }
            if pType == "tool", ["pending", "running"].contains(status) {
                hasPendingTool = true
            }
        }

        // 1. Permission / question waiting -> RED
        if let waitingReason {
            return (.needsInput(reason: waitingReason, stamp: stamp), waitingReason)
        }

        // 2. Active running -> YELLOW
        if role == "user", age <= maxRunningAge {
            return (.running, "正在生成回复")
        }
        if role == "assistant" {
            let isToolCallFinish = ["tool-calls", "tool_calls", "function_call"].contains(finish)
            if (hasPendingTool || isToolCallFinish), age <= maxRunningAge {
                return (.running, "正在执行工具")
            }
            if !hasCompletedTime && finish.isEmpty && !hasError, age <= maxRunningAge {
                return (.running, "正在思考与执行")
            }
            if hasError {
                return (.idle(stamp: stamp), "")
            }
            if !isToolCallFinish && (hasCompletedTime || !finish.isEmpty) {
                if age < 3.0 {
                    return (.running, "正在收尾")
                }
                return (.completed(stamp: stamp), "已完成，待查看")
            }
        }

        return nil
    }

    private static func parseTimestamp(_ value: SQLiteValue?) -> TimeInterval? {
        guard let value else { return nil }
        if let num = value.doubleValue, num.isFinite, num > 0 {
            return num > 1e12 ? (num / 1_000.0) : num
        }
        if let str = value.stringValue, let parsed = DateParsing.parse(str) {
            return parsed.timeIntervalSince1970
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

    private static func isSafeToken(_ token: String) -> Bool {
        token.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
    }
}
