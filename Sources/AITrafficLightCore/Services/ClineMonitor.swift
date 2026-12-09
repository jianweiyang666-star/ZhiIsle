import Foundation

/// Monitors Cline (`saoudrizwan.claude-dev`) and Roo Code (`rooveterinaryinc.roo-cline`)
/// across VS Code, VS Code Insiders, and Cursor globalStorage directories.
/// Uses bounded `(path, mtime, size)` metadata caching so unchanged `ui_messages.json` and
/// `taskHistory.json` files incur zero disk reads and zero JSON parsing across 1.5s polls.
public final class ClineMonitor: @unchecked Sendable {
    public struct ExtensionRoot: Sendable {
        public let hostId: String      // "code" | "cursor" | "code-insiders"
        public let flavorName: String  // "Cline" | "Roo Code"
        public let rootURL: URL

        public init(hostId: String, flavorName: String, rootURL: URL) {
            self.hostId = hostId
            self.flavorName = flavorName
            self.rootURL = rootURL
        }
    }

    private struct CachedMessageSummary {
        let mtime: TimeInterval
        let size: UInt64
        let firstTaskText: String?
        let lastType: String
        let lastAsk: String
        let lastSay: String
        let lastPartial: Bool
        let lastMsgTs: TimeInterval?
        var lastAccessTick: UInt64
    }

    private struct CachedTitleIndex {
        let mtime: TimeInterval
        let size: UInt64
        let titles: [String: String]
    }

    public let roots: [ExtensionRoot]
    private static let maxRunningAge: TimeInterval = 15 * 60
    private static let maxCachedTasks = 64

    private let cacheLock = NSLock()
    private var messageCache: [String: CachedMessageSummary] = [:]
    private var titleIndexCache: [String: CachedTitleIndex] = [:]
    private var accessCounter: UInt64 = 0

    public static func defaultRoots() -> [ExtensionRoot] {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let hosts: [(id: String, dir: String)] = [
            ("code", "Code"),
            ("cursor", "Cursor"),
            ("code-insiders", "Code - Insiders"),
            ("windsurf", "Windsurf"),
            ("trae", "Trae"),
            ("antigravity", "Antigravity"),
            ("vscodium", "VSCodium")
        ]
        let flavors: [(extId: String, name: String)] = [
            ("saoudrizwan.claude-dev", "Cline"),
            ("rooveterinaryinc.roo-cline", "Roo Code")
        ]
        var list: [ExtensionRoot] = []
        for host in hosts {
            let gs = appSupport
                .appendingPathComponent(host.dir, isDirectory: true)
                .appendingPathComponent("User/globalStorage", isDirectory: true)
            for flavor in flavors {
                list.append(ExtensionRoot(
                    hostId: host.id,
                    flavorName: flavor.name,
                    rootURL: gs.appendingPathComponent(flavor.extId, isDirectory: true)
                ))
            }
        }
        return list
    }

    public init(roots: [ExtensionRoot] = ClineMonitor.defaultRoots()) {
        self.roots = roots
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        let cutoff = now.timeIntervalSince1970 - 48 * 3600
        var candidates: [(root: ExtensionRoot, taskId: String, uiFile: URL, mtime: TimeInterval, size: UInt64, titleIndex: [String: String])] = []

        for root in roots {
            let tasksDir = root.rootURL.appendingPathComponent("tasks", isDirectory: true)
            guard let subdirs = try? FileManager.default.contentsOfDirectory(
                at: tasksDir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            let titleIndex = loadCachedTaskHistoryTitles(rootURL: root.rootURL)

            for dir in subdirs {
                let uiFile = dir.appendingPathComponent("ui_messages.json", isDirectory: false)
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: uiFile.path),
                      let mdate = attrs[.modificationDate] as? Date else {
                    continue
                }
                let mtime = mdate.timeIntervalSince1970
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                guard mtime >= cutoff, size > 0 else { continue }
                candidates.append((root, dir.lastPathComponent, uiFile, mtime, size, titleIndex))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }

        var results: [ObservedConversation] = []
        for item in candidates.prefix(25) {
            guard let summary = loadCachedMessageSummary(at: item.uiFile, mtime: item.mtime, size: item.size) else {
                continue
            }

            guard let resolved = Self.classifySummary(
                mType: summary.lastType,
                ask: summary.lastAsk,
                say: summary.lastSay,
                partial: summary.lastPartial,
                msgTs: summary.lastMsgTs,
                fileMtime: item.mtime,
                now: now
            ) else {
                continue
            }

            let updatedAt = Date(timeIntervalSince1970: item.mtime)
            let rawTitle = item.titleIndex[item.taskId] ?? summary.firstTaskText
            let title = DateParsing.cleanTitle(rawTitle, fallback: "\(item.root.flavorName) 任务")

            let hostSuffix: String
            switch item.root.hostId {
            case "cursor": hostSuffix = " · Cursor"
            case "windsurf": hostSuffix = " · Windsurf"
            case "trae": hostSuffix = " · Trae"
            case "antigravity": hostSuffix = " · Antigravity"
            case "vscodium": hostSuffix = " · VSCodium"
            default: hostSuffix = ""
            }
            let projectName = "\(item.root.flavorName)\(hostSuffix)"
            let convId = "\(item.root.hostId):\(item.root.flavorName.lowercased().replacingOccurrences(of: " ", with: "")):\(item.taskId)"

            results.append(ObservedConversation(
                app: .cline,
                conversationId: convId,
                title: title,
                subtitle: resolved.subtitle,
                rawStatus: resolved.status,
                updatedAt: updatedAt,
                projectName: projectName
            ))
        }

        return results
    }

    private func loadCachedMessageSummary(at uiFile: URL, mtime: TimeInterval, size: UInt64) -> CachedMessageSummary? {
        let key = uiFile.path
        cacheLock.lock()
        if var existing = messageCache[key], existing.mtime == mtime, existing.size == size {
            accessCounter &+= 1
            existing.lastAccessTick = accessCounter
            messageCache[key] = existing
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        guard let data = try? Data(contentsOf: uiFile),
              let messages = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !messages.isEmpty,
              let extracted = Self.extractSummary(from: messages, mtime: mtime, size: size) else {
            return nil
        }

        cacheLock.lock()
        accessCounter &+= 1
        var stored = extracted
        stored.lastAccessTick = accessCounter
        if messageCache.count >= Self.maxCachedTasks,
           let victim = messageCache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick }) {
            messageCache.removeValue(forKey: victim.key)
        }
        messageCache[key] = stored
        cacheLock.unlock()
        return stored
    }

    private func loadCachedTaskHistoryTitles(rootURL: URL) -> [String: String] {
        let histURL = rootURL.appendingPathComponent("state/taskHistory.json", isDirectory: false)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: histURL.path),
              let mdate = attrs[.modificationDate] as? Date else {
            return [:]
        }
        let mtime = mdate.timeIntervalSince1970
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let key = histURL.path

        cacheLock.lock()
        if let cached = titleIndexCache[key], cached.mtime == mtime, cached.size == size {
            cacheLock.unlock()
            return cached.titles
        }
        cacheLock.unlock()

        guard let data = try? Data(contentsOf: histURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return [:]
        }
        var map: [String: String] = [:]
        for item in arr {
            if let id = item["id"] as? String, !id.isEmpty,
               let text = item["task"] as? String, !text.isEmpty {
                map[id] = text
            }
        }

        cacheLock.lock()
        titleIndexCache[key] = CachedTitleIndex(mtime: mtime, size: size, titles: map)
        cacheLock.unlock()
        return map
    }

    private static func extractSummary(from messages: [[String: Any]], mtime: TimeInterval, size: UInt64) -> CachedMessageSummary? {
        let ignoredSays: Set<String> = ["checkpoint_saved", "api_req_finished", "deleted_api_reqs"]
        var lastMeaningful: [String: Any]? = nil
        for msg in messages.reversed() {
            let mType = ((msg["type"] as? String) ?? "").lowercased()
            let say = ((msg["say"] as? String) ?? "").lowercased()
            if mType == "say" && ignoredSays.contains(say) {
                continue
            }
            lastMeaningful = msg
            break
        }
        guard let last = lastMeaningful else { return nil }

        let firstTaskText = messages.first(where: { ($0["say"] as? String) == "task" })?["text"] as? String
        let mType = ((last["type"] as? String) ?? "").lowercased()
        let ask = ((last["ask"] as? String) ?? "").lowercased()
        let say = ((last["say"] as? String) ?? "").lowercased()
        let partial = (last["partial"] as? Bool) == true
        let msgTsRaw = (last["ts"] as? Double) ?? (last["ts"] as? Int).map(Double.init)
        let msgTs = msgTsRaw.flatMap { ($0.isFinite && $0 > 0) ? ($0 > 1e12 ? ($0 / 1_000.0) : $0) : nil }

        return CachedMessageSummary(
            mtime: mtime,
            size: size,
            firstTaskText: firstTaskText,
            lastType: mType,
            lastAsk: ask,
            lastSay: say,
            lastPartial: partial,
            lastMsgTs: msgTs,
            lastAccessTick: 0
        )
    }

    public static func classifyUIMessages(
        _ messages: [[String: Any]],
        fileMtime: TimeInterval,
        now: Date = Date()
    ) -> (status: RawConversationStatus, subtitle: String)? {
        guard let summary = extractSummary(from: messages, mtime: fileMtime, size: 0) else { return nil }
        return classifySummary(
            mType: summary.lastType,
            ask: summary.lastAsk,
            say: summary.lastSay,
            partial: summary.lastPartial,
            msgTs: summary.lastMsgTs,
            fileMtime: fileMtime,
            now: now
        )
    }

    private static func classifySummary(
        mType: String,
        ask: String,
        say: String,
        partial: Bool,
        msgTs: TimeInterval?,
        fileMtime: TimeInterval,
        now: Date
    ) -> (status: RawConversationStatus, subtitle: String)? {
        let age = now.timeIntervalSince1970 - fileMtime
        let stamp = max(msgTs ?? fileMtime, fileMtime)

        // 1. Streaming partial message -> YELLOW
        if partial, age <= maxRunningAge {
            return (.running, "正在执行任务")
        }

        // 2. Completion states -> GREEN
        if (mType == "ask" && (ask == "completion_result" || ask == "resume_completed_task"))
            || (mType == "say" && say == "completion_result") {
            if age < 2.0 {
                return (.running, "正在收尾")
            }
            return (.completed(stamp: stamp), "已完成，待查看")
        }

        // 3. Explicit human-in-the-loop ask states -> RED
        if mType == "ask" {
            switch ask {
            case "tool":
                return (.needsInput(reason: "等待你审批工具操作", stamp: stamp), "等待你审批工具操作")
            case "command", "command_output":
                return (.needsInput(reason: "等待你审批命令执行", stamp: stamp), "等待你审批命令执行")
            case "followup":
                return (.needsInput(reason: "等待你回答问题", stamp: stamp), "等待你回答问题")
            case "plan_mode_respond":
                return (.needsInput(reason: "等待你确认计划", stamp: stamp), "等待你确认计划")
            case "use_mcp_server":
                return (.needsInput(reason: "等待你审批 MCP 调用", stamp: stamp), "等待你审批 MCP 调用")
            case "browser_action_launch":
                return (.needsInput(reason: "等待你审批浏览器操作", stamp: stamp), "等待你审批浏览器操作")
            case "api_req_failed", "mistake_limit_reached", "auto_approval_max_req_reached":
                return (.needsInput(reason: "执行中断，等你处理", stamp: stamp), "执行中断，等你处理")
            case "resume_task":
                return (.idle(stamp: stamp), "")
            default:
                if !ask.isEmpty {
                    return (.needsInput(reason: "等待你确认操作", stamp: stamp), "等待你确认操作")
                }
            }
        }

        // 4. Active execution say states -> YELLOW
        if mType == "say", age <= maxRunningAge {
            return (.running, "正在执行任务")
        }

        return (.idle(stamp: stamp), "")
    }
}
