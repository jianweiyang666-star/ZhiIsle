import Foundation

public final class WorkBuddyMonitor: @unchecked Sendable {
    // WorkBuddy retires persisted local in-flight sessions after 30 minutes.
    private static let maxInFlightAge: TimeInterval = 30 * 60
    // Cloud sessions cached locally via patchStatusInCacheOnly keep their older updated_at while running.
    private static let maxCloudInFlightRowAge: TimeInterval = 7 * 24 * 3600

    private static let runningStatuses: Set<String> = [
        "planning", "working", "streaming", "running", "in_progress"
    ]
    private static let explicitWaitingStatuses: Set<String> = [
        "waiting_permission", "waiting_question", "paused"
    ]

    private let explicitDatabaseURL: URL?
    private let sqliteReader: SQLiteReader
    private let lock = NSLock()
    private var lastRowsByPath: [String: [[String: SQLiteValue]]] = [:]

    public init(
        databaseURL: URL? = nil,
        sqliteReader: SQLiteReader = SQLiteReader()
    ) {
        self.explicitDatabaseURL = databaseURL
        self.sqliteReader = sqliteReader
    }

    public static func discoverDatabaseURLs(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var candidates: [URL] = []
        var seen = Set<String>()

        func appendCandidate(_ url: URL) {
            let standardized = url.standardizedFileURL
            let key = standardized.path
            guard !key.isEmpty, seen.insert(key).inserted else { return }
            candidates.append(standardized)
        }

        for envKey in ["WORKBUDDY_CONFIG_DIR", "CODEBUDDY_CONFIG_DIR"] {
            if let raw = environment[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                appendCandidate(URL(fileURLWithPath: raw, isDirectory: true).appendingPathComponent("workbuddy.db"))
            }
        }

        if let folderName = environment["WORKBUDDY_DATA_FOLDER_NAME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !folderName.isEmpty {
            appendCandidate(
                homeDirectory
                    .appendingPathComponent(folderName, isDirectory: true)
                    .appendingPathComponent("workbuddy.db")
            )
        }

        appendCandidate(
            homeDirectory
                .appendingPathComponent(".workbuddy", isDirectory: true)
                .appendingPathComponent("workbuddy.db")
        )
        appendCandidate(
            homeDirectory
                .appendingPathComponent(".codebuddy", isDirectory: true)
                .appendingPathComponent("workbuddy.db")
        )

        if let fallbackHome = environment["WORKBUDDY_FALLBACK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallbackHome.isEmpty {
            appendCandidate(
                URL(fileURLWithPath: fallbackHome, isDirectory: true)
                    .appendingPathComponent(".workbuddy", isDirectory: true)
                    .appendingPathComponent("workbuddy.db")
            )
        }

        return candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        let dbURLs: [URL]
        if let explicit = explicitDatabaseURL {
            dbURLs = FileManager.default.fileExists(atPath: explicit.path) ? [explicit] : []
        } else {
            dbURLs = Self.discoverDatabaseURLs()
        }
        guard !dbURLs.isEmpty else { return [] }

        let oldestInFlight = now.addingTimeInterval(-Self.maxInFlightAge).timeIntervalSince1970 * 1_000
        let runningStatusSQL = "'planning', 'working', 'streaming', 'running', 'in_progress'"
        let trackedStatusSQL = "'pending', 'waiting_permission', 'waiting_question', 'paused', \(runningStatusSQL), 'completed'"

        // Tier 1: WorkBuddy 5.x unified schema (local + cloud, deleted_at IS NULL OR deleted_at < 0)
        let primarySQL = """
        SELECT id, cwd, title, custom_title, status, created_at, updated_at, last_activity_at,
               transport, session_settings
        FROM sessions
        WHERE (deleted_at IS NULL OR deleted_at < 0)
          AND COALESCE(is_background_automation, 0) = 0
          AND lower(status) IN (\(trackedStatusSQL))
          AND (
            lower(status) <> 'pending'
            OR lower(COALESCE(transport, 'local')) = 'cloud'
            OR last_activity_at > created_at
            OR updated_at > created_at
          )
          AND (
            lower(status) NOT IN (\(runningStatusSQL))
            OR lower(COALESCE(transport, 'local')) = 'cloud'
            OR updated_at >= \(oldestInFlight)
            OR last_activity_at >= \(oldestInFlight)
          )
        ORDER BY CASE WHEN lower(status) = 'completed' THEN 1 ELSE 0 END,
                 COALESCE(last_activity_at, updated_at, created_at) DESC
        LIMIT 80
        """

        // Tier 2: Pre-0012 schema (without transport / session_settings columns)
        let fallbackNoTransportSQL = """
        SELECT id, cwd, title, custom_title, status, created_at, updated_at, last_activity_at
        FROM sessions
        WHERE (deleted_at IS NULL OR deleted_at < 0)
          AND COALESCE(is_background_automation, 0) = 0
          AND lower(status) IN (\(trackedStatusSQL))
          AND (lower(status) <> 'pending' OR last_activity_at > created_at OR updated_at > created_at)
          AND (lower(status) NOT IN (\(runningStatusSQL)) OR updated_at >= \(oldestInFlight) OR last_activity_at >= \(oldestInFlight))
        ORDER BY CASE WHEN lower(status) = 'completed' THEN 1 ELSE 0 END,
                 COALESCE(last_activity_at, updated_at, created_at) DESC
        LIMIT 80
        """

        // Tier 3: Minimal legacy schema (only core columns)
        let minimalFallbackSQL = """
        SELECT id, cwd, title, status, created_at, updated_at
        FROM sessions
        WHERE (deleted_at IS NULL OR deleted_at < 0)
          AND lower(status) IN (\(trackedStatusSQL))
          AND (lower(status) <> 'pending' OR updated_at > created_at)
          AND (lower(status) NOT IN (\(runningStatusSQL)) OR updated_at >= \(oldestInFlight))
        ORDER BY CASE WHEN lower(status) = 'completed' THEN 1 ELSE 0 END,
                 COALESCE(updated_at, created_at) DESC
        LIMIT 80
        """

        var mergedByID: [String: ObservedConversation] = [:]

        for dbURL in dbURLs {
            let dbPath = dbURL.path
            let queried = sqliteReader.queryOptional(databasePath: dbPath, sql: primarySQL)
                ?? sqliteReader.queryOptional(databasePath: dbPath, sql: fallbackNoTransportSQL)
                ?? sqliteReader.queryOptional(databasePath: dbPath, sql: minimalFallbackSQL)

            let rows: [[String: SQLiteValue]]
            lock.lock()
            if let queried {
                lastRowsByPath[dbPath] = queried
                rows = queried
            } else {
                rows = lastRowsByPath[dbPath] ?? []
            }
            lock.unlock()

            let dbFreshDate = Self.databaseModificationDate(atPath: dbPath)
            let isDatabaseRecentlyActive: Bool = {
                guard let dbFreshDate else { return false }
                let delta = now.timeIntervalSince(dbFreshDate)
                return delta >= -60 && delta <= Self.maxInFlightAge
            }()

            for row in rows {
                guard let obs = Self.parseSessionRow(
                    row,
                    now: now,
                    isDatabaseRecentlyActive: isDatabaseRecentlyActive
                ) else { continue }

                if let existing = mergedByID[obs.conversationId] {
                    if Self.observationPriority(obs.rawStatus) < Self.observationPriority(existing.rawStatus)
                        || (Self.observationPriority(obs.rawStatus) == Self.observationPriority(existing.rawStatus)
                            && obs.updatedAt > existing.updatedAt) {
                        mergedByID[obs.conversationId] = obs
                    }
                } else {
                    mergedByID[obs.conversationId] = obs
                }
            }
        }

        return Array(mergedByID.values).sorted { lhs, rhs in
            let lp = Self.observationPriority(lhs.rawStatus)
            let rp = Self.observationPriority(rhs.rawStatus)
            if lp != rp { return lp < rp }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private static func parseSessionRow(
        _ row: [String: SQLiteValue],
        now: Date,
        isDatabaseRecentlyActive: Bool
    ) -> ObservedConversation? {
        guard let id = row["id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }

        if let settings = row["session_settings"]?.stringValue,
           settings.contains("\"wbHomeTaskPrewarm\":\"1\"") || settings.contains("\"wbHomeTaskPrewarm\": \"1\"") {
            return nil
        }

        let createdAt = date(row["created_at"])
        let updatedAt = date(row["updated_at"]) ?? createdAt
        guard let updatedAt else { return nil }

        let activityAt = date(row["last_activity_at"])
        let eventDate = activityAt ?? updatedAt
        let latestInFlightDate = max(updatedAt, activityAt ?? updatedAt)
        let stamp = eventDate.timeIntervalSince1970
        let transport = (row["transport"]?.stringValue ?? "local").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isCloud = (transport == "cloud")
        let statusLower = (row["status"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let rawStatus: RawConversationStatus
        let subtitle: String

        if explicitWaitingStatuses.contains(statusLower) {
            let reason: String
            switch statusLower {
            case "waiting_permission": reason = "等待你审批权限"
            case "waiting_question": reason = "等待你回答问题"
            case "paused": reason = "任务已暂停，等你确认"
            default: reason = "等待你确认、选择或输入"
            }
            subtitle = isCloud ? "云端 · \(reason)" : reason
            rawStatus = .needsInput(reason: subtitle, stamp: max(stamp, updatedAt.timeIntervalSince1970))
        } else if statusLower == "pending" {
            // WorkBuddy stores brand-new untouched local chats with default status 'Pending'
            // where updated_at == created_at and last_activity_at is NULL or == created_at.
            let hasActivity: Bool
            if isCloud {
                hasActivity = true
            } else if let createdAt {
                let activityMoved = activityAt.map { $0 > createdAt } ?? false
                let updatedMoved = updatedAt > createdAt
                hasActivity = activityMoved || updatedMoved
            } else {
                hasActivity = true
            }
            guard hasActivity else { return nil }
            let reason = "等待你确认、选择或输入"
            subtitle = isCloud ? "云端 · \(reason)" : reason
            rawStatus = .needsInput(reason: subtitle, stamp: max(stamp, updatedAt.timeIntervalSince1970))
        } else if runningStatuses.contains(statusLower) {
            let age = now.timeIntervalSince(latestInFlightDate)
            let isFreshLocal = age <= maxInFlightAge
            let isFreshCloud = isCloud && isDatabaseRecentlyActive && age <= maxCloudInFlightRowAge
            guard isFreshLocal || isFreshCloud else { return nil }
            subtitle = isCloud ? "云端 · 正在运行中" : "正在运行中"
            rawStatus = .running
        } else if statusLower == "completed" {
            subtitle = isCloud ? "云端 · 已完成，待查看" : "已完成，待查看"
            rawStatus = .completed(stamp: stamp)
        } else {
            return nil
        }

        let customTitle = row["custom_title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = DateParsing.cleanTitle(
            customTitle.flatMap { $0.isEmpty ? nil : $0 } ?? row["title"]?.stringValue,
            fallback: isCloud ? "WorkBuddy 云端对话" : "WorkBuddy 对话"
        )
        let cwd = row["cwd"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectName: String?
        if let cwd, !cwd.isEmpty {
            projectName = URL(fileURLWithPath: cwd).lastPathComponent
        } else {
            projectName = isCloud ? "云端" : nil
        }

        return ObservedConversation(
            app: .workBuddy,
            conversationId: id,
            title: title,
            subtitle: subtitle,
            rawStatus: rawStatus,
            updatedAt: rawStatus == .running ? latestInFlightDate : eventDate,
            projectName: projectName
        )
    }

    private static func observationPriority(_ status: RawConversationStatus) -> Int {
        switch status {
        case .needsInput: return 0
        case .running: return 1
        case .completed: return 2
        case .idle: return 3
        }
    }

    private static func databaseModificationDate(atPath dbPath: String) -> Date? {
        var latest: Date?
        for path in [dbPath, dbPath + "-wal"] {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let mdate = attrs[.modificationDate] as? Date {
                if let current = latest {
                    if mdate > current { latest = mdate }
                } else {
                    latest = mdate
                }
            }
        }
        return latest
    }

    private static func date(_ value: SQLiteValue?) -> Date? {
        guard let raw = value?.doubleValue, raw.isFinite, raw > 0 else { return nil }
        let seconds = raw > 1e12 ? (raw / 1_000.0) : raw
        return Date(timeIntervalSince1970: seconds)
    }
}
