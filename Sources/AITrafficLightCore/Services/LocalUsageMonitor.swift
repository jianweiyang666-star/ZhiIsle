import Foundation

public struct PlatformUsageSummary: Equatable, Sendable, Identifiable {
    public var id: AIApp { app }
    public let app: AIApp
    public let todayTokens: Int
    public let todayInputTokens: Int
    public let todayOutputTokens: Int
    public let todayCacheTokens: Int
    public let todayCostUSD: Double
    public let sessionCount: Int

    public init(
        app: AIApp,
        todayTokens: Int,
        todayInputTokens: Int,
        todayOutputTokens: Int,
        todayCacheTokens: Int,
        todayCostUSD: Double,
        sessionCount: Int
    ) {
        self.app = app
        self.todayTokens = todayTokens
        self.todayInputTokens = todayInputTokens
        self.todayOutputTokens = todayOutputTokens
        self.todayCacheTokens = todayCacheTokens
        self.todayCostUSD = todayCostUSD
        self.sessionCount = sessionCount
    }
}

public struct ConversationContextUsage: Equatable, Sendable {
    public let percent: Int
    public let usedTokens: Int
    public let windowTokens: Int

    public init(percent: Int, usedTokens: Int, windowTokens: Int) {
        self.percent = min(max(percent, 0), 100)
        self.usedTokens = max(0, usedTokens)
        self.windowTokens = max(1, windowTokens)
    }
}

public struct CodexRateLimitInfo: Equatable, Sendable {
    public let primaryUsedPercent: Int?
    public let primaryResetsAt: TimeInterval?
    public let secondaryUsedPercent: Int?
    public let secondaryResetsAt: TimeInterval?

    public init(
        primaryUsedPercent: Int?,
        primaryResetsAt: TimeInterval?,
        secondaryUsedPercent: Int?,
        secondaryResetsAt: TimeInterval?
    ) {
        self.primaryUsedPercent = primaryUsedPercent
        self.primaryResetsAt = primaryResetsAt
        self.secondaryUsedPercent = secondaryUsedPercent
        self.secondaryResetsAt = secondaryResetsAt
    }
}

public struct UsageSnapshot: Equatable, Sendable {
    public let updatedAt: Date
    public let todayTotalTokens: Int
    public let todayInputTokens: Int
    public let todayOutputTokens: Int
    public let todayCacheTokens: Int
    public let todayEstimatedCostUSD: Double
    public let byApp: [PlatformUsageSummary]
    public let contextByTaskKey: [String: ConversationContextUsage]
    public let codexRateLimits: CodexRateLimitInfo?

    public init(
        updatedAt: Date,
        todayTotalTokens: Int,
        todayInputTokens: Int,
        todayOutputTokens: Int,
        todayCacheTokens: Int,
        todayEstimatedCostUSD: Double,
        byApp: [PlatformUsageSummary],
        contextByTaskKey: [String: ConversationContextUsage],
        codexRateLimits: CodexRateLimitInfo?
    ) {
        self.updatedAt = updatedAt
        self.todayTotalTokens = todayTotalTokens
        self.todayInputTokens = todayInputTokens
        self.todayOutputTokens = todayOutputTokens
        self.todayCacheTokens = todayCacheTokens
        self.todayEstimatedCostUSD = todayEstimatedCostUSD
        self.byApp = byApp
        self.contextByTaskKey = contextByTaskKey
        self.codexRateLimits = codexRateLimits
    }

    public static let empty = UsageSnapshot(
        updatedAt: Date(timeIntervalSince1970: 0),
        todayTotalTokens: 0,
        todayInputTokens: 0,
        todayOutputTokens: 0,
        todayCacheTokens: 0,
        todayEstimatedCostUSD: 0,
        byApp: [],
        contextByTaskKey: [:],
        codexRateLimits: nil
    )

    public var highContextTaskCount: Int {
        contextByTaskKey.values.filter { $0.percent >= 70 }.count
    }

    public static func formatTokens(_ count: Int) -> String {
        let n = max(0, count)
        if n >= 1_000_000_000 {
            return String(format: "%.2fB", Double(n) / 1_000_000_000.0)
        }
        if n >= 1_000_000 {
            let val = Double(n) / 1_000_000.0
            return val >= 100 ? String(format: "%.0fM", val) : (val >= 10 ? String(format: "%.1fM", val) : String(format: "%.2fM", val))
        }
        if n >= 1_000 {
            let val = Double(n) / 1_000.0
            return val >= 100 ? String(format: "%.0fK", val) : String(format: "%.1fK", val)
        }
        return "\(n)"
    }
}

public final class LocalUsageMonitor: @unchecked Sendable {
    public let antigravityDir: URL
    public let claudeDir: URL
    public let codexDir: URL
    public let workBuddyDBPath: String
    public let qwenWorkDBPath: String
    public let openCodeBaseDirs: [URL]
    public let clineRoots: [ClineMonitor.ExtensionRoot]

    private let sqliteReader: SQLiteReader
    private let tailReader: TailFileReader

    private struct CachedFileUsage {
        let dayKey: String
        let mtime: TimeInterval
        let size: UInt64
        let inputTokens: Int
        let outputTokens: Int
        let cacheTokens: Int
        let latestContext: ConversationContextUsage?
        let rateLimits: CodexRateLimitInfo?
        var accessTick: UInt64
    }

    private let cacheLock = NSLock()
    private var fileCache: [String: CachedFileUsage] = [:]
    private var accessCounter: UInt64 = 0
    private let maxCachedFiles = 96

    public static func defaultWorkBuddyDBPath() -> String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".workbuddy/workbuddy.db").path
    }

    public static func defaultQwenWorkDBPath() -> String {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let qwen = appSupport.appendingPathComponent("QwenWorkCN/data/agents.db").path
        if FileManager.default.fileExists(atPath: qwen) { return qwen }
        let qoder = appSupport.appendingPathComponent("QoderWork/data/agents.db").path
        if FileManager.default.fileExists(atPath: qoder) { return qoder }
        return qwen
    }

    public static func defaultOpenCodeBaseDirs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".local/share/opencode", isDirectory: true),
            home.appendingPathComponent("Library/Application Support/opencode", isDirectory: true)
        ]
    }

    public init(
        antigravityDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity", isDirectory: true),
        claudeDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true),
        codexDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true),
        workBuddyDBPath: String = LocalUsageMonitor.defaultWorkBuddyDBPath(),
        qwenWorkDBPath: String = LocalUsageMonitor.defaultQwenWorkDBPath(),
        openCodeBaseDirs: [URL] = LocalUsageMonitor.defaultOpenCodeBaseDirs(),
        clineRoots: [ClineMonitor.ExtensionRoot] = ClineMonitor.defaultRoots(),
        sqliteReader: SQLiteReader = SQLiteReader(),
        tailReader: TailFileReader = TailFileReader(maxCachedFiles: 64, maxCachedBytes: 8 * 1024 * 1024)
    ) {
        self.antigravityDir = antigravityDir
        self.claudeDir = claudeDir
        self.codexDir = codexDir
        self.workBuddyDBPath = workBuddyDBPath
        self.qwenWorkDBPath = qwenWorkDBPath
        self.openCodeBaseDirs = openCodeBaseDirs
        self.clineRoots = clineRoots
        self.sqliteReader = sqliteReader
        self.tailReader = tailReader
    }

    public func poll(enabledApps: Set<AIApp> = Set(AIApp.allCases), now: Date = Date()) -> UsageSnapshot {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTodaySec = startOfToday.timeIntervalSince1970
        let dayKey = Self.dayKey(for: startOfToday, calendar: calendar)

        var summaries: [PlatformUsageSummary] = []
        var contextMap: [String: ConversationContextUsage] = [:]
        var codexRateLimits: CodexRateLimitInfo? = nil

        if enabledApps.contains(.antigravity) {
            if let agy = scanAntigravity(startOfTodaySec: startOfTodaySec, dayKey: dayKey, contextOut: &contextMap) {
                summaries.append(agy)
            }
        }
        if enabledApps.contains(.claude) {
            if let claude = scanClaude(startOfTodaySec: startOfTodaySec, dayKey: dayKey, contextOut: &contextMap) {
                summaries.append(claude)
            }
        }
        if enabledApps.contains(.codex) {
            let (codex, rl) = scanCodex(startOfTodaySec: startOfTodaySec, dayKey: dayKey, contextOut: &contextMap)
            if let codex { summaries.append(codex) }
            codexRateLimits = rl
        }
        if enabledApps.contains(.workBuddy) {
            if let wb = scanWorkBuddy(startOfTodaySec: startOfTodaySec, contextOut: &contextMap) {
                summaries.append(wb)
            }
        }
        if enabledApps.contains(.qwenWork) {
            if let qw = scanQwenWork(startOfTodaySec: startOfTodaySec, contextOut: &contextMap) {
                summaries.append(qw)
            }
        }
        if enabledApps.contains(.openCode) {
            if let oc = scanOpenCode(startOfTodaySec: startOfTodaySec) {
                summaries.append(oc)
            }
        }
        if enabledApps.contains(.cline) {
            if let cl = scanCline(startOfTodaySec: startOfTodaySec) {
                summaries.append(cl)
            }
        }

        summaries.sort { $0.todayTokens > $1.todayTokens }

        var totalTokens = 0
        var totalIn = 0
        var totalOut = 0
        var totalCache = 0
        var totalCost = 0.0
        for s in summaries {
            totalTokens += s.todayTokens
            totalIn += s.todayInputTokens
            totalOut += s.todayOutputTokens
            totalCache += s.todayCacheTokens
            totalCost += s.todayCostUSD
        }

        return UsageSnapshot(
            updatedAt: now,
            todayTotalTokens: totalTokens,
            todayInputTokens: totalIn,
            todayOutputTokens: totalOut,
            todayCacheTokens: totalCache,
            todayEstimatedCostUSD: totalCost,
            byApp: summaries,
            contextByTaskKey: contextMap,
            codexRateLimits: codexRateLimits
        )
    }

    // MARK: - 1. Antigravity (Gemini)

    private func scanAntigravity(
        startOfTodaySec: TimeInterval,
        dayKey: String,
        contextOut: inout [String: ConversationContextUsage]
    ) -> PlatformUsageSummary? {
        let brainDir = antigravityDir.appendingPathComponent("brain", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: brainDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var recentFiles: [(convId: String, path: String, mtime: TimeInterval, size: UInt64)] = []
        for folder in folders {
            let logURL = folder.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
                  let mod = attrs[.modificationDate] as? Date else { continue }
            let mtime = mod.timeIntervalSince1970
            guard mtime >= startOfTodaySec - 3600 else { continue }
            let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            recentFiles.append((folder.lastPathComponent, logURL.path, mtime, size))
        }

        recentFiles.sort { $0.mtime > $1.mtime }
        var totalIn = 0
        var totalOut = 0
        var totalCache = 0
        var sessionsToday = 0

        for item in recentFiles.prefix(20) {
            let usage = cachedOrParse(path: item.path, mtime: item.mtime, size: item.size, dayKey: dayKey) {
                Self.parseAntigravityTranscript(atPath: item.path, startOfTodaySec: startOfTodaySec)
            }
            if let ctx = usage.latestContext {
                contextOut["\(AIApp.antigravity.rawValue):\(item.convId)"] = ctx
            }
            let sum = usage.inputTokens + usage.outputTokens + usage.cacheTokens
            if sum > 0 {
                totalIn += usage.inputTokens
                totalOut += usage.outputTokens
                totalCache += usage.cacheTokens
                sessionsToday += 1
            }
        }

        let total = totalIn + totalOut + totalCache
        guard total > 0 else { return nil }
        let cost = Self.estimateCostUSD(input: totalIn, output: totalOut, cache: totalCache)
        return PlatformUsageSummary(
            app: .antigravity,
            todayTokens: total,
            todayInputTokens: totalIn,
            todayOutputTokens: totalOut,
            todayCacheTokens: totalCache,
            todayCostUSD: cost,
            sessionCount: sessionsToday
        )
    }

    public static func parseAntigravityTranscript(atPath path: String, startOfTodaySec: TimeInterval) -> (input: Int, output: Int, cache: Int, context: ConversationContextUsage?) {
        guard let lines = readRecentLines(atPath: path, maxBytes: 2 * 1024 * 1024) else {
            return (0, 0, 0, nil)
        }
        var sumIn = 0
        var sumOut = 0
        var sumCache = 0
        var latestContext: ConversationContextUsage? = nil

        for line in lines where line.contains("\"input_tokens\"") || line.contains("\"output_tokens\"") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let inTok = intVal(obj["input_tokens"])
            let outTok = intVal(obj["output_tokens"])
            let cacheTok = intVal(obj["cache_read_tokens"])
            guard inTok > 0 || outTok > 0 || cacheTok > 0 else { continue }

            let model = (obj["model"] as? String ?? "").lowercased()
            let window = model.contains("claude") && !model.contains("1m") ? 200_000 : 1_000_000
            let used = inTok + cacheTok
            if used > 0 {
                let pct = Int(round(Double(used) / Double(window) * 100.0))
                latestContext = ConversationContextUsage(percent: pct, usedTokens: used, windowTokens: window)
            }

            if let createdStr = obj["created_at"] as? String ?? obj["timestamp"] as? String,
               let dt = DateParsing.parse(createdStr),
               dt.timeIntervalSince1970 >= startOfTodaySec {
                sumIn += inTok
                sumOut += outTok
                sumCache += cacheTok
            }
        }

        return (sumIn, sumOut, sumCache, latestContext)
    }

    // MARK: - 2. Claude Code

    private func scanClaude(
        startOfTodaySec: TimeInterval,
        dayKey: String,
        contextOut: inout [String: ConversationContextUsage]
    ) -> PlatformUsageSummary? {
        let projectsDir = claudeDir.appendingPathComponent("projects", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var files: [(sessionId: String, path: String, mtime: TimeInterval, size: UInt64)] = []
        for folder in folders {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items where item.pathExtension == "jsonl" {
                guard let vals = try? item.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      vals.isRegularFile == true,
                      let mod = vals.contentModificationDate else { continue }
                let mtime = mod.timeIntervalSince1970
                guard mtime >= startOfTodaySec - 3600 else { continue }
                let sid = item.deletingPathExtension().lastPathComponent
                files.append((sid, item.path, mtime, UInt64(max(0, vals.fileSize ?? 0))))
            }
        }

        files.sort { $0.mtime > $1.mtime }
        var totalIn = 0
        var totalOut = 0
        var totalCache = 0
        var sessionsToday = 0

        for item in files.prefix(20) {
            let usage = cachedOrParse(path: item.path, mtime: item.mtime, size: item.size, dayKey: dayKey) {
                Self.parseClaudeSession(atPath: item.path, startOfTodaySec: startOfTodaySec)
            }
            if let ctx = usage.latestContext {
                contextOut["\(AIApp.claude.rawValue):\(item.sessionId)"] = ctx
            }
            let sum = usage.inputTokens + usage.outputTokens + usage.cacheTokens
            if sum > 0 {
                totalIn += usage.inputTokens
                totalOut += usage.outputTokens
                totalCache += usage.cacheTokens
                sessionsToday += 1
            }
        }

        let total = totalIn + totalOut + totalCache
        guard total > 0 else { return nil }
        let cost = Self.estimateCostUSD(input: totalIn, output: totalOut, cache: totalCache)
        return PlatformUsageSummary(
            app: .claude,
            todayTokens: total,
            todayInputTokens: totalIn,
            todayOutputTokens: totalOut,
            todayCacheTokens: totalCache,
            todayCostUSD: cost,
            sessionCount: sessionsToday
        )
    }

    public static func parseClaudeSession(atPath path: String, startOfTodaySec: TimeInterval) -> (input: Int, output: Int, cache: Int, context: ConversationContextUsage?) {
        guard let lines = readRecentLines(atPath: path, maxBytes: 2 * 1024 * 1024) else {
            return (0, 0, 0, nil)
        }
        var byMessageId: [String: (inTok: Int, outTok: Int, cacheTok: Int)] = [:]
        var anonymousIn = 0
        var anonymousOut = 0
        var anonymousCache = 0
        var latestContext: ConversationContextUsage? = nil

        for line in lines where line.contains("\"usage\"") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any] else { continue }

            let inTok = intVal(usage["input_tokens"])
            let outTok = intVal(usage["output_tokens"])
            let cacheTok = intVal(usage["cache_read_input_tokens"]) + intVal(usage["cache_creation_input_tokens"])
            guard inTok > 0 || outTok > 0 || cacheTok > 0 else { continue }

            let model = (msg["model"] as? String ?? "").lowercased()
            let window = model.contains("1m") ? 1_000_000 : 200_000
            let used = inTok + cacheTok
            if used > 0 {
                let pct = Int(round(Double(used) / Double(window) * 100.0))
                latestContext = ConversationContextUsage(percent: pct, usedTokens: used, windowTokens: window)
            }

            if let tsStr = obj["timestamp"] as? String,
               let dt = DateParsing.parse(tsStr),
               dt.timeIntervalSince1970 >= startOfTodaySec {
                if let msgId = msg["id"] as? String, !msgId.isEmpty {
                    byMessageId[msgId] = (inTok, outTok, cacheTok)
                } else {
                    anonymousIn += inTok
                    anonymousOut += outTok
                    anonymousCache += cacheTok
                }
            }
        }

        var sumIn = anonymousIn
        var sumOut = anonymousOut
        var sumCache = anonymousCache
        for v in byMessageId.values {
            sumIn += v.inTok
            sumOut += v.outTok
            sumCache += v.cacheTok
        }
        return (sumIn, sumOut, sumCache, latestContext)
    }

    // MARK: - 3. Codex (GPT)

    private func scanCodex(
        startOfTodaySec: TimeInterval,
        dayKey: String,
        contextOut: inout [String: ConversationContextUsage]
    ) -> (PlatformUsageSummary?, CodexRateLimitInfo?) {
        guard let dbPath = resolveCodexDBPath() else { return (nil, nil) }
        let sql = """
        SELECT id, rollout_path, tokens_used, updated_at, updated_at_ms
        FROM threads
        WHERE archived = 0
          AND (thread_source IS NULL OR thread_source != 'subagent')
          AND COALESCE(updated_at, 0) >= \(Int64(startOfTodaySec) - 3600)
        ORDER BY updated_at DESC
        LIMIT 30
        """
        let fallbackSQL = """
        SELECT id, rollout_path, tokens_used, updated_at
        FROM threads
        WHERE archived = 0
          AND COALESCE(updated_at, 0) >= \(Int64(startOfTodaySec) - 3600)
        ORDER BY updated_at DESC
        LIMIT 30
        """
        guard let rows = sqliteReader.queryOptional(databasePath: dbPath, sql: sql)
                ?? sqliteReader.queryOptional(databasePath: dbPath, sql: fallbackSQL) else {
            return (nil, nil)
        }

        var totalTokens = 0
        var totalIn = 0
        var totalOut = 0
        var totalCache = 0
        var sessionsToday = 0
        var latestRateLimits: CodexRateLimitInfo? = nil

        for row in rows {
            guard let id = row["id"]?.stringValue, !id.isEmpty else { continue }
            let ms = row["updated_at_ms"]?.int64Value ?? 0
            let sec = row["updated_at"]?.int64Value ?? 0
            let updatedSec = ms > 0 ? Double(ms) / 1000.0 : Double(sec)
            let dbTokens = Int(max(0, row["tokens_used"]?.int64Value ?? 0))
            let rolloutPath = row["rollout_path"]?.stringValue ?? ""

            var handledByRollout = false
            if !rolloutPath.isEmpty,
               let attrs = try? FileManager.default.attributesOfItem(atPath: rolloutPath),
               let mod = attrs[.modificationDate] as? Date {
                let mtime = mod.timeIntervalSince1970
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                let parsed = cachedOrParseCodex(path: rolloutPath, mtime: mtime, size: size, dayKey: dayKey) {
                    Self.parseCodexRolloutUsage(atPath: rolloutPath, startOfTodaySec: startOfTodaySec, tailReader: self.tailReader)
                }
                if let ctx = parsed.latestContext {
                    contextOut["\(AIApp.codex.rawValue):\(id)"] = ctx
                }
                if latestRateLimits == nil, let rl = parsed.rateLimits {
                    latestRateLimits = rl
                }
                let rolloutSum = parsed.inputTokens + parsed.outputTokens + parsed.cacheTokens
                if rolloutSum > 0 {
                    totalIn += parsed.inputTokens
                    totalOut += parsed.outputTokens
                    totalCache += parsed.cacheTokens
                    totalTokens += rolloutSum
                    sessionsToday += 1
                    handledByRollout = true
                }
            }

            if !handledByRollout && updatedSec >= startOfTodaySec && dbTokens > 0 {
                totalTokens += dbTokens
                totalIn += dbTokens
                sessionsToday += 1
            }
        }

        guard totalTokens > 0 else { return (nil, latestRateLimits) }
        let cost = Self.estimateCostUSD(input: totalIn, output: totalOut, cache: totalCache)
        let summary = PlatformUsageSummary(
            app: .codex,
            todayTokens: totalTokens,
            todayInputTokens: totalIn,
            todayOutputTokens: totalOut,
            todayCacheTokens: totalCache,
            todayCostUSD: cost,
            sessionCount: sessionsToday
        )
        return (summary, latestRateLimits)
    }

    public static func parseCodexRolloutUsage(
        atPath path: String,
        startOfTodaySec: TimeInterval,
        tailReader: TailFileReader
    ) -> (input: Int, output: Int, cache: Int, context: ConversationContextUsage?, rateLimits: CodexRateLimitInfo?) {
        let (lines, _) = tailReader.readTailLines(atPath: path, maxBytes: 512 * 1024)
        var sumIn = 0
        var sumOut = 0
        var sumCache = 0
        var latestContext: ConversationContextUsage? = nil
        var rateLimits: CodexRateLimitInfo? = nil

        for line in lines where line.contains("\"token_count\"") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count" else { continue }

            if let info = payload["info"] as? [String: Any] {
                let window = max(1, intVal(info["model_context_window"], fallback: 256_000))
                if let lastUsage = info["last_token_usage"] as? [String: Any] {
                    let inTok = intVal(lastUsage["input_tokens"])
                    let cacheTok = intVal(lastUsage["cached_input_tokens"])
                    let outTok = intVal(lastUsage["output_tokens"])
                    let ctxUsed = inTok
                    if ctxUsed > 0 {
                        let pct = Int(round(Double(ctxUsed) / Double(window) * 100.0))
                        latestContext = ConversationContextUsage(percent: pct, usedTokens: ctxUsed, windowTokens: window)
                    }
                    if let tsStr = obj["timestamp"] as? String,
                       let dt = DateParsing.parse(tsStr),
                       dt.timeIntervalSince1970 >= startOfTodaySec {
                        sumIn += max(0, inTok - cacheTok)
                        sumCache += cacheTok
                        sumOut += outTok
                    }
                }
            }

            if let rl = payload["rate_limits"] as? [String: Any] {
                let primary = rl["primary"] as? [String: Any]
                let secondary = rl["secondary"] as? [String: Any]
                let pPct = optIntVal(primary?["used_percent"])
                let pReset = optDoubleVal(primary?["resets_at"])
                let sPct = optIntVal(secondary?["used_percent"])
                let sReset = optDoubleVal(secondary?["resets_at"])
                if pPct != nil || sPct != nil {
                    rateLimits = CodexRateLimitInfo(
                        primaryUsedPercent: pPct,
                        primaryResetsAt: pReset,
                        secondaryUsedPercent: sPct,
                        secondaryResetsAt: sReset
                    )
                }
            }
        }

        return (sumIn, sumOut, sumCache, latestContext, rateLimits)
    }

    private func resolveCodexDBPath() -> String? {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: codexDir.path) else {
            return nil
        }
        let candidates = items.filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
        let sorted = candidates.sorted { a, b in
            let na = Int(a.replacingOccurrences(of: "state_", with: "").replacingOccurrences(of: ".sqlite", with: "")) ?? 0
            let nb = Int(b.replacingOccurrences(of: "state_", with: "").replacingOccurrences(of: ".sqlite", with: "")) ?? 0
            return na > nb
        }
        if let first = sorted.first {
            return codexDir.appendingPathComponent(first).path
        }
        return nil
    }

    // MARK: - 4. WorkBuddy

    private func scanWorkBuddy(
        startOfTodaySec: TimeInterval,
        contextOut: inout [String: ConversationContextUsage]
    ) -> PlatformUsageSummary? {
        guard FileManager.default.fileExists(atPath: workBuddyDBPath) else { return nil }
        let sql = """
        SELECT session_id, used, size, updated_at
        FROM session_usage
        ORDER BY updated_at DESC
        LIMIT 30
        """
        guard let rows = sqliteReader.queryOptional(databasePath: workBuddyDBPath, sql: sql) else {
            return nil
        }

        let startOfTodayMs = Int64(startOfTodaySec * 1000)
        var todayUsed = 0
        var sessionCount = 0

        for row in rows {
            guard let sid = row["session_id"]?.stringValue, !sid.isEmpty else { continue }
            let used = Int(max(0, row["used"]?.int64Value ?? 0))
            let size = Int(max(1, row["size"]?.int64Value ?? 0))
            let updatedMs = row["updated_at"]?.int64Value ?? 0
            if used > 0 && size > 0 {
                let pct = Int(round(Double(used) / Double(size) * 100.0))
                contextOut["\(AIApp.workBuddy.rawValue):\(sid)"] = ConversationContextUsage(
                    percent: pct,
                    usedTokens: used,
                    windowTokens: size
                )
            }
            if updatedMs >= startOfTodayMs && used > 0 {
                todayUsed += used
                sessionCount += 1
            }
        }

        guard todayUsed > 0 else { return nil }
        return PlatformUsageSummary(
            app: .workBuddy,
            todayTokens: todayUsed,
            todayInputTokens: todayUsed,
            todayOutputTokens: 0,
            todayCacheTokens: 0,
            todayCostUSD: Self.estimateCostUSD(input: todayUsed, output: 0, cache: 0),
            sessionCount: sessionCount
        )
    }

    // MARK: - 5. QwenWork (千问办公)

    private func scanQwenWork(
        startOfTodaySec: TimeInterval,
        contextOut: inout [String: ConversationContextUsage]
    ) -> PlatformUsageSummary? {
        guard FileManager.default.fileExists(atPath: qwenWorkDBPath) else { return nil }
        let sql = """
        SELECT sc.chat_id, m.metadata, m.updated_at
        FROM messages m
        JOIN sub_chats sc ON sc.id = m.sub_chat_id
        WHERE m.metadata IS NOT NULL AND m.metadata != ''
          AND m.updated_at >= \(Int64(startOfTodaySec) - 86_400)
        ORDER BY m.updated_at DESC
        LIMIT 120
        """
        guard let rows = sqliteReader.queryOptional(databasePath: qwenWorkDBPath, sql: sql) else {
            return nil
        }

        var sumIn = 0
        var sumOut = 0
        var sumCost = 0.0
        var chatIdsToday = Set<String>()

        for row in rows {
            guard let chatId = row["chat_id"]?.stringValue, !chatId.isEmpty,
                  let metaStr = row["metadata"]?.stringValue,
                  let data = metaStr.data(using: .utf8),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            let key = "\(AIApp.qwenWork.rawValue):\(chatId)"
            if contextOut[key] == nil, let ratio = Self.optDoubleVal(meta["contextUsageRatio"]), ratio > 0 {
                let pct = Int(round((ratio <= 1.0 ? ratio * 100.0 : ratio)))
                contextOut[key] = ConversationContextUsage(percent: pct, usedTokens: pct * 2_000, windowTokens: 200_000)
            }

            let rawTs = Double(row["updated_at"]?.int64Value ?? 0)
            let tsSec = rawTs > 1e12 ? rawTs / 1000.0 : rawTs
            if tsSec >= startOfTodaySec {
                let inTok = Self.intVal(meta["inputTokens"])
                let outTok = Self.intVal(meta["outputTokens"])
                let cost = Self.optDoubleVal(meta["totalCostUsd"]) ?? 0
                if inTok > 0 || outTok > 0 || cost > 0 {
                    sumIn += inTok
                    sumOut += outTok
                    sumCost += cost
                    chatIdsToday.insert(chatId)
                }
            }
        }

        let total = sumIn + sumOut
        guard total > 0 || sumCost > 0 else { return nil }
        let finalCost = sumCost > 0 ? sumCost : Self.estimateCostUSD(input: sumIn, output: sumOut, cache: 0)
        return PlatformUsageSummary(
            app: .qwenWork,
            todayTokens: total,
            todayInputTokens: sumIn,
            todayOutputTokens: sumOut,
            todayCacheTokens: 0,
            todayCostUSD: finalCost,
            sessionCount: max(1, chatIdsToday.count)
        )
    }

    // MARK: - 6. OpenCode

    private func scanOpenCode(startOfTodaySec: TimeInterval) -> PlatformUsageSummary? {
        let startMs = Int64(startOfTodaySec * 1000)
        var sumIn = 0
        var sumOut = 0
        var sumCache = 0
        var sumCost = 0.0
        var sessions = Set<String>()

        for dir in openCodeBaseDirs {
            let dbPath = dir.appendingPathComponent("opencode.db").path
            guard FileManager.default.fileExists(atPath: dbPath) else { continue }
            let sql = """
            SELECT session_id, data, time_created
            FROM message
            ORDER BY time_created DESC
            LIMIT 120
            """
            guard let rows = sqliteReader.queryOptional(databasePath: dbPath, sql: sql) else { continue }
            for row in rows {
                let tsSec = Self.parseFlexibleTs(row["time_created"])
                guard tsSec >= startOfTodaySec else { continue }
                guard let dataStr = row["data"]?.stringValue,
                      let data = dataStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tokens = obj["tokens"] as? [String: Any] else { continue }
                let inTok = Self.intVal(tokens["input"])
                let outTok = Self.intVal(tokens["output"]) + Self.intVal(tokens["reasoning"])
                let cacheDict = tokens["cache"] as? [String: Any]
                let cacheTok = Self.intVal(cacheDict?["read"]) + Self.intVal(cacheDict?["write"])
                let cost = Self.optDoubleVal(obj["cost"]) ?? 0
                if inTok > 0 || outTok > 0 || cacheTok > 0 {
                    sumIn += inTok
                    sumOut += outTok
                    sumCache += cacheTok
                    sumCost += cost
                    if let sid = row["session_id"]?.stringValue { sessions.insert(sid) }
                }
            }
            _ = startMs
            break
        }

        let total = sumIn + sumOut + sumCache
        guard total > 0 else { return nil }
        let finalCost = sumCost > 0 ? sumCost : Self.estimateCostUSD(input: sumIn, output: sumOut, cache: sumCache)
        return PlatformUsageSummary(
            app: .openCode,
            todayTokens: total,
            todayInputTokens: sumIn,
            todayOutputTokens: sumOut,
            todayCacheTokens: sumCache,
            todayCostUSD: finalCost,
            sessionCount: max(1, sessions.count)
        )
    }

    // MARK: - 7. Cline / Roo Code

    private func scanCline(startOfTodaySec: TimeInterval) -> PlatformUsageSummary? {
        let startMs = startOfTodaySec * 1000.0
        var sumIn = 0
        var sumOut = 0
        var sumCache = 0
        var sumCost = 0.0
        var sessions = 0

        for root in clineRoots {
            let histURL = root.rootURL.appendingPathComponent("state/taskHistory.json")
            guard let data = try? Data(contentsOf: histURL),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                continue
            }
            for item in arr {
                guard let tsRaw = Self.optDoubleVal(item["ts"]) else { continue }
                let tsMs = tsRaw > 1e12 ? tsRaw : tsRaw * 1000.0
                guard tsMs >= startMs else { continue }
                let inTok = Self.intVal(item["tokensIn"])
                let outTok = Self.intVal(item["tokensOut"])
                let cacheTok = Self.intVal(item["cacheWrites"]) + Self.intVal(item["cacheReads"])
                let cost = Self.optDoubleVal(item["totalCost"]) ?? 0
                if inTok > 0 || outTok > 0 || cacheTok > 0 {
                    sumIn += inTok
                    sumOut += outTok
                    sumCache += cacheTok
                    sumCost += cost
                    sessions += 1
                }
            }
        }

        let total = sumIn + sumOut + sumCache
        guard total > 0 else { return nil }
        let finalCost = sumCost > 0 ? sumCost : Self.estimateCostUSD(input: sumIn, output: sumOut, cache: sumCache)
        return PlatformUsageSummary(
            app: .cline,
            todayTokens: total,
            todayInputTokens: sumIn,
            todayOutputTokens: sumOut,
            todayCacheTokens: sumCache,
            todayCostUSD: finalCost,
            sessionCount: sessions
        )
    }

    // MARK: - Cache & Parsing Helpers

    private func cachedOrParse(
        path: String,
        mtime: TimeInterval,
        size: UInt64,
        dayKey: String,
        parser: () -> (input: Int, output: Int, cache: Int, context: ConversationContextUsage?)
    ) -> CachedFileUsage {
        cacheLock.lock()
        if var entry = fileCache[path],
           entry.dayKey == dayKey,
           entry.mtime == mtime,
           entry.size == size {
            accessCounter &+= 1
            entry.accessTick = accessCounter
            fileCache[path] = entry
            cacheLock.unlock()
            return entry
        }
        cacheLock.unlock()

        let parsed = parser()
        cacheLock.lock()
        accessCounter &+= 1
        let entry = CachedFileUsage(
            dayKey: dayKey,
            mtime: mtime,
            size: size,
            inputTokens: parsed.input,
            outputTokens: parsed.output,
            cacheTokens: parsed.cache,
            latestContext: parsed.context,
            rateLimits: nil,
            accessTick: accessCounter
        )
        storeCacheLocked(path: path, entry: entry)
        cacheLock.unlock()
        return entry
    }

    private func cachedOrParseCodex(
        path: String,
        mtime: TimeInterval,
        size: UInt64,
        dayKey: String,
        parser: () -> (input: Int, output: Int, cache: Int, context: ConversationContextUsage?, rateLimits: CodexRateLimitInfo?)
    ) -> CachedFileUsage {
        cacheLock.lock()
        if var entry = fileCache[path],
           entry.dayKey == dayKey,
           entry.mtime == mtime,
           entry.size == size {
            accessCounter &+= 1
            entry.accessTick = accessCounter
            fileCache[path] = entry
            cacheLock.unlock()
            return entry
        }
        cacheLock.unlock()

        let parsed = parser()
        cacheLock.lock()
        accessCounter &+= 1
        let entry = CachedFileUsage(
            dayKey: dayKey,
            mtime: mtime,
            size: size,
            inputTokens: parsed.input,
            outputTokens: parsed.output,
            cacheTokens: parsed.cache,
            latestContext: parsed.context,
            rateLimits: parsed.rateLimits,
            accessTick: accessCounter
        )
        storeCacheLocked(path: path, entry: entry)
        cacheLock.unlock()
        return entry
    }

    private func storeCacheLocked(path: String, entry: CachedFileUsage) {
        if fileCache.count >= maxCachedFiles, fileCache[path] == nil {
            if let oldest = fileCache.min(by: { $0.value.accessTick < $1.value.accessTick }) {
                fileCache.removeValue(forKey: oldest.key)
            }
        }
        fileCache[path] = entry
    }

    private static func readRecentLines(atPath path: String, maxBytes: UInt64) -> [String]? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              let handle = FileHandle(forReadingAtPath: path) else {
            return nil
        }
        defer { try? handle.close() }

        let offset: UInt64 = size > maxBytes ? (size - maxBytes) : 0
        if offset > 0 {
            try? handle.seek(toOffset: offset)
        }
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        var slice = data
        if offset > 0, let firstNL = data.firstIndex(of: 0x0A) {
            slice = data[data.index(after: firstNL)...]
        }
        let text = String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    private static func estimateCostUSD(input: Int, output: Int, cache: Int) -> Double {
        let inCost = Double(max(0, input)) / 1_000_000.0 * 2.5
        let outCost = Double(max(0, output)) / 1_000_000.0 * 10.0
        let cacheCost = Double(max(0, cache)) / 1_000_000.0 * 0.25
        return inCost + outCost + cacheCost
    }

    private static func intVal(_ raw: Any?, fallback: Int = 0) -> Int {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String, let i = Int(s) { return i }
        return fallback
    }

    private static func optIntVal(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return Int(round(n.doubleValue)) }
        if let s = raw as? String, let d = Double(s) { return Int(round(d)) }
        return nil
    }

    private static func optDoubleVal(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String, let d = Double(s) { return d }
        return nil
    }

    private static func parseFlexibleTs(_ val: SQLiteValue?) -> TimeInterval {
        guard let val else { return 0 }
        if let i = val.int64Value, i > 0 {
            let d = Double(i)
            return d > 1e12 ? d / 1000.0 : d
        }
        if let d = val.doubleValue, d > 0 {
            return d > 1e12 ? d / 1000.0 : d
        }
        if let s = val.stringValue {
            if let num = Double(s), num > 0 {
                return num > 1e12 ? num / 1000.0 : num
            }
            if let dt = DateParsing.parse(s) {
                return dt.timeIntervalSince1970
            }
        }
        return 0
    }
}
