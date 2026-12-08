import Foundation
import SQLite3

public enum SQLiteValue: Sendable, Equatable {
    case text(String)
    case integer(Int64)
    case double(Double)
    case blob(Data)
    case null

    public var stringValue: String? {
        switch self {
        case .text(let value): return value
        case .integer(let value): return String(value)
        case .double(let value): return String(value)
        case .blob, .null: return nil
        }
    }

    public var int64Value: Int64? {
        switch self {
        case .integer(let value): return value
        case .double(let value): return Int64(value)
        case .text(let value): return Int64(value)
        case .blob, .null: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .integer(let value): return Double(value)
        case .text(let value): return Double(value)
        case .blob, .null: return nil
        }
    }

    public var dataValue: Data? {
        switch self {
        case .blob(let data): return data
        default: return nil
        }
    }
}

public final class SQLiteReader: @unchecked Sendable {
    public init() {}

    /// Opens a SQLite database in strict read-only mode and returns rows keyed by column name.
    /// Returns an empty array if the database does not exist or cannot be queried.
    public func query(databasePath: String, sql: String) -> [[String: SQLiteValue]] {
        queryOptional(databasePath: databasePath, sql: sql) ?? []
    }

    /// Opens a SQLite database in strict read-only mode and returns rows keyed by column name.
    /// Returns `[]` if the database does not exist or yields zero rows; returns `nil` if a transient
    /// open/prepare/step error occurred so callers can retain their last good snapshot.
    public func queryOptional(databasePath: String, sql: String) -> [[String: SQLiteValue]]? {
        guard FileManager.default.fileExists(atPath: databasePath) else {
            return []
        }

        if let rows = executeReadOnlyQuery(target: databasePath, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, sql: sql) {
            return rows
        }

        // In WAL mode, once the writer checkpoints and deletes -shm/-wal while idle,
        // plain SQLITE_OPEN_READONLY fails sqlite3_prepare_v2 with SQLITE_CANTOPEN (14).
        // When no non-empty -wal file exists, all committed data lives in the main DB file,
        // so opening with mode=ro&immutable=1 reads safely without writing -shm.
        if isWalAbsentOrEmpty(forDatabasePath: databasePath) {
            let uri = URL(fileURLWithPath: databasePath).absoluteString + "?mode=ro&immutable=1"
            if let rows = executeReadOnlyQuery(
                target: uri,
                flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX,
                sql: sql
            ) {
                return rows
            }
        }

        return nil
    }

    private func isWalAbsentOrEmpty(forDatabasePath path: String) -> Bool {
        let walPath = path + "-wal"
        guard FileManager.default.fileExists(atPath: walPath) else {
            return true
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: walPath),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value == 0
    }

    private func executeReadOnlyQuery(target: String, flags: Int32, sql: String) -> [[String: SQLiteValue]]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(target, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 1000)
        _ = sqlite3_exec(db, "PRAGMA query_only = ON;", nil, nil, nil)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let columnCount = sqlite3_column_count(stmt)
        let columnNames: [String] = (0..<columnCount).map { idx in
            if let cName = sqlite3_column_name(stmt, idx) {
                return String(cString: cName)
            }
            return "col_\(idx)"
        }

        var rows: [[String: SQLiteValue]] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var row: [String: SQLiteValue] = [:]
                row.reserveCapacity(Int(columnCount))
                for idx in 0..<columnCount {
                    let name = columnNames[Int(idx)]
                    switch sqlite3_column_type(stmt, idx) {
                    case SQLITE_TEXT:
                        if let ptr = sqlite3_column_text(stmt, idx) {
                            row[name] = .text(String(cString: ptr))
                        } else {
                            row[name] = .null
                        }
                    case SQLITE_INTEGER:
                        row[name] = .integer(sqlite3_column_int64(stmt, idx))
                    case SQLITE_FLOAT:
                        row[name] = .double(sqlite3_column_double(stmt, idx))
                    case SQLITE_BLOB:
                        let count = Int(sqlite3_column_bytes(stmt, idx))
                        if count > 0, let ptr = sqlite3_column_blob(stmt, idx) {
                            row[name] = .blob(Data(bytes: ptr, count: count))
                        } else {
                            row[name] = .blob(Data())
                        }
                    default:
                        row[name] = .null
                    }
                }
                rows.append(row)
            } else if rc == SQLITE_DONE {
                return rows
            } else {
                return nil
            }
        }
    }
}
