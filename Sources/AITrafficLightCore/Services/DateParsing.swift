import Foundation

enum DateParsing {
    private static let isoFormatterWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFormatterBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let sqliteFractionalFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSXXXXX"
        return f
    }()

    private static let sqliteBasicFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ssXXXXX"
        return f
    }()

    static func parse(_ string: String?) -> Date? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let d = isoFormatterWithFractional.date(from: raw) { return d }
        if let d = isoFormatterBasic.date(from: raw) { return d }
        if let d = sqliteFractionalFormatter.date(from: raw) { return d }
        if let d = sqliteBasicFormatter.date(from: raw) { return d }
        // Handle space separator without fractional 6-digit precision (e.g. .123 or no fractional)
        let tReplaced = raw.replacingOccurrences(of: " ", with: "T")
        if let d = isoFormatterWithFractional.date(from: tReplaced) { return d }
        if let d = isoFormatterBasic.date(from: tReplaced) { return d }
        return nil
    }

    static func cleanTitle(_ raw: String?, fallback: String, maxLength: Int = 56) -> String {
        guard let raw else { return fallback }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return fallback }
        if collapsed.count <= maxLength {
            return collapsed
        }
        let end = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
        return String(collapsed[..<end]) + "…"
    }
}
