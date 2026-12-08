import CryptoKit
import Foundation

public enum PushChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case bark
    case dingtalk
    case feishu
    case wecom
    case activitysmith
    case pushward
    case ntfy
    case webhook

    public var id: String { rawValue }

    public var isLiveActivityChannel: Bool {
        self == .activitysmith || self == .pushward
    }

    public var displayName: String {
        switch self {
        case .bark: return "Bark"
        case .dingtalk: return "钉钉机器人"
        case .feishu: return "飞书机器人"
        case .wecom: return "企业微信"
        case .activitysmith: return "ActivitySmith 岛"
        case .pushward: return "PushWard 岛"
        case .ntfy: return "ntfy"
        case .webhook: return "Webhook"
        }
    }

    public var shortName: String {
        switch self {
        case .bark: return "Bark"
        case .dingtalk: return "钉钉"
        case .feishu: return "飞书"
        case .wecom: return "企微"
        case .activitysmith: return "iPhone岛"
        case .pushward: return "PushWard"
        case .ntfy: return "ntfy"
        case .webhook: return "Webhook"
        }
    }

    public var urlPlaceholder: String {
        switch self {
        case .bark: return "https://api.day.app/你的Key/"
        case .dingtalk: return "https://oapi.dingtalk.com/robot/send?access_token=..."
        case .feishu: return "https://open.feishu.cn/open-apis/bot/v2/hook/..."
        case .wecom: return "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=..."
        case .activitysmith: return "粘贴 ActivitySmith API Key (ask_...)"
        case .pushward: return "粘贴 PushWard Integration Key (hlk_...)"
        case .ntfy: return "https://ntfy.sh/你的专属主题名"
        case .webhook: return "https://your-server.com/webhook"
        }
    }

    public var supportsSecret: Bool {
        self == .dingtalk || self == .feishu
    }

    public var channelHint: String {
        switch self {
        case .bark:
            return "iPhone / Apple Watch 推荐：安装免费开源 Bark App，复制 GET 推送链接粘贴即可"
        case .dingtalk:
            return "全品牌手机/手表通用：电脑端钉钉群设置 → 机器人 → 自定义（关键词填「灵动岛」或大写「AI」）"
        case .feishu:
            return "全品牌手机/手表通用：建飞书群 → 添加自定义机器人 → 复制 Webhook 地址"
        case .wecom:
            return "微信/全品牌手表通用：企业微信群 → 添加群机器人 → 复制 Webhook 地址"
        case .activitysmith:
            return "iPhone 顶部真·灵动岛同步：粘贴 Dashboard 的 API Key（ask_...），电脑红黄绿数字实时上岛"
        case .pushward:
            return "iPhone 顶部真·灵动岛同步（永久免费 250 次/月）：粘贴 PushWard 的 Integration Key（hlk_...）"
        case .ntfy:
            return "安卓/iOS 免注册通用：手机装 ntfy App 订阅同一个主题名即可接收震动通知"
        case .webhook:
            return "通用 JSON POST：将任务状态、应用名、标题与时间戳推送到你的自定义接口"
        }
    }
}

public struct PushChannelEntry: Codable, Equatable, Sendable {
    public var endpointURL: String
    public var secret: String
    public var enabled: Bool

    public init(endpointURL: String = "", secret: String = "", enabled: Bool = true) {
        self.endpointURL = endpointURL
        self.secret = secret
        self.enabled = enabled
    }
}

public struct RemotePushConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var channel: PushChannel
    public var endpointURL: String
    public var secret: String
    /// Per-channel saved URL, secret, and independent enable switch (e.g. Bark on/off, DingTalk on/off independently).
    public var channelConfigs: [String: PushChannelEntry]
    public var notifyRed: Bool
    public var notifyGreen: Bool
    public var onlyWhenIdle: Bool
    public var idleThresholdSeconds: Int
    /// Delay (seconds) a Red/Green alert must remain unhandled before pushing (0 = immediate).
    public var pendingDelaySeconds: Int
    /// Minimum task run duration (seconds) required before a Green completion alert pushes (0 = no minimum).
    public var minDurationForGreenSeconds: Int

    public init(
        enabled: Bool = false,
        channel: PushChannel = .bark,
        endpointURL: String = "",
        secret: String = "",
        channelConfigs: [String: PushChannelEntry] = [:],
        notifyRed: Bool = true,
        notifyGreen: Bool = true,
        onlyWhenIdle: Bool = false,
        idleThresholdSeconds: Int = 60,
        pendingDelaySeconds: Int = 0,
        minDurationForGreenSeconds: Int = 0
    ) {
        self.enabled = enabled
        self.channel = channel
        self.endpointURL = endpointURL
        self.secret = secret
        var merged = channelConfigs
        let trimmedPrimary = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrimary.isEmpty && merged[channel.rawValue] == nil {
            merged[channel.rawValue] = PushChannelEntry(endpointURL: trimmedPrimary, secret: secret, enabled: true)
        }
        self.channelConfigs = merged
        self.notifyRed = notifyRed
        self.notifyGreen = notifyGreen
        self.onlyWhenIdle = onlyWhenIdle
        self.idleThresholdSeconds = idleThresholdSeconds
        self.pendingDelaySeconds = max(0, pendingDelaySeconds)
        self.minDurationForGreenSeconds = max(0, minDurationForGreenSeconds)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case channel
        case endpointURL
        case secret
        case channelConfigs
        case notifyRed
        case notifyGreen
        case onlyWhenIdle
        case idleThresholdSeconds
        case pendingDelaySeconds
        case minDurationForGreenSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let channel = try c.decodeIfPresent(PushChannel.self, forKey: .channel) ?? .bark
        let endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL) ?? ""
        let secret = try c.decodeIfPresent(String.self, forKey: .secret) ?? ""
        var configs = try c.decodeIfPresent([String: PushChannelEntry].self, forKey: .channelConfigs) ?? [:]
        let trimmedPrimary = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrimary.isEmpty && configs[channel.rawValue] == nil {
            configs[channel.rawValue] = PushChannelEntry(endpointURL: trimmedPrimary, secret: secret, enabled: true)
        }
        self.enabled = enabled
        self.channel = channel
        self.endpointURL = configs[channel.rawValue]?.endpointURL ?? endpointURL
        self.secret = configs[channel.rawValue]?.secret ?? secret
        self.channelConfigs = configs
        self.notifyRed = try c.decodeIfPresent(Bool.self, forKey: .notifyRed) ?? true
        self.notifyGreen = try c.decodeIfPresent(Bool.self, forKey: .notifyGreen) ?? true
        self.onlyWhenIdle = try c.decodeIfPresent(Bool.self, forKey: .onlyWhenIdle) ?? false
        self.idleThresholdSeconds = try c.decodeIfPresent(Int.self, forKey: .idleThresholdSeconds) ?? 60
        self.pendingDelaySeconds = max(0, try c.decodeIfPresent(Int.self, forKey: .pendingDelaySeconds) ?? 0)
        self.minDurationForGreenSeconds = max(0, try c.decodeIfPresent(Int.self, forKey: .minDurationForGreenSeconds) ?? 0)
    }

    public func entry(for ch: PushChannel) -> PushChannelEntry {
        if let existing = channelConfigs[ch.rawValue] {
            return existing
        }
        if ch == channel && !endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return PushChannelEntry(endpointURL: endpointURL, secret: secret, enabled: true)
        }
        return PushChannelEntry(endpointURL: "", secret: "", enabled: false)
    }

    public mutating func setEntry(_ entry: PushChannelEntry, for ch: PushChannel) {
        channelConfigs[ch.rawValue] = entry
        if ch == channel {
            endpointURL = entry.endpointURL
            secret = entry.secret
        }
    }

    public mutating func selectChannel(_ ch: PushChannel) {
        channel = ch
        let current = entry(for: ch)
        endpointURL = current.endpointURL
        secret = current.secret
    }

    public var activeTargets: [(channel: PushChannel, entry: PushChannelEntry)] {
        var out: [(PushChannel, PushChannelEntry)] = []
        for ch in PushChannel.allCases {
            if let e = channelConfigs[ch.rawValue],
               e.enabled,
               !e.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append((ch, e))
            }
        }
        if out.isEmpty && channelConfigs.isEmpty {
            let trimmed = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                out.append((channel, PushChannelEntry(endpointURL: trimmed, secret: secret, enabled: true)))
            }
        }
        return out
    }

    public func isChannelReady(_ ch: PushChannel) -> Bool {
        let e = entry(for: ch)
        return e.enabled && !e.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var activeAlertTargets: [(channel: PushChannel, entry: PushChannelEntry)] {
        activeTargets.filter { !$0.channel.isLiveActivityChannel }
    }

    public var activeLiveActivityTargets: [(channel: PushChannel, entry: PushChannelEntry)] {
        activeTargets.filter { $0.channel.isLiveActivityChannel }
    }

    public var hasAnyEnabledTarget: Bool {
        !activeTargets.isEmpty
    }

    public var isConfigured: Bool {
        hasAnyEnabledTarget || !endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct PushMessage: Equatable, Sendable {
    public let event: String // "needs_input" | "completed" | "test"
    public let app: String
    public let appLabel: String
    public let title: String
    public let subtitle: String
    public let projectName: String?
    public let isUrgent: Bool
    public let timestamp: TimeInterval

    public init(
        event: String,
        app: String,
        appLabel: String,
        title: String,
        subtitle: String,
        projectName: String? = nil,
        isUrgent: Bool,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.event = event
        self.app = app
        self.appLabel = appLabel
        self.title = title
        self.subtitle = subtitle
        self.projectName = projectName
        self.isUrgent = isUrgent
        self.timestamp = timestamp
    }

    public var headline: String {
        switch event {
        case "needs_input": return "🔴 待审批 · \(appLabel)"
        case "completed": return "🟢 已完成 · \(appLabel)"
        default: return "🧪 测试推送 · 小智灵动岛"
        }
    }

    public var plainBody: String {
        var lines: [String] = []
        if !title.isEmpty { lines.append(title) }
        if !subtitle.isEmpty && subtitle != title { lines.append(subtitle) }
        if let projectName, !projectName.isEmpty { lines.append("项目：\(projectName)") }
        return lines.joined(separator: "\n")
    }

    public var fullText: String {
        "\(headline)\n\(plainBody)\n（来自小智灵动岛）"
    }
}

public struct PreparedPushRequest: Equatable, Sendable {
    public let method: String
    public let url: URL
    public let headers: [String: String]
    public let body: Data

    public init(method: String = "POST", url: URL, headers: [String: String], body: Data) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public enum LiveActivityAction: String, Equatable, Sendable {
    case upsert
    case end
}

public struct LiveIslandSnapshot: Equatable, Sendable {
    public let redCount: Int
    public let yellowCount: Int
    public let greenCount: Int
    public let mood: String // "idle" | "working" | "done" | "attention"
    public let leadAppLabel: String
    public let leadTitle: String
    public let leadSubtitle: String

    public init(
        redCount: Int,
        yellowCount: Int,
        greenCount: Int,
        leadAppLabel: String = "",
        leadTitle: String = "",
        leadSubtitle: String = ""
    ) {
        self.redCount = max(0, redCount)
        self.yellowCount = max(0, yellowCount)
        self.greenCount = max(0, greenCount)
        if self.redCount > 0 {
            self.mood = "attention"
        } else if self.greenCount > 0 {
            self.mood = "done"
        } else if self.yellowCount > 0 {
            self.mood = "working"
        } else {
            self.mood = "idle"
        }
        self.leadAppLabel = leadAppLabel
        self.leadTitle = leadTitle
        self.leadSubtitle = leadSubtitle
    }

    public var totalCount: Int { redCount + yellowCount + greenCount }
    public var trafficValue: String { "🔴\(redCount) 🟡\(yellowCount) 🟢\(greenCount)" }
    public var countSignature: String { "\(mood)|\(redCount)|\(yellowCount)|\(greenCount)" }
    public var fullSignature: String { "\(countSignature)|\(leadAppLabel)|\(leadTitle)" }

    public static func from(tasks: [TaskItem]) -> LiveIslandSnapshot {
        let reds = tasks.filter { $0.state == .red }
        let yellows = tasks.filter { $0.state == .yellow }
        let greens = tasks.filter { $0.state == .green }
        let lead = reds.first ?? greens.first ?? yellows.first
        let cleanTitle = (lead?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clippedTitle = cleanTitle.count > 26 ? String(cleanTitle.prefix(25)) + "…" : cleanTitle
        return LiveIslandSnapshot(
            redCount: reds.count,
            yellowCount: yellows.count,
            greenCount: greens.count,
            leadAppLabel: lead?.app.displayName ?? "",
            leadTitle: clippedTitle,
            leadSubtitle: (lead?.subtitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

public enum PushSendResult: Equatable, Sendable {
    case success(String)
    case failure(String)
}

public final class RemotePushNotifier: @unchecked Sendable {
    private struct PendingAlertState {
        let state: TaskLightState
        let stamp: TimeInterval
        let firstSeenAt: TimeInterval
        let runDurationAtEntry: TimeInterval
    }

    private struct RunTrackState {
        let startedAt: TimeInterval
        var lastSeenAt: TimeInterval
    }

    private struct LiveChannelTrack {
        var isLiveActive: Bool = false
        var lastFullSignature: String = ""
        var lastCountSignature: String = ""
        var lastMood: String = "idle"
        var lastSentAt: TimeInterval = 0
        var idleSince: TimeInterval? = nil
        var lastAPIKey: String = ""
        var pushWardCreated: Bool = false
    }

    public static let defaultLiveStreamKey = "ai-notch-island"

    private let lock = NSLock()
    private var didSeedInitial = false
    private var pushedSignatures: [String: (state: TaskLightState, stamp: TimeInterval)] = [:]
    private var runningStartedAt: [String: RunTrackState] = [:]
    private var pendingAlerts: [String: PendingAlertState] = [:]
    private var liveTracks: [PushChannel: LiveChannelTrack] = [:]
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 6.0
            cfg.timeoutIntervalForResource = 8.0
            self.session = URLSession(configuration: cfg)
        }
    }

    /// Resets deduplication seed (e.g. when user toggles push on/off).
    public func resetTracking() {
        lock.lock()
        didSeedInitial = false
        pushedSignatures.removeAll()
        runningStartedAt.removeAll()
        pendingAlerts.removeAll()
        lock.unlock()
    }

    private static func formatMinutes(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int(floor(seconds / 60.0)))
        return "\(mins) 分钟"
    }

    /// Returns only newly transitioned Red/Green tasks that pass delay, long-task, and idle rules.
    public func extractMessagesToPush(
        tasks: [TaskItem],
        config: RemotePushConfig,
        systemIdleSeconds: TimeInterval,
        now: Date = Date()
    ) -> [PushMessage] {
        lock.lock()
        defer { lock.unlock() }

        let nowSec = now.timeIntervalSince1970
        let currentKeys = Set(tasks.map(\.uniqueKey))
        // Keep signatures only for active/recent tasks so maps stay tiny
        if pushedSignatures.count > 200 {
            pushedSignatures = pushedSignatures.filter { currentKeys.contains($0.key) }
        }
        pendingAlerts = pendingAlerts.filter { currentKeys.contains($0.key) }
        // Keep runningStartedAt for a 90s grace window so brief 1-poll monitor flickers never reset 5-min run duration
        runningStartedAt = runningStartedAt.filter { currentKeys.contains($0.key) || (nowSec - $0.value.lastSeenAt <= 90) }
        if runningStartedAt.count > 200 {
            runningStartedAt = runningStartedAt.filter { currentKeys.contains($0.key) }
        }

        if !didSeedInitial {
            didSeedInitial = true
            for task in tasks {
                if task.state == .yellow {
                    runningStartedAt[task.uniqueKey] = RunTrackState(startedAt: nowSec, lastSeenAt: nowSec)
                } else if task.state == .red || task.state == .green {
                    pushedSignatures[task.uniqueKey] = (task.state, task.stateTimestamp)
                }
            }
            return []
        }

        guard config.enabled && !config.activeAlertTargets.isEmpty else {
            // Still track running start & alert signatures so enabling push doesn't flood historical tasks
            for task in tasks {
                if task.state == .yellow {
                    if var existing = runningStartedAt[task.uniqueKey] {
                        existing.lastSeenAt = nowSec
                        runningStartedAt[task.uniqueKey] = existing
                    } else {
                        runningStartedAt[task.uniqueKey] = RunTrackState(startedAt: nowSec, lastSeenAt: nowSec)
                    }
                    pendingAlerts.removeValue(forKey: task.uniqueKey)
                } else if task.state == .red || task.state == .green {
                    pushedSignatures[task.uniqueKey] = (task.state, task.stateTimestamp)
                    pendingAlerts.removeValue(forKey: task.uniqueKey)
                    if task.state == .green {
                        runningStartedAt.removeValue(forKey: task.uniqueKey)
                    }
                }
            }
            return []
        }

        var toPush: [PushMessage] = []
        let idleGatePassed = !config.onlyWhenIdle || systemIdleSeconds >= Double(max(5, config.idleThresholdSeconds))
        let delayThreshold = Double(max(0, config.pendingDelaySeconds))
        let minGreenDuration = Double(max(0, config.minDurationForGreenSeconds))

        for task in tasks {
            if task.state == .yellow {
                // Task is actively running (or resumed after user handled red approval)
                pendingAlerts.removeValue(forKey: task.uniqueKey)
                if var existing = runningStartedAt[task.uniqueKey] {
                    existing.lastSeenAt = nowSec
                    runningStartedAt[task.uniqueKey] = existing
                } else {
                    runningStartedAt[task.uniqueKey] = RunTrackState(startedAt: nowSec, lastSeenAt: nowSec)
                }
                continue
            }

            guard task.state == .red || task.state == .green else { continue }
            let prev = pushedSignatures[task.uniqueKey]
            let isNewEvent = (prev == nil)
                || (prev!.state != task.state)
                || (task.stateTimestamp > prev!.stamp + 2.0)

            guard isNewEvent else { continue }

            let wantsEvent = (task.state == .red && config.notifyRed) || (task.state == .green && config.notifyGreen)
            if !wantsEvent {
                pushedSignatures[task.uniqueKey] = (task.state, task.stateTimestamp)
                pendingAlerts.removeValue(forKey: task.uniqueKey)
                if task.state == .green {
                    runningStartedAt.removeValue(forKey: task.uniqueKey)
                }
                continue
            }

            // Record first time this specific (state, stamp) alert appeared
            let entry: PendingAlertState
            if let existing = pendingAlerts[task.uniqueKey],
               existing.state == task.state,
               task.stateTimestamp <= existing.stamp + 2.0 {
                entry = existing
                if task.state == .red, var runState = runningStartedAt[task.uniqueKey] {
                    runState.lastSeenAt = nowSec
                    runningStartedAt[task.uniqueKey] = runState
                }
            } else {
                let runDur: TimeInterval
                if let runState = runningStartedAt[task.uniqueKey] {
                    runDur = max(0, nowSec - runState.startedAt)
                } else {
                    runDur = 0
                }
                if task.state == .green {
                    runningStartedAt.removeValue(forKey: task.uniqueKey)
                }
                let created = PendingAlertState(
                    state: task.state,
                    stamp: task.stateTimestamp,
                    firstSeenAt: nowSec,
                    runDurationAtEntry: runDur
                )
                pendingAlerts[task.uniqueKey] = created
                entry = created
            }

            // Gate 1: Long-task filter for completed (green) notifications
            if task.state == .green && minGreenDuration > 0 && entry.runDurationAtEntry < minGreenDuration {
                pushedSignatures[task.uniqueKey] = (task.state, task.stateTimestamp)
                pendingAlerts.removeValue(forKey: task.uniqueKey)
                continue
            }

            // Gate 2: Unhandled pending delay (wait until alert stays unhandled >= pendingDelaySeconds)
            let elapsedPending = max(0, nowSec - entry.firstSeenAt)
            if delayThreshold > 0 && elapsedPending < delayThreshold {
                continue
            }

            // Gate 3: Optional desk-idle filter
            guard idleGatePassed else {
                if delayThreshold > 0 {
                    // Keep waiting while pending-delay mode is active: if user steps away later without handling, still notify
                    continue
                }
                pushedSignatures[task.uniqueKey] = (task.state, task.stateTimestamp)
                pendingAlerts.removeValue(forKey: task.uniqueKey)
                continue
            }

            pushedSignatures[task.uniqueKey] = (task.state, task.stateTimestamp)
            pendingAlerts.removeValue(forKey: task.uniqueKey)

            var subtitleParts: [String] = []
            if !task.subtitle.isEmpty {
                subtitleParts.append(task.subtitle)
            }
            if task.state == .green && entry.runDurationAtEntry >= 60 {
                subtitleParts.append("耗时 \(Self.formatMinutes(entry.runDurationAtEntry))")
            }
            if elapsedPending >= 60 {
                subtitleParts.append("已挂起 \(Self.formatMinutes(elapsedPending))未处理")
            }

            toPush.append(PushMessage(
                event: task.state == .red ? "needs_input" : "completed",
                app: task.app.rawValue,
                appLabel: task.app.displayName,
                title: task.title,
                subtitle: subtitleParts.joined(separator: " · "),
                projectName: task.projectName,
                isUrgent: task.state == .red,
                timestamp: task.stateTimestamp
            ))
        }

        return toPush
    }

    public static func normalizeBarkURL(_ rawURL: String) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty else {
            return nil
        }

        let parts = components.path.split(separator: "/").map(String.init)
        if host.lowercased() == "api.day.app", let firstKey = parts.first, !firstKey.isEmpty {
            components.path = "/\(firstKey)"
            components.query = nil
            components.fragment = nil
            return components.url
        }

        // For self-hosted Bark servers where user copied sample path like /KEY/这里改成你自己的推送内容
        if parts.count >= 2, parts[1].contains("推送") || parts[1].contains("内容") || parts[1].lowercased() == "push" && parts.count > 2 {
            components.path = "/\(parts[0])"
        } else if !parts.isEmpty {
            components.path = "/" + parts.joined(separator: "/")
        }
        return components.url
    }

    public static func prepareRequest(
        config: RemotePushConfig,
        message: PushMessage,
        now: Date = Date()
    ) -> Result<PreparedPushRequest, Error> {
        let raw = config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return .failure(NSError(domain: "RemotePush", code: 1, userInfo: [NSLocalizedDescriptionKey: config.channel.isLiveActivityChannel ? "请先粘贴 API Key" : "请先填写推送链接"]))
        }

        if config.channel.isLiveActivityChannel {
            let snap = LiveIslandSnapshot(
                redCount: message.event == "needs_input" ? 1 : 0,
                yellowCount: message.event == "test" ? 1 : 0,
                greenCount: message.event == "completed" ? 1 : 0,
                leadAppLabel: message.appLabel,
                leadTitle: message.title,
                leadSubtitle: message.subtitle
            )
            return prepareLiveActivityRequest(
                channel: config.channel,
                rawKey: raw,
                snapshot: snap,
                action: .upsert,
                sound: "chime"
            )
        }

        guard let baseURL = (config.channel == .bark ? normalizeBarkURL(raw) : URL(string: raw)),
              let scheme = baseURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              baseURL.host != nil else {
            return .failure(NSError(domain: "RemotePush", code: 2, userInfo: [NSLocalizedDescriptionKey: "推送链接格式无效，需要以 http:// 或 https:// 开头"]))
        }

        let secret = config.secret.trimmingCharacters(in: .whitespacesAndNewlines)

        switch config.channel {
        case .bark:
            let payload: [String: Any] = [
                "title": message.headline,
                "body": message.plainBody,
                "group": "XiaoZhiNotchIsland",
                "level": message.isUrgent ? "timeSensitive" : "active"
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return .failure(NSError(domain: "RemotePush", code: 3, userInfo: [NSLocalizedDescriptionKey: "构建 Bark 请求失败"]))
            }
            return .success(PreparedPushRequest(
                url: baseURL,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: body
            ))

        case .dingtalk:
            var targetURL = baseURL
            if !secret.isEmpty {
                let tsMs = String(Int64(now.timeIntervalSince1970 * 1000.0))
                let sign = dingTalkSign(timestampMs: tsMs, secret: secret)
                if var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) {
                    var items = comps.queryItems ?? []
                    items.removeAll { $0.name == "timestamp" || $0.name == "sign" }
                    items.append(URLQueryItem(name: "timestamp", value: tsMs))
                    items.append(URLQueryItem(name: "sign", value: sign))
                    comps.queryItems = items
                    if let signedURL = comps.url {
                        targetURL = signedURL
                    }
                }
            }
            let payload: [String: Any] = [
                "msgtype": "text",
                "text": ["content": message.fullText]
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return .failure(NSError(domain: "RemotePush", code: 3, userInfo: [NSLocalizedDescriptionKey: "构建钉钉请求失败"]))
            }
            return .success(PreparedPushRequest(
                url: targetURL,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: body
            ))

        case .feishu:
            var payload: [String: Any] = [
                "msg_type": "text",
                "content": ["text": message.fullText]
            ]
            if !secret.isEmpty {
                let tsSec = String(Int64(now.timeIntervalSince1970))
                payload["timestamp"] = tsSec
                payload["sign"] = feishuSign(timestampSec: tsSec, secret: secret)
            }
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return .failure(NSError(domain: "RemotePush", code: 3, userInfo: [NSLocalizedDescriptionKey: "构建飞书请求失败"]))
            }
            return .success(PreparedPushRequest(
                url: baseURL,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: body
            ))

        case .wecom:
            let payload: [String: Any] = [
                "msgtype": "text",
                "text": ["content": message.fullText]
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return .failure(NSError(domain: "RemotePush", code: 3, userInfo: [NSLocalizedDescriptionKey: "构建企业微信请求失败"]))
            }
            return .success(PreparedPushRequest(
                url: baseURL,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: body
            ))

        case .ntfy:
            let asciiTitle = message.isUrgent ? "XiaoZhiNotchIsland - Approval Needed" : "XiaoZhiNotchIsland - Task Update"
            let headers: [String: String] = [
                "Content-Type": "text/plain; charset=utf-8",
                "Title": asciiTitle,
                "Priority": message.isUrgent ? "high" : "default",
                "Tags": message.isUrgent ? "rotating_light" : "white_check_mark"
            ]
            return .success(PreparedPushRequest(
                url: baseURL,
                headers: headers,
                body: Data(message.fullText.utf8)
            ))

        case .activitysmith, .pushward:
            return .failure(NSError(domain: "RemotePush", code: 17, userInfo: [NSLocalizedDescriptionKey: "请使用 Live Activity 接口"]))

        case .webhook:
            let payload: [String: Any] = [
                "source": "XiaoZhiNotchIsland",
                "event": message.event,
                "app": message.app,
                "appLabel": message.appLabel,
                "title": message.title,
                "subtitle": message.subtitle,
                "projectName": message.projectName ?? "",
                "message": message.fullText,
                "timestamp": Int64(message.timestamp)
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return .failure(NSError(domain: "RemotePush", code: 3, userInfo: [NSLocalizedDescriptionKey: "构建 Webhook 请求失败"]))
            }
            return .success(PreparedPushRequest(
                url: baseURL,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: body
            ))
        }
    }

    public static func dingTalkSign(timestampMs: String, secret: String) -> String {
        let stringToSign = "\(timestampMs)\n\(secret)"
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key)
        return Data(mac).base64EncodedString()
    }

    public static func feishuSign(timestampSec: String, secret: String) -> String {
        let stringToSign = "\(timestampSec)\n\(secret)"
        let key = SymmetricKey(data: Data(stringToSign.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(), using: key)
        return Data(mac).base64EncodedString()
    }

    public func send(
        config: RemotePushConfig,
        message: PushMessage,
        completion: (@Sendable (PushSendResult) -> Void)? = nil
    ) {
        switch Self.prepareRequest(config: config, message: message) {
        case .failure(let err):
            completion?(.failure(err.localizedDescription))
            return
        case .success(let prepared):
            var req = URLRequest(url: prepared.url)
            req.httpMethod = prepared.method
            req.httpBody = prepared.body
            for (k, v) in prepared.headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            let task = session.dataTask(with: req) { data, response, error in
                if let error {
                    completion?(.failure("网络错误：\(error.localizedDescription)"))
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    completion?(.failure("未收到有效 HTTP 响应"))
                    return
                }
                guard (200...299).contains(http.statusCode) else {
                    completion?(.failure("推送失败 (HTTP \(http.statusCode))"))
                    return
                }
                if let data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let errcode = obj["errcode"] as? Int, errcode != 0 {
                        let errmsg = (obj["errmsg"] as? String) ?? "errcode \(errcode)"
                        completion?(.failure("接口拒绝：\(errmsg)"))
                        return
                    }
                    if let code = obj["code"] as? Int, code != 0 && code != 200 {
                        let msg = (obj["message"] as? String) ?? (obj["msg"] as? String) ?? "code \(code)"
                        completion?(.failure("接口拒绝：\(msg)"))
                        return
                    }
                }
                completion?(.success("推送成功，请查看手机/手表！"))
            }
            task.resume()
        }
    }

    /// Fans out a discrete alert message to every enabled non-Live-Activity channel (Bark / DingTalk / Feishu / WeCom / ntfy / Webhook).
    public func sendAll(
        config: RemotePushConfig,
        message: PushMessage
    ) {
        for target in config.activeAlertTargets {
            let single = RemotePushConfig(
                enabled: true,
                channel: target.channel,
                endpointURL: target.entry.endpointURL,
                secret: target.entry.secret
            )
            send(config: single, message: message)
        }
    }

    // MARK: - iPhone Dynamic Island Real-Time Sync (ActivitySmith & PushWard)

    public static func normalizeAPIKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("bearer ") {
            s = String(s.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    public static func prepareLiveActivityRequest(
        channel: PushChannel,
        rawKey: String,
        snapshot: LiveIslandSnapshot,
        action: LiveActivityAction,
        sound: String? = nil,
        streamKey: String = defaultLiveStreamKey
    ) -> Result<PreparedPushRequest, Error> {
        let key = normalizeAPIKey(rawKey)
        guard !key.isEmpty else {
            return .failure(NSError(domain: "RemotePush", code: 11, userInfo: [NSLocalizedDescriptionKey: "请先粘贴 \(channel.shortName) API Key"]))
        }
        if key.lowercased().hasPrefix("http://") || key.lowercased().hasPrefix("https://") {
            let expected = channel == .activitysmith ? "ask_..." : "hlk_..."
            return .failure(NSError(domain: "RemotePush", code: 12, userInfo: [NSLocalizedDescriptionKey: "这里请粘贴 API Key（以 \(expected) 开头），不要填网址"]))
        }

        let (colorName, hexColor, sfSymbol, badgeTitle, progressVal): (String, String, String, String, Double) = {
            switch snapshot.mood {
            case "attention":
                return ("red", "#FF4D57", "exclamationmark.triangle.fill", "待审批", 1.0)
            case "done":
                return ("green", "#38DE8F", "checkmark.circle.fill", "已完成", 1.0)
            case "working":
                return ("yellow", "#FCC23D", "sparkles", "进行中", 0.65)
            default:
                return ("green", "#38DE8F", "checkmark.circle.fill", "空闲", 1.0)
            }
        }()

        let titleText = snapshot.leadAppLabel.isEmpty ? "小智灵动岛" : "小智灵动岛 · \(snapshot.leadAppLabel)"
        let subtitleText: String = {
            if !snapshot.leadTitle.isEmpty {
                return snapshot.leadTitle
            }
            if !snapshot.leadSubtitle.isEmpty {
                return snapshot.leadSubtitle
            }
            return action == .end ? "全部任务已处理" : "桌面实时同步中"
        }()

        switch channel {
        case .activitysmith:
            guard let url = URL(string: "https://activitysmith.com/api/live-activity/stream/\(streamKey)") else {
                return .failure(NSError(domain: "RemotePush", code: 13, userInfo: [NSLocalizedDescriptionKey: "无效的 ActivitySmith 流地址"]))
            }
            var contentState: [String: Any] = [
                "title": action == .end ? "小智灵动岛" : titleText,
                "subtitle": action == .end ? "全部任务已处理" : subtitleText,
                "type": "value",
                "value": snapshot.trafficValue,
                "color": colorName,
                "icon": ["symbol": sfSymbol, "color": colorName],
                "badge": ["title": badgeTitle, "color": action == .end ? "gray" : colorName]
            ]
            if action == .end {
                contentState["auto_dismiss_minutes"] = 0
            }
            var payload: [String: Any] = ["content_state": contentState]
            if let sound, !sound.isEmpty {
                payload["sound"] = sound
            }
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return .failure(NSError(domain: "RemotePush", code: 14, userInfo: [NSLocalizedDescriptionKey: "构建 ActivitySmith 请求失败"]))
            }
            return .success(PreparedPushRequest(
                method: action == .end ? "DELETE" : "PUT",
                url: url,
                headers: [
                    "Authorization": "Bearer \(key)",
                    "Content-Type": "application/json; charset=utf-8"
                ],
                body: body
            ))

        case .pushward:
            guard let url = URL(string: "https://api.pushward.app/activities/\(streamKey)") else {
                return .failure(NSError(domain: "RemotePush", code: 15, userInfo: [NSLocalizedDescriptionKey: "无效的 PushWard 活动地址"]))
            }
            var content: [String: Any] = [
                "template": "generic",
                "state": "\(snapshot.trafficValue) · \(badgeTitle)",
                "subtitle": action == .end ? "全部任务已处理" : (snapshot.leadAppLabel.isEmpty ? subtitleText : "\(snapshot.leadAppLabel) · \(subtitleText)"),
                "progress": progressVal,
                "icon": sfSymbol,
                "accent_color": hexColor
            ]
            if action == .end {
                content["live_progress"] = false
            }
            let payload: [String: Any] = [
                "state": action == .end ? "ended" : "ongoing",
                "content": content
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                return .failure(NSError(domain: "RemotePush", code: 16, userInfo: [NSLocalizedDescriptionKey: "构建 PushWard 请求失败"]))
            }
            return .success(PreparedPushRequest(
                method: "PATCH",
                url: url,
                headers: [
                    "Authorization": "Bearer \(key)",
                    "Content-Type": "application/merge-patch+json"
                ],
                body: body
            ))

        default:
            return .failure(NSError(domain: "RemotePush", code: 17, userInfo: [NSLocalizedDescriptionKey: "该渠道不支持 iPhone 实时灵动岛"]))
        }
    }

    /// Evaluates whether each enabled Live Activity channel needs an upsert or end call right now.
    public func extractLiveIslandActions(
        tasks: [TaskItem],
        config: RemotePushConfig,
        now: Date = Date()
    ) -> [(channel: PushChannel, apiKey: String, snapshot: LiveIslandSnapshot, action: LiveActivityAction, sound: String?)] {
        lock.lock()
        defer { lock.unlock() }

        let nowSec = now.timeIntervalSince1970
        let snapshot = LiveIslandSnapshot.from(tasks: tasks)
        let activeMap: [PushChannel: String] = config.enabled
            ? Dictionary(uniqueKeysWithValues: config.activeLiveActivityTargets.map { ($0.channel, $0.entry.endpointURL) })
            : [:]

        var actions: [(PushChannel, String, LiveIslandSnapshot, LiveActivityAction, String?)] = []

        // 1. If a previously active Live Activity channel was disabled by user, dismiss it cleanly
        for (ch, track) in liveTracks where track.isLiveActive && activeMap[ch] == nil {
            let keyToUse = track.lastAPIKey
            var updated = track
            updated.isLiveActive = false
            updated.lastFullSignature = ""
            updated.lastCountSignature = ""
            updated.idleSince = nil
            liveTracks[ch] = updated
            if !keyToUse.isEmpty {
                actions.append((ch, keyToUse, LiveIslandSnapshot(redCount: 0, yellowCount: 0, greenCount: 0), .end, "none"))
            }
        }

        // 2. Sync each enabled Live Activity channel
        for (ch, rawKey) in activeMap {
            var track = liveTracks[ch] ?? LiveChannelTrack()
            track.lastAPIKey = rawKey

            if snapshot.totalCount == 0 {
                if track.isLiveActive {
                    if let idleStart = track.idleSince {
                        if nowSec - idleStart >= 5.0 {
                            track.isLiveActive = false
                            track.lastFullSignature = ""
                            track.lastCountSignature = ""
                            track.lastMood = "idle"
                            track.idleSince = nil
                            track.lastSentAt = nowSec
                            liveTracks[ch] = track
                            actions.append((ch, rawKey, snapshot, .end, "none"))
                        }
                    } else {
                        track.idleSince = nowSec
                        liveTracks[ch] = track
                    }
                } else {
                    liveTracks[ch] = track
                }
                continue
            }

            // Active tasks present (red/yellow/green > 0)
            track.idleSince = nil
            if track.isLiveActive && track.lastFullSignature == snapshot.fullSignature {
                liveTracks[ch] = track
                continue
            }

            let countsOrMoodChanged = !track.isLiveActive || track.lastCountSignature != snapshot.countSignature
            // Throttle title-only updates to >= 8s to preserve iOS APNs budget; count/mood transitions fire immediately
            if !countsOrMoodChanged && (nowSec - track.lastSentAt < 8.0) {
                liveTracks[ch] = track
                continue
            }

            let sound: String?
            if snapshot.mood == "attention" && track.lastMood != "attention" {
                sound = "callout"
            } else if snapshot.mood == "done" && track.lastMood != "done" {
                sound = "chime"
            } else {
                sound = "none"
            }

            track.isLiveActive = true
            track.lastFullSignature = snapshot.fullSignature
            track.lastCountSignature = snapshot.countSignature
            track.lastMood = snapshot.mood
            track.lastSentAt = nowSec
            liveTracks[ch] = track
            actions.append((ch, rawKey, snapshot, .upsert, sound))
        }

        return actions
    }

    public func syncLiveIsland(
        tasks: [TaskItem],
        config: RemotePushConfig,
        now: Date = Date()
    ) {
        let actions = extractLiveIslandActions(tasks: tasks, config: config, now: now)
        for item in actions {
            executeLiveActivityAction(
                channel: item.channel,
                rawKey: item.apiKey,
                snapshot: item.snapshot,
                action: item.action,
                sound: item.sound,
                completion: nil
            )
        }
    }

    public func sendLiveIslandTest(
        channel: PushChannel,
        rawKey: String,
        tasks: [TaskItem],
        completion: @escaping @Sendable (PushSendResult) -> Void
    ) {
        let realSnap = LiveIslandSnapshot.from(tasks: tasks)
        let testSnap = realSnap.totalCount > 0
            ? realSnap
            : LiveIslandSnapshot(
                redCount: 0,
                yellowCount: 1,
                greenCount: 0,
                leadAppLabel: "实时同步",
                leadTitle: "已连通，电脑红黄绿数字将自动上岛",
                leadSubtitle: "测试成功"
            )
        executeLiveActivityAction(
            channel: channel,
            rawKey: rawKey,
            snapshot: testSnap,
            action: .upsert,
            sound: "chime"
        ) { [weak self] result in
            if case .success = result {
                self?.lock.lock()
                var track = self?.liveTracks[channel] ?? LiveChannelTrack()
                track.isLiveActive = true
                track.lastAPIKey = rawKey
                track.lastFullSignature = testSnap.fullSignature
                track.lastCountSignature = testSnap.countSignature
                track.lastMood = testSnap.mood
                track.lastSentAt = Date().timeIntervalSince1970
                self?.liveTracks[channel] = track
                self?.lock.unlock()
            }
            completion(result)
        }
    }

    public func dismissLiveIsland(
        channel: PushChannel,
        rawKey: String,
        completion: (@Sendable (PushSendResult) -> Void)? = nil
    ) {
        lock.lock()
        var track = liveTracks[channel] ?? LiveChannelTrack()
        track.isLiveActive = false
        track.lastFullSignature = ""
        track.lastCountSignature = ""
        track.lastMood = "idle"
        track.idleSince = nil
        liveTracks[channel] = track
        lock.unlock()

        executeLiveActivityAction(
            channel: channel,
            rawKey: rawKey,
            snapshot: LiveIslandSnapshot(redCount: 0, yellowCount: 0, greenCount: 0),
            action: .end,
            sound: "none",
            completion: completion
        )
    }

    private func executeLiveActivityAction(
        channel: PushChannel,
        rawKey: String,
        snapshot: LiveIslandSnapshot,
        action: LiveActivityAction,
        sound: String?,
        completion: (@Sendable (PushSendResult) -> Void)?
    ) {
        let preparedResult = Self.prepareLiveActivityRequest(
            channel: channel,
            rawKey: rawKey,
            snapshot: snapshot,
            action: action,
            sound: sound
        )
        switch preparedResult {
        case .failure(let err):
            completion?(.failure(err.localizedDescription))
        case .success(let prepared):
            if channel == .pushward && action == .upsert {
                let needsCreate: Bool = {
                    lock.lock()
                    defer { lock.unlock() }
                    return !(liveTracks[.pushward]?.pushWardCreated ?? false)
                }()
                if needsCreate {
                    ensurePushWardActivity(rawKey: rawKey) { [weak self] in
                        self?.performLiveRequest(prepared, channel: channel, action: action, completion: completion)
                    }
                    return
                }
            }
            performLiveRequest(prepared, channel: channel, action: action, completion: completion)
        }
    }

    private func ensurePushWardActivity(rawKey: String, completion: @escaping @Sendable () -> Void) {
        let key = Self.normalizeAPIKey(rawKey)
        guard let url = URL(string: "https://api.pushward.app/activities"),
              let body = try? JSONSerialization.data(withJSONObject: ["slug": Self.defaultLiveStreamKey, "name": "小智灵动岛"]) else {
            completion()
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        session.dataTask(with: req) { [weak self] _, response, _ in
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) || http.statusCode == 409 {
                self?.lock.lock()
                var t = self?.liveTracks[.pushward] ?? LiveChannelTrack()
                t.pushWardCreated = true
                self?.liveTracks[.pushward] = t
                self?.lock.unlock()
            }
            completion()
        }.resume()
    }

    private func performLiveRequest(
        _ prepared: PreparedPushRequest,
        channel: PushChannel,
        action: LiveActivityAction,
        completion: (@Sendable (PushSendResult) -> Void)?
    ) {
        var req = URLRequest(url: prepared.url)
        req.httpMethod = prepared.method
        req.httpBody = prepared.body
        for (k, v) in prepared.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        session.dataTask(with: req) { data, response, error in
            if let error {
                completion?(.failure("网络错误：\(error.localizedDescription)"))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion?(.failure("未收到有效 HTTP 响应"))
                return
            }
            if action == .end && http.statusCode == 404 {
                completion?(.success("手机灵动岛已是收起状态"))
                return
            }
            guard (200...299).contains(http.statusCode) else {
                var detail = "HTTP \(http.statusCode)"
                if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let msg = (obj["message"] as? String) ?? (obj["error"] as? String), !msg.isEmpty {
                        detail = msg
                    }
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    completion?(.failure("API Key 无效或无权限（\(detail)）"))
                } else {
                    completion?(.failure("\(channel.shortName) 失败：\(detail)"))
                }
                return
            }
            completion?(.success(action == .end ? "已收起手机灵动岛！" : "已同步到 iPhone 顶部灵动岛！"))
        }.resume()
    }
}
