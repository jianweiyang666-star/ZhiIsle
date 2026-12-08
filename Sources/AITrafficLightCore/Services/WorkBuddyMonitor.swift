import Foundation

public final class WorkBuddyMonitor: @unchecked Sendable {
    // WorkBuddy retires persisted in-flight sessions after 30 minutes.
    private static let maxInFlightAge: TimeInterval = 30 * 60
    private let databaseURL: URL
    private let sqliteReader: SQLiteReader
    private let lock = NSLock()
    private var lastRows: [[String: SQLiteValue]] = []

    public init(
        databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".workbuddy", isDirectory: true)
            .appendingPathComponent("workbuddy.db"),
        sqliteReader: SQLiteReader = SQLiteReader()
    ) {
        self.databaseURL = databaseURL
        self.sqliteReader = sqliteReader
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        let oldestInFlight = now.addingTimeInterval(-Self.maxInFlightAge).timeIntervalSince1970 * 1_000
        let sql = """
        SELECT id, cwd, title, custom_title, status, created_at, updated_at, last_activity_at
        FROM sessions
        WHERE deleted_at IS NULL
          AND COALESCE(is_background_automation, 0) = 0
          AND COALESCE(transport, 'local') = 'local'
          AND lower(status) IN ('pending', 'planning', 'working', 'completed')
          AND (lower(status) <> 'pending' OR last_activity_at > created_at)
          AND (lower(status) NOT IN ('planning', 'working') OR updated_at >= \(oldestInFlight))
        ORDER BY lower(status) = 'completed', COALESCE(last_activity_at, updated_at) DESC
        LIMIT 50
        """

        lock.lock()
        defer { lock.unlock() }
        if let rows = sqliteReader.queryOptional(databasePath: databaseURL.path, sql: sql) {
            lastRows = rows
        }

        return lastRows.compactMap { row in
            guard let id = row["id"]?.stringValue, !id.isEmpty,
                  let updatedAt = Self.date(row["updated_at"]) else { return nil }
            let activityAt = Self.date(row["last_activity_at"])
            let eventDate = activityAt ?? updatedAt
            let stamp = eventDate.timeIntervalSince1970
            let status: RawConversationStatus
            let subtitle: String

            switch row["status"]?.stringValue?.lowercased() {
            case "pending":
                // WorkBuddy also stores untouched chats as pending, without a recorded turn.
                guard let activityAt, let createdAt = Self.date(row["created_at"]), activityAt > createdAt else {
                    return nil
                }
                subtitle = "等待你确认、选择或输入"
                status = .needsInput(reason: subtitle, stamp: stamp)

            case "planning", "working":
                guard now.timeIntervalSince(updatedAt) <= Self.maxInFlightAge else { return nil }
                subtitle = "正在运行中"
                status = .running

            case "completed":
                subtitle = "已完成，待查看"
                status = .completed(stamp: stamp)

            default:
                return nil
            }

            let customTitle = row["custom_title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = DateParsing.cleanTitle(
                customTitle.flatMap { $0.isEmpty ? nil : $0 } ?? row["title"]?.stringValue,
                fallback: "WorkBuddy 对话"
            )
            let cwd = row["cwd"]?.stringValue
            let projectName = cwd.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
            return ObservedConversation(
                app: .workBuddy,
                conversationId: id,
                title: title,
                subtitle: subtitle,
                rawStatus: status,
                updatedAt: status == .running ? updatedAt : eventDate,
                projectName: projectName
            )
        }
    }

    private static func date(_ value: SQLiteValue?) -> Date? {
        guard let milliseconds = value?.doubleValue, milliseconds.isFinite, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }
}
