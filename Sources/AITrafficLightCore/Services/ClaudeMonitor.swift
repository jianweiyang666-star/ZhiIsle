import Foundation

public struct ClaudeHookEvent: Codable, Equatable, Sendable {
    public let ts: TimeInterval
    public let event: String
    public let sessionId: String
    public let cwd: String?
    public let notificationType: String?
    public let toolName: String?
    public let toolSummary: String?

    enum CodingKeys: String, CodingKey {
        case ts
        case event
        case sessionId = "session_id"
        case cwd
        case notificationType = "notification_type"
        case toolName = "tool_name"
        case toolSummary = "tool_summary"
    }
}

public final class ClaudeMonitor: @unchecked Sendable {
    private struct SessionParseCacheKey: Hashable {
        let path: String
        let mtime: TimeInterval
        let size: UInt64
    }

    private enum SessionLifecycleFacts {
        case needsInput(reason: String, stamp: TimeInterval)
        case completed(stamp: TimeInterval)
        case runningTool(fileMtime: TimeInterval, stamp: TimeInterval)
        case runningReply(fileMtime: TimeInterval, stamp: TimeInterval)
        case idle(stamp: TimeInterval)

        func resolve(now: Date) -> (status: RawConversationStatus, subtitle: String) {
            switch self {
            case .needsInput(let reason, let stamp):
                return (.needsInput(reason: reason, stamp: stamp), reason)
            case .completed(let stamp):
                return (.completed(stamp: stamp), "已完成，待查看")
            case .runningTool(let fileMtime, let stamp):
                if now.timeIntervalSince1970 - fileMtime <= 600 {
                    return (.running, "正在执行工具")
                }
                return (.idle(stamp: stamp), "")
            case .runningReply(let fileMtime, let stamp):
                if now.timeIntervalSince1970 - fileMtime <= 600 {
                    return (.running, "正在生成回复")
                }
                return (.idle(stamp: stamp), "")
            case .idle(let stamp):
                return (.idle(stamp: stamp), "")
            }
        }
    }

    private struct CachedSessionEntry {
        let facts: SessionLifecycleFacts
        let title: String?
        let effectiveMtime: TimeInterval
        var lastAccessTick: UInt64
    }

    public let claudeDirectory: URL
    public let hookEventsURL: URL
    private let tailReader: TailFileReader
    private let cacheLock = NSLock()
    private var sessionCache: [SessionParseCacheKey: CachedSessionEntry] = [:]
    private var sessionCacheTick: UInt64 = 0
    private let maxSessionCacheEntries = 64

    public init(
        claudeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true),
        hookEventsURL: URL = ClaudeHookManager.defaultHookEventsURL(),
        tailReader: TailFileReader = TailFileReader()
    ) {
        self.claudeDirectory = claudeDirectory
        self.hookEventsURL = hookEventsURL
        self.tailReader = tailReader
    }

    public func poll(now: Date = Date()) -> [ObservedConversation] {
        let hookMap = loadLatestHookEvents(now: now)
        let jsonlFiles = findRecentSessionFiles(limit: 30)

        var seenIds = Set<String>()
        var results: [ObservedConversation] = []
        results.reserveCapacity(jsonlFiles.count + hookMap.count)

        for file in jsonlFiles {
            let sessionId = file.url.deletingPathExtension().lastPathComponent
            guard seenIds.insert(sessionId).inserted else { continue }

            let fallbackProject = Self.prettyProjectName(folderName: file.projectFolderName)
            let cached = parseSessionCached(file: file, now: now)
            let effectiveMtime = cached.effectiveMtime
            let displayTitle = DateParsing.cleanTitle(cached.title, fallback: fallbackProject ?? "Claude Code 对话")

            var finalStatus = cached.status
            var finalSubtitle = cached.subtitle
            var finalUpdatedAt = Date(timeIntervalSince1970: effectiveMtime)

            if let hook = hookMap[sessionId], hook.ts >= effectiveMtime - 2.0 {
                let hookResolved = Self.statusFromHookEvent(hook, now: now)
                finalStatus = hookResolved.status
                finalSubtitle = hookResolved.subtitle
                finalUpdatedAt = Date(timeIntervalSince1970: max(effectiveMtime, hook.ts))
            }

            results.append(ObservedConversation(
                app: .claude,
                conversationId: sessionId,
                title: displayTitle,
                subtitle: finalSubtitle,
                rawStatus: finalStatus,
                updatedAt: finalUpdatedAt,
                projectName: fallbackProject
            ))
        }

        // Also include active hook sessions whose JSONL wasn't in the top 30 scan
        for (sessionId, hook) in hookMap where !seenIds.contains(sessionId) {
            let resolved = Self.statusFromHookEvent(hook, now: now)
            let project = hook.cwd.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
            results.append(ObservedConversation(
                app: .claude,
                conversationId: sessionId,
                title: project ?? "Claude Code 对话",
                subtitle: resolved.subtitle,
                rawStatus: resolved.status,
                updatedAt: Date(timeIntervalSince1970: hook.ts),
                projectName: project
            ))
        }

        return results
    }

    private struct SessionFileEntry {
        let url: URL
        let projectFolderName: String
        let mtime: TimeInterval
        let size: UInt64
    }

    private func parseSessionCached(
        file: SessionFileEntry,
        now: Date
    ) -> (status: RawConversationStatus, subtitle: String, title: String?, effectiveMtime: TimeInterval) {
        let key = SessionParseCacheKey(path: file.url.path, mtime: file.mtime, size: file.size)
        cacheLock.lock()
        if var cached = sessionCache[key] {
            sessionCacheTick &+= 1
            cached.lastAccessTick = sessionCacheTick
            sessionCache[key] = cached
            cacheLock.unlock()
            let resolved = cached.facts.resolve(now: now)
            return (resolved.status, resolved.subtitle, cached.title, cached.effectiveMtime)
        }
        cacheLock.unlock()

        let (lines, mtime) = tailReader.readTailLines(atPath: file.url.path)
        let effectiveMtime = mtime ?? file.mtime
        let extracted = Self.extractSessionFacts(lines: lines, fileMtime: effectiveMtime)
        var title = extracted.title
        if title == nil {
            let headLines = tailReader.readHeadLines(atPath: file.url.path)
            title = Self.extractTitleFromLines(headLines)
        }

        cacheLock.lock()
        sessionCacheTick &+= 1
        if sessionCache.count >= maxSessionCacheEntries, sessionCache[key] == nil,
           let victim = sessionCache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick }) {
            sessionCache.removeValue(forKey: victim.key)
        }
        sessionCache[key] = CachedSessionEntry(
            facts: extracted.facts,
            title: title,
            effectiveMtime: effectiveMtime,
            lastAccessTick: sessionCacheTick
        )
        cacheLock.unlock()

        let resolved = extracted.facts.resolve(now: now)
        return (resolved.status, resolved.subtitle, title, effectiveMtime)
    }

    private func findRecentSessionFiles(limit: Int) -> [SessionFileEntry] {
        let projectsDir = claudeDirectory.appendingPathComponent("projects", isDirectory: true)
        guard let projectFolders = try? FileManager.default.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var entries: [SessionFileEntry] = []
        for folder in projectFolders {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items where item.pathExtension == "jsonl" {
                let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let size = UInt64(max(0, values?.fileSize ?? 0))
                entries.append(SessionFileEntry(
                    url: item,
                    projectFolderName: folder.lastPathComponent,
                    mtime: mtime,
                    size: size
                ))
            }
        }

        entries.sort { $0.mtime > $1.mtime }
        return Array(entries.prefix(limit))
    }

    private func loadLatestHookEvents(now: Date) -> [String: ClaudeHookEvent] {
        let (lines, _) = tailReader.readTailLines(atPath: hookEventsURL.path, maxBytes: 131_072)
        guard !lines.isEmpty else { return [:] }
        let cutoff = now.timeIntervalSince1970 - 24 * 3600
        let decoder = JSONDecoder()
        var map: [String: ClaudeHookEvent] = [:]

        for line in lines {
            guard let data = line.data(using: .utf8),
                  let ev = try? decoder.decode(ClaudeHookEvent.self, from: data),
                  !ev.sessionId.isEmpty,
                  ev.ts >= cutoff else {
                continue
            }
            if ev.event == "Notification" {
                let nType = ev.notificationType ?? ""
                guard nType == "permission_prompt" || nType == "elicitation_dialog" else {
                    continue
                }
            }
            if let existing = map[ev.sessionId] {
                if ev.ts >= existing.ts {
                    map[ev.sessionId] = ev
                }
            } else {
                map[ev.sessionId] = ev
            }
        }
        return map
    }

    public static func statusFromHookEvent(_ hook: ClaudeHookEvent, now: Date = Date()) -> (status: RawConversationStatus, subtitle: String) {
        let age = now.timeIntervalSince1970 - hook.ts
        switch hook.event {
        case "PermissionRequest":
            let tool = hook.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let summary = hook.toolSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail: String
            if !tool.isEmpty && !summary.isEmpty {
                detail = " (\(tool): \(summary))"
            } else if !tool.isEmpty {
                detail = " (\(tool))"
            } else {
                detail = ""
            }
            let reason = "等待权限审批\(detail)"
            return (.needsInput(reason: reason, stamp: hook.ts), reason)
        case "Notification":
            let nType = hook.notificationType ?? ""
            if nType == "permission_prompt" {
                let reason = "等待权限审批"
                return (.needsInput(reason: reason, stamp: hook.ts), reason)
            }
            if nType == "elicitation_dialog" {
                let reason = "等待你选择/输入"
                return (.needsInput(reason: reason, stamp: hook.ts), reason)
            }
            return (.idle(stamp: hook.ts), "")
        case "UserPromptSubmit", "PreToolUse", "PostToolUse":
            // Guard against orphaned running hooks when Claude Code crashes or is terminated abruptly
            if age <= 600 {
                return (.running, "正在运行中")
            }
            return (.idle(stamp: hook.ts), "")
        case "Stop":
            return (.completed(stamp: hook.ts), "已完成，待查看")
        case "SessionEnd":
            return (.idle(stamp: hook.ts), "")
        default:
            return (.idle(stamp: hook.ts), "")
        }
    }

    public static func parseSessionTail(
        lines: [String],
        fileMtime: TimeInterval,
        now: Date = Date()
    ) -> (status: RawConversationStatus, subtitle: String, title: String?) {
        let extracted = extractSessionFacts(lines: lines, fileMtime: fileMtime)
        let resolved = extracted.facts.resolve(now: now)
        return (resolved.status, resolved.subtitle, extracted.title)
    }

    private static func extractSessionFacts(
        lines: [String],
        fileMtime: TimeInterval
    ) -> (facts: SessionLifecycleFacts, title: String?) {
        var title: String? = extractTitleFromLines(lines)
        var lastMeaningfulType: String?
        var lastSubtype: String?
        var lastStopReason: String?
        var lastToolNames: [String] = []
        var lastTs: TimeInterval = fileMtime

        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let type = (obj["type"] as? String) ?? ""
            let subtype = obj["subtype"] as? String

            if let ts = DateParsing.parse(obj["timestamp"] as? String)?.timeIntervalSince1970 {
                lastTs = ts
            }

            if title == nil, type == "last-prompt", let lp = obj["lastPrompt"] as? String, !lp.isEmpty {
                title = lp
            }

            if ["user", "assistant", "system"].contains(type) {
                lastMeaningfulType = type
                lastSubtype = subtype

                if type == "assistant", let msg = obj["message"] as? [String: Any] {
                    lastStopReason = msg["stop_reason"] as? String
                    var names: [String] = []
                    if let content = msg["content"] as? [[String: Any]] {
                        for item in content where (item["type"] as? String) == "tool_use" {
                            if let name = item["name"] as? String {
                                names.append(name)
                            }
                        }
                    }
                    lastToolNames = names
                } else {
                    lastStopReason = nil
                    lastToolNames = []
                }
            }
        }

        if lastMeaningfulType == "assistant" {
            if lastToolNames.contains(where: { $0 == "AskUserQuestion" || $0 == "ExitPlanMode" }) {
                let reason = lastToolNames.contains("ExitPlanMode") ? "等待你审批计划" : "等待你选择/回答"
                return (.needsInput(reason: reason, stamp: lastTs), title)
            }
            if lastStopReason == "end_turn" || lastStopReason == "stop_sequence" {
                return (.completed(stamp: lastTs), title)
            }
            if lastStopReason == "tool_use" || lastStopReason == nil {
                return (.runningTool(fileMtime: fileMtime, stamp: lastTs), title)
            }
        }

        if lastMeaningfulType == "system" && lastSubtype == "stop_hook_summary" {
            return (.completed(stamp: lastTs), title)
        }

        if lastMeaningfulType == "user" {
            return (.runningReply(fileMtime: fileMtime, stamp: lastTs), title)
        }

        return (.idle(stamp: lastTs), title)
    }

    public static func extractTitleFromLines(_ lines: [String]) -> String? {
        var customTitle: String?
        var lastPrompt: String?
        var firstUserText: String?

        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let type = (obj["type"] as? String) ?? ""
            if type == "custom-title" {
                if let t = (obj["customTitle"] as? String) ?? (obj["title"] as? String), !t.isEmpty {
                    customTitle = t
                }
            } else if type == "last-prompt" {
                if let p = obj["lastPrompt"] as? String, !p.isEmpty {
                    lastPrompt = p
                }
            } else if firstUserText == nil, type == "user", let msg = obj["message"] as? [String: Any] {
                if let text = msg["content"] as? String, !text.isEmpty {
                    firstUserText = text
                } else if let arr = msg["content"] as? [[String: Any]] {
                    for part in arr where (part["type"] as? String) == "text" {
                        if let t = part["text"] as? String, !t.isEmpty {
                            firstUserText = t
                            break
                        }
                    }
                }
            }
        }
        return customTitle ?? lastPrompt ?? firstUserText
    }

    private static func prettyProjectName(folderName: String) -> String? {
        let trimmed = folderName.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: true)
        return parts.last.map(String.init)
    }
}
