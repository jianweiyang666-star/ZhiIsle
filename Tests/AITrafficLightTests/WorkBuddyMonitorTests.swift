import Foundation
import SQLite3
import Testing
@testable import AITrafficLightCore

struct WorkBuddyMonitorTests {
    private let now = Date(timeIntervalSince1970: 1_700_010_000)

    @Test
    func readsLocalSessionStatesFromWorkBuddyDatabase() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = try createDatabase(in: directory)
        try executeSQL("""
            INSERT INTO sessions VALUES
            ('waiting', '/tmp/Menus', 'Generated', '  My label  ', 'pending',
                1700009900000, 1700010000000, 1700009990000, NULL, NULL, 'local', 1),
            ('blank', '/tmp/Menus', NULL, NULL, 'Pending',
                1700010000000, 1700010000000, NULL, NULL, NULL, 'local', 1),
            ('planning', '', NULL, '', 'Planning',
                1700009900000, 1700009992000, NULL, NULL, NULL, 'local', 1),
            ('working', '/tmp/Menus', 'Generating', NULL, 'working',
                1700009930000, 1700009994000, 1700009993000, NULL, 0, 'local', 1),
            ('phase-change', '/tmp/Menus', 'Resumed', NULL, 'working',
                1700007000000, 1700009994000, 1700008199000, NULL, 0, 'local', 1),
            ('stale', '/tmp/Menus', 'Stale', NULL, 'working',
                1700007000000, 1700008199000, 1700008199000, NULL, 0, 'local', 0),
            ('completed', '/tmp/Menus', 'Finished', ' ', 'completed',
                1700009940000, 1700009998000, 1700009996000, NULL, NULL, NULL, 0),
            ('deleted', '/tmp/Menus', NULL, NULL, 'completed',
                1700009950000, 1700010000000, 1700009990000, 1700010000000, NULL, 'local', 0),
            ('automation', '/tmp/Menus', NULL, NULL, 'completed',
                1700009950000, 1700010000000, 1700009990000, NULL, 1, 'local', 0),
            ('cloud', '/tmp/Menus', NULL, NULL, 'completed',
                1700009950000, 1700010000000, 1700009990000, NULL, NULL, 'cloud', 1),
            ('failed', '/tmp/Menus', NULL, NULL, 'failed',
                1700009950000, 1700010000000, 1700009990000, NULL, NULL, 'local', 0),
            ('terminated', '/tmp/Menus', NULL, NULL, 'terminated',
                1700009950000, 1700010000000, 1700009990000, NULL, NULL, 'local', 0);
            WITH RECURSIVE sample(n) AS (VALUES(1) UNION ALL SELECT n + 1 FROM sample WHERE n < 55)
            INSERT INTO sessions
            SELECT 'stale-' || n, '', NULL, NULL, 'working',
                1700007000000, 1700008199000, 1700008199000, NULL, 0, 'local', 1 FROM sample
            UNION ALL
            SELECT 'blank-' || n, '', NULL, NULL, 'pending',
                1700010000000, 1700010000000, NULL, NULL, 0, 'local', 1 FROM sample;
            """, databaseURL: databaseURL)

        let observations = WorkBuddyMonitor(databaseURL: databaseURL).poll(now: now)
        let byID = Dictionary(uniqueKeysWithValues: observations.map { ($0.conversationId, $0) })
        #expect(Set(byID.keys) == ["waiting", "planning", "working", "phase-change", "completed"])
        #expect(observations.allSatisfy { $0.app == .workBuddy })
        let waiting = try #require(byID["waiting"])
        #expect(waiting.rawStatus == .needsInput(reason: waiting.subtitle, stamp: 1_700_009_990))
        #expect(waiting.title == "My label")
        #expect(waiting.projectName == "Menus")
        #expect(byID["planning"]?.rawStatus == .running)
        #expect(byID["planning"]?.title == "WorkBuddy 对话")
        #expect(byID["working"]?.rawStatus == .running)
        #expect(byID["phase-change"]?.rawStatus == .running)
        #expect(byID["completed"]?.rawStatus == .completed(stamp: 1_700_009_996))
        #expect(byID["completed"]?.title == "Finished")
    }

    @Test
    func followsTurnTransitionsAndDoesNotReopenReadCompletionAfterRename() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = try createDatabase(in: directory)
        let monitor = WorkBuddyMonitor(databaseURL: databaseURL)
        let state = StateStore(
            storageURL: directory.appendingPathComponent("state.json"),
            initialNow: now.addingTimeInterval(-30)
        )

        try executeSQL("""
            INSERT INTO sessions VALUES
            ('session', '', 'Original', NULL, 'planning',
                1700009960000, 1700009980000, 1700009980000, NULL, 0, 'local', 1)
            """, databaseURL: databaseURL)
        #expect(state.reconcile(observed: monitor.poll(now: now)).first?.state == .yellow)

        try executeSQL("""
            UPDATE sessions SET status = 'pending', updated_at = 1700009985000, last_activity_at = 1700009985000
            WHERE id = 'session'
            """, databaseURL: databaseURL)
        #expect(state.reconcile(observed: monitor.poll(now: now)).first?.state == .red)

        try executeSQL("""
            UPDATE sessions SET status = 'completed', updated_at = 1700009990000, last_activity_at = 1700009990000
            WHERE id = 'session'
            """, databaseURL: databaseURL)
        let completed = try #require(state.reconcile(observed: monitor.poll(now: now)).first)
        #expect(completed.state == .green)
        state.markRead(task: completed, now: now)

        try executeSQL("""
            UPDATE sessions SET custom_title = 'Edited', updated_at = 1700010050000 WHERE id = 'session'
            """, databaseURL: databaseURL)
        let renamed = monitor.poll(now: now.addingTimeInterval(50))
        #expect(renamed.first?.title == "Edited")
        #expect(state.reconcile(observed: renamed).isEmpty)
    }

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aitl-workbuddy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func createDatabase(in directory: URL) throws -> URL {
        let databaseURL = directory.appendingPathComponent("workbuddy.db")
        try executeSQL("""
            CREATE TABLE sessions (
                id TEXT PRIMARY KEY, cwd TEXT, title TEXT, custom_title TEXT, status TEXT,
                created_at INTEGER, updated_at INTEGER, last_activity_at INTEGER, deleted_at INTEGER,
                is_background_automation INTEGER, transport TEXT, is_playground INTEGER
            );
            """, databaseURL: databaseURL)
        return databaseURL
    }

    private func executeSQL(_ sql: String, databaseURL: URL) throws {
        var handle: OpaquePointer?
        let openResult = sqlite3_open(databaseURL.path, &handle)
        defer { if let handle { sqlite3_close(handle) } }
        try #require(openResult == SQLITE_OK)
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        try #require(result == SQLITE_OK)
    }
}
