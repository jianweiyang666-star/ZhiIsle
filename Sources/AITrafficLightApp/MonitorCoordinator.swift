import AITrafficLightCore
import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import IOKit.ps

public enum DockMode: String, Codable, CaseIterable {
    case notch
    case topIsland
    case floating

    public var label: String {
        switch self {
        case .notch: return "刘海岛"
        case .topIsland: return "顶置岛"
        case .floating: return "悬浮岛"
        }
    }
}

public enum DrawerFilter: String, CaseIterable, Identifiable {
    case all
    case red
    case green
    case yellow

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部"
        case .red: return "待处理"
        case .green: return "已完成"
        case .yellow: return "进行中"
        }
    }
}

@MainActor
public final class MonitorCoordinator: ObservableObject {
    @Published public private(set) var tasks: [TaskItem] = []
    @Published public var selectedFilter: DrawerFilter = .all
    @Published public var isDrawerOpen: Bool = false
    @Published public var isHoverAnticipating: Bool = false
    @Published public var isMoreMenuOpen: Bool = false
    @Published public var isPlatformPickerOpen: Bool = false
    @Published public var isUsagePopoverOpen: Bool = false
    @Published public var isPushSettingsOpen: Bool = false
    @Published public private(set) var pushConfig: RemotePushConfig = RemotePushConfig()
    @Published public private(set) var pushTestStatusText: String? = nil
    @Published public private(set) var pushTestIsError: Bool = false
    @Published public private(set) var isSendingTestPush: Bool = false
    @Published public private(set) var usageSnapshot: UsageSnapshot = .empty
    @Published public private(set) var dailyTokenBudget: Int = 0
    @Published public var isClaudeHookInstalled: Bool = false
    @Published public var isAccessibilityTrusted: Bool = CodexAccessibilityMonitor.isTrusted()
    @Published public var dockMode: DockMode = .notch
    @Published public var hasNotchScreen: Bool = false
    @Published public var notchPhysicalWidth: CGFloat = 188
    @Published public var notchHeight: CGFloat = 34
    @Published public var displayMaxRefreshRate: Int = 60
    @Published public private(set) var isPowerSavingDisplay: Bool = false
    @Published public var theme: IslandTheme = .xiaozhi
    @Published public var hoverToExpand: Bool = true
    @Published public var autoReadGreen: Bool = true
    @Published public private(set) var disabledApps: Set<AIApp> = []
    @Published public var previewMoodOverride: IslandMood? = nil {
        didSet {
            recordMoodTransitionIfNeeded()
            syncHardwareBridge(force: true)
        }
    }
    @Published public var isIslandVisible: Bool = true
    @Published public private(set) var pokeNonce: Int = 0
    @Published public private(set) var pokeToastText: String? = nil
    @Published public private(set) var isPokeCameoActive: Bool = false
    public private(set) var lastPokeTimestamp: TimeInterval = -100
    public private(set) var lastMoodCameoTimestamp: TimeInterval = -100
    public private(set) var lastDoneEnteredTimestamp: TimeInterval = -100
    private var lastObservedMood: IslandMood = .idle
    @Published public private(set) var lastUpdated: Date?
    @Published public private(set) var jumpedTaskKey: String?
    @Published public private(set) var claudeHookErrorMessage: String?

    private let stateStore: StateStore
    private let antigravityMonitor: AntigravityMonitor
    private let codexMonitor: CodexMonitor
    private let codexAXMonitor: CodexAccessibilityMonitor
    private let claudeMonitor: ClaudeMonitor
    private let workBuddyMonitor: WorkBuddyMonitor
    private let cursorMonitor: CursorMonitor
    private let qwenWorkMonitor: QwenWorkMonitor
    private let openCodeMonitor: OpenCodeMonitor
    private let clineMonitor: ClineMonitor
    private let localUsageMonitor: LocalUsageMonitor
    private let remotePushNotifier: RemotePushNotifier
    private let hookManager: ClaudeHookManager
    public let hardwareBridge: ESP32HardwareBridge

    private enum FrontmostTarget: Equatable {
        case antigravity
        case codex
        case claudeDesktop
        case claudeTerminal
        case workBuddy
        case cursor
        case qwenWork
        case vscode

        var app: AIApp {
            switch self {
            case .antigravity: return .antigravity
            case .codex: return .codex
            case .claudeDesktop, .claudeTerminal: return .claude
            case .workBuddy: return .workBuddy
            case .cursor: return .cursor
            case .qwenWork: return .qwenWork
            case .vscode: return .cline
            }
        }
    }

    private let pollQueue = DispatchQueue(label: "com.ainotchisland.poll", qos: .utility)
    private var pollTimer: DispatchSourceTimer?
    private var activityToken: NSObjectProtocol?
    private var isPolling = false
    private var pendingRefresh = false
    private var stateEpoch: UInt64 = 0
    private var pokeClearTask: DispatchWorkItem?
    private var pokeCameoEndTask: DispatchWorkItem?
    private var greenFirstSeenAt: [String: Date] = [:]
    private var frontmostTarget: FrontmostTarget? = nil
    private var activeViewingStartedAt: Date? = nil
    private var autoReadCheckWorkItem: DispatchWorkItem?
    private var lastUsagePollAt: Date? = nil
    private var lastBudgetWarnDayKey: String? = nil
    private var lastPowerPollAt: Date? = nil
    private var powerStateObserver: NSObjectProtocol? = nil

    private static let themeDefaultsKey = "XiaoZhiNotchIsland.Theme"
    private static let hoverExpandDefaultsKey = "XiaoZhiNotchIsland.HoverExpand"
    private static let autoReadGreenDefaultsKey = "XiaoZhiNotchIsland.AutoReadGreen"
    private static let disabledAppsDefaultsKey = "XiaoZhiNotchIsland.DisabledApps"
    private static let dailyTokenBudgetDefaultsKey = "XiaoZhiNotchIsland.DailyTokenBudget"
    private static let remotePushConfigDefaultsKey = "XiaoZhiNotchIsland.RemotePushConfig"
    private static let usagePollInterval: TimeInterval = 15.0
    private static let autoReadDwellSingle: TimeInterval = 2.0
    private static let autoReadDwellMultiple: TimeInterval = 3.5
    private static let maxUserIdleForAutoRead: TimeInterval = 25.0

    public init(
        stateStore: StateStore = StateStore(),
        antigravityMonitor: AntigravityMonitor = AntigravityMonitor(),
        codexMonitor: CodexMonitor = CodexMonitor(),
        codexAXMonitor: CodexAccessibilityMonitor = CodexAccessibilityMonitor(),
        claudeMonitor: ClaudeMonitor = ClaudeMonitor(),
        workBuddyMonitor: WorkBuddyMonitor = WorkBuddyMonitor(),
        cursorMonitor: CursorMonitor = CursorMonitor(),
        qwenWorkMonitor: QwenWorkMonitor = QwenWorkMonitor(),
        openCodeMonitor: OpenCodeMonitor = OpenCodeMonitor(),
        clineMonitor: ClineMonitor = ClineMonitor(),
        localUsageMonitor: LocalUsageMonitor = LocalUsageMonitor(),
        remotePushNotifier: RemotePushNotifier = RemotePushNotifier(),
        hookManager: ClaudeHookManager = ClaudeHookManager(),
        hardwareBridge: ESP32HardwareBridge? = nil
    ) {
        self.stateStore = stateStore
        self.antigravityMonitor = antigravityMonitor
        self.codexMonitor = codexMonitor
        self.codexAXMonitor = codexAXMonitor
        self.claudeMonitor = claudeMonitor
        self.workBuddyMonitor = workBuddyMonitor
        self.cursorMonitor = cursorMonitor
        self.qwenWorkMonitor = qwenWorkMonitor
        self.openCodeMonitor = openCodeMonitor
        self.clineMonitor = clineMonitor
        self.localUsageMonitor = localUsageMonitor
        self.remotePushNotifier = remotePushNotifier
        self.hookManager = hookManager
        self.hardwareBridge = hardwareBridge ?? ESP32HardwareBridge()
        self.isClaudeHookInstalled = hookManager.isInstalled()

        self.theme = .xiaozhi
        if UserDefaults.standard.object(forKey: Self.hoverExpandDefaultsKey) != nil {
            self.hoverToExpand = UserDefaults.standard.bool(forKey: Self.hoverExpandDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.autoReadGreenDefaultsKey) != nil {
            self.autoReadGreen = UserDefaults.standard.bool(forKey: Self.autoReadGreenDefaultsKey)
        }
        if let rawDisabled = UserDefaults.standard.stringArray(forKey: Self.disabledAppsDefaultsKey) {
            self.disabledApps = Set(rawDisabled.compactMap(AIApp.init(rawValue:)))
        }
        if UserDefaults.standard.object(forKey: Self.dailyTokenBudgetDefaultsKey) != nil {
            self.dailyTokenBudget = max(0, UserDefaults.standard.integer(forKey: Self.dailyTokenBudgetDefaultsKey))
        }
        if let data = UserDefaults.standard.data(forKey: Self.remotePushConfigDefaultsKey),
           let decoded = try? JSONDecoder().decode(RemotePushConfig.self, from: data) {
            self.pushConfig = decoded
        }

        self.hookManager.ensureReporterScriptUpToDate()
        self.hardwareBridge.onBoardAction = { [weak self] action in
            self?.handleESP32BoardAction(action)
        }
    }

    private func resolveTaskForBoardAction(_ action: ESP32BoardAction, preferRed: Bool) -> TaskItem? {
        let all = effectiveTasks
        if !action.taskKey.isEmpty, let exact = all.first(where: { $0.uniqueKey == action.taskKey }) {
            return exact
        }
        if !action.taskTitle.isEmpty,
           let byTitle = all.first(where: { $0.title == action.taskTitle || $0.title.hasPrefix(action.taskTitle) }) {
            return byTitle
        }
        if preferRed, let firstRed = all.first(where: { $0.state == .red }) {
            return firstRed
        }
        if !action.taskApp.isEmpty {
            let lower = action.taskApp.lowercased()
            if let byApp = all.first(where: {
                $0.app.shortTag.lowercased() == lower || $0.app.displayName.lowercased().contains(lower)
            }) {
                return byApp
            }
        }
        return all.first
    }

    public func handleESP32BoardAction(_ action: ESP32BoardAction) {
        switch action.kind {
        case "approveTask":
            let target = resolveTaskForBoardAction(action, preferRed: true)
            TaskRemoteActionExecutor.execute(
                decision: .approve,
                task: target,
                fallbackAppName: action.taskApp,
                fallbackTaskKey: action.taskKey
            ) { [weak self] _ in
                self?.refreshNow()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    self?.refreshNow()
                }
            }
        case "denyTask":
            let target = resolveTaskForBoardAction(action, preferRed: true)
            TaskRemoteActionExecutor.execute(
                decision: .deny,
                task: target,
                fallbackAppName: action.taskApp,
                fallbackTaskKey: action.taskKey
            ) { [weak self] _ in
                self?.refreshNow()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    self?.refreshNow()
                }
            }
        case "jumpTask":
            let target = resolveTaskForBoardAction(action, preferRed: false)
            TaskRemoteActionExecutor.execute(
                decision: .jump,
                task: target,
                fallbackAppName: action.taskApp,
                fallbackTaskKey: action.taskKey
            )
        case "markAllGreenRead":
            markAllGreenRead()
        case "refresh":
            refreshNow()
        default:
            break
        }
    }

    public func updatePushConfig(_ next: RemotePushConfig) {
        let wasEnabled = pushConfig.enabled
        pushConfig = next
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.remotePushConfigDefaultsKey)
        }
        if !wasEnabled && next.enabled {
            remotePushNotifier.resetTracking()
        }
        if previewMoodOverride == nil {
            remotePushNotifier.syncLiveIsland(tasks: tasks, config: next, now: Date())
        }
    }

    public func setPreviewUsageSnapshot(_ snapshot: UsageSnapshot) {
        usageSnapshot = snapshot
    }

    public func clearPushTestStatus() {
        pushTestStatusText = nil
        pushTestIsError = false
    }

    public func sendTestPush(using draftConfig: RemotePushConfig? = nil) {
        let base = draftConfig ?? pushConfig
        let selectedEntry = base.entry(for: base.channel)
        isSendingTestPush = true
        pushTestStatusText = "正在发送测试（\(base.channel.shortName)）..."
        pushTestIsError = false

        let handleResult: @Sendable (PushSendResult) -> Void = { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSendingTestPush = false
                switch result {
                case .success(let text):
                    self.pushTestIsError = false
                    self.pushTestStatusText = "✓ \(text)"
                case .failure(let err):
                    self.pushTestIsError = true
                    self.pushTestStatusText = err
                }
            }
        }

        if base.channel.isLiveActivityChannel {
            remotePushNotifier.sendLiveIslandTest(
                channel: base.channel,
                rawKey: selectedEntry.endpointURL,
                tasks: effectiveTasks,
                completion: handleResult
            )
            return
        }

        let cfg = RemotePushConfig(
            enabled: true,
            channel: base.channel,
            endpointURL: selectedEntry.endpointURL,
            secret: selectedEntry.secret
        )
        let msg = PushMessage(
            event: "test",
            app: "system",
            appLabel: "智屿",
            title: "手机/手表联动推送已连通！",
            subtitle: "当 AI 任务完成或等待审批时，将第一时间震动提醒你",
            isUrgent: true
        )
        remotePushNotifier.send(config: cfg, message: msg, completion: handleResult)
    }

    public func dismissLiveIslandTest(using draftConfig: RemotePushConfig? = nil) {
        let base = draftConfig ?? pushConfig
        guard base.channel.isLiveActivityChannel else { return }
        let selectedEntry = base.entry(for: base.channel)
        isSendingTestPush = true
        pushTestStatusText = "正在收起手机灵动岛..."
        pushTestIsError = false
        remotePushNotifier.dismissLiveIsland(channel: base.channel, rawKey: selectedEntry.endpointURL) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSendingTestPush = false
                switch result {
                case .success(let text):
                    self.pushTestIsError = false
                    self.pushTestStatusText = "✓ \(text)"
                case .failure(let err):
                    self.pushTestIsError = true
                    self.pushTestStatusText = err
                }
            }
        }
    }

    public var budgetUsageRatio: Double? {
        guard dailyTokenBudget > 0 else { return nil }
        return Double(usageSnapshot.todayTotalTokens) / Double(dailyTokenBudget)
    }

    public var isBudgetWarning: Bool {
        guard let ratio = budgetUsageRatio else { return false }
        return ratio >= 0.8
    }

    public var isBudgetExceeded: Bool {
        guard let ratio = budgetUsageRatio else { return false }
        return ratio >= 1.0
    }

    public func contextUsage(for task: TaskItem) -> ConversationContextUsage? {
        usageSnapshot.contextByTaskKey[task.uniqueKey]
    }

    public func setDailyTokenBudget(_ tokens: Int) {
        let clamped = max(0, tokens)
        dailyTokenBudget = clamped
        UserDefaults.standard.set(clamped, forKey: Self.dailyTokenBudgetDefaultsKey)
        lastBudgetWarnDayKey = nil
        refreshNow(forceUsage: true)
    }

    public var enabledApps: Set<AIApp> {
        Set(AIApp.allCases).subtracting(disabledApps)
    }

    public var isAllAppsEnabled: Bool {
        disabledApps.isEmpty
    }

    public var platformSummaryLabel: String {
        if disabledApps.isEmpty {
            return "全量"
        }
        let count = enabledApps.count
        if count == 0 {
            return "未选"
        }
        return "\(count)/\(AIApp.allCases.count)"
    }

    public func isAppEnabled(_ app: AIApp) -> Bool {
        !disabledApps.contains(app)
    }

    public func setAppEnabled(_ app: AIApp, enabled: Bool) {
        if enabled {
            disabledApps.remove(app)
        } else {
            disabledApps.insert(app)
        }
        persistDisabledApps()
    }

    public func toggleAppEnabled(_ app: AIApp) {
        setAppEnabled(app, enabled: disabledApps.contains(app))
    }

    public func enableAllApps() {
        guard !disabledApps.isEmpty else { return }
        disabledApps.removeAll()
        persistDisabledApps()
    }

    public func setDisabledApps(_ newDisabled: Set<AIApp>) {
        guard newDisabled != disabledApps else { return }
        disabledApps = newDisabled
        persistDisabledApps()
    }

    private func persistDisabledApps() {
        UserDefaults.standard.set(disabledApps.map(\.rawValue).sorted(), forKey: Self.disabledAppsDefaultsKey)
        stateEpoch &+= 1
        let allowed = enabledApps
        tasks.removeAll { !allowed.contains($0.app) }
        let keptKeys = Set(tasks.map(\.uniqueKey))
        greenFirstSeenAt = greenFirstSeenAt.filter { keptKeys.contains($0.key) }
        refreshNow(forceUsage: true)
    }

    public var effectiveTasks: [TaskItem] {
        guard let previewMood = previewMoodOverride else {
            return tasks
        }
        let allowed = enabledApps
        return Self.previewTasks(for: previewMood).filter { allowed.contains($0.app) }
    }

    public var redCount: Int { effectiveTasks.filter { $0.state == .red }.count }
    public var greenCount: Int { effectiveTasks.filter { $0.state == .green }.count }
    public var yellowCount: Int { effectiveTasks.filter { $0.state == .yellow }.count }

    public var activeMood: IslandMood {
        if let previewMoodOverride {
            return previewMoodOverride
        }
        return IslandMood.resolve(red: redCount, yellow: yellowCount, green: greenCount)
    }

    public var isNotchActive: Bool {
        dockMode == .notch && hasNotchScreen
    }

    public var isFusedToTop: Bool {
        isNotchActive || dockMode == .topIsland
    }

    public var filteredTasks: [TaskItem] {
        let source = effectiveTasks
        switch selectedFilter {
        case .all:
            return source
        case .red:
            return source.filter { $0.state == .red }
        case .green:
            return source.filter { $0.state == .green }
        case .yellow:
            return source.filter { $0.state == .yellow }
        }
    }

    public func selectTheme(_ newTheme: IslandTheme) {
        theme = newTheme
        UserDefaults.standard.set(newTheme.rawValue, forKey: Self.themeDefaultsKey)
    }

    public func setHoverToExpand(_ enabled: Bool) {
        hoverToExpand = enabled
        UserDefaults.standard.set(enabled, forKey: Self.hoverExpandDefaultsKey)
    }

    public func setAutoReadGreen(_ enabled: Bool) {
        autoReadGreen = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoReadGreenDefaultsKey)
        if enabled {
            handleFrontmostAppChanged()
        } else {
            autoReadCheckWorkItem?.cancel()
            autoReadCheckWorkItem = nil
        }
    }

    public func handleFrontmostAppChanged(now: Date = Date()) {
        let detected = Self.detectFrontmostTarget()
        if detected != frontmostTarget {
            frontmostTarget = detected
            activeViewingStartedAt = detected != nil ? now : nil
        } else if detected != nil && activeViewingStartedAt == nil {
            activeViewingStartedAt = now
        }

        scheduleAutoReadCheckIfNeeded()
        evaluateAutoRead(now: now)
    }

    public func pokeCompanion() {
        let now = Date().timeIntervalSinceReferenceDate
        lastPokeTimestamp = now
        isPokeCameoActive = true
        pokeNonce += 1
        pokeToastText = theme.pokeMessage(count: pokeNonce)
        pokeClearTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.pokeToastText = nil
            }
        }
        pokeClearTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.8, execute: work)

        pokeCameoEndTask?.cancel()
        let cameoEnd = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.isPokeCameoActive = false
            }
        }
        pokeCameoEndTask = cameoEnd
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.4, execute: cameoEnd)
        syncHardwareBridge(force: true)
    }

    private static func shortHardwareAppName(_ app: AIApp) -> String {
        switch app {
        case .antigravity: return "Antigravity"
        case .codex:       return "Codex"
        case .claude:      return "Claude"
        case .workBuddy:   return "WorkBuddy"
        case .cursor:      return "Cursor"
        case .qwenWork:    return "Qwen"
        case .openCode:    return "OpenCode"
        case .cline:       return "Cline"
        }
    }

    private static func summarizeHardwareApps(for state: TaskLightState, tasks: [TaskItem]) -> String {
        var order: [AIApp] = []
        var counts: [AIApp: Int] = [:]
        for task in tasks where task.state == state {
            if counts[task.app] == nil {
                order.append(task.app)
            }
            counts[task.app, default: 0] += 1
        }
        guard !order.isEmpty else { return "" }

        let parts: [String] = order.map { app in
            let name = shortHardwareAppName(app)
            let cnt = counts[app] ?? 1
            return cnt > 1 ? "\(name) x\(cnt)" : name
        }
        let joined = parts.joined(separator: ", ")
        if joined.count <= 22 {
            return joined
        }
        if parts.count >= 2 {
            let first = parts[0]
            let extra = parts.count - 1
            let compact = "\(first) +\(extra)"
            if compact.count <= 22 {
                return compact
            }
        }
        return String(joined.prefix(21)) + "."
    }

    public func syncHardwareBridge(force: Bool = false) {
        let mood = activeMood
        let currentTasks = effectiveTasks
        let priorityTask = currentTasks.first { task in
            switch mood {
            case .attention: return task.state == .red
            case .working: return task.state == .yellow
            case .done: return task.state == .green
            case .idle: return false
            }
        }
        let appLabel = priorityTask.map { Self.shortHardwareAppName($0.app) } ?? ""
        let snap = usageSnapshot
        let totalTok = max(0, snap.todayTotalTokens)
        let usageApps: [ESP32UsageAppItem] = snap.byApp.prefix(5).map { item in
            let pct = totalTok > 0
                ? max(1, min(100, Int(round(Double(item.todayTokens) / Double(totalTok) * 100.0))))
                : 0
            return ESP32UsageAppItem(
                id: item.app.rawValue,
                label: item.app.shortTag,
                tokens: item.todayTokens,
                pct: pct,
                costUSD: item.todayCostUSD
            )
        }
        let sortedTasks = currentTasks.sorted { lhs, rhs in
            if lhs.state.priority != rhs.state.priority {
                return lhs.state.priority < rhs.state.priority
            }
            return lhs.updatedAt > rhs.updatedAt
        }
        let topTasks: [ESP32TaskSummaryItem] = sortedTasks.prefix(3).map { task in
            let ctxPct = snap.contextByTaskKey[task.uniqueKey]?.percent ?? 0
            return ESP32TaskSummaryItem(
                key: task.uniqueKey,
                app: task.app.shortTag,
                state: task.state.rawValue,
                title: task.title,
                subtitle: task.subtitle,
                contextPercent: ctxPct,
                canApprove: task.state == .red
            )
        }
        let payload = ESP32HardwarePayload(
            skin: "silverCoffee",
            mood: mood.rawValue,
            red: redCount,
            yellow: yellowCount,
            green: greenCount,
            redApps: Self.summarizeHardwareApps(for: .red, tasks: currentTasks),
            yellowApps: Self.summarizeHardwareApps(for: .yellow, tasks: currentTasks),
            greenApps: Self.summarizeHardwareApps(for: .green, tasks: currentTasks),
            activeApp: appLabel,
            poke: pokeNonce,
            todayTokens: totalTok,
            todayInputTokens: max(0, snap.todayInputTokens),
            todayOutputTokens: max(0, snap.todayOutputTokens),
            todayCacheTokens: max(0, snap.todayCacheTokens),
            todayCostCents: max(0, Int(round(snap.todayEstimatedCostUSD * 100.0))),
            dailyBudget: max(0, dailyTokenBudget),
            codex5hPct: snap.codexRateLimits?.primaryUsedPercent,
            usageApps: usageApps,
            topTasks: topTasks
        )
        hardwareBridge.sync(payload: payload, force: force)
    }

    private func recordMoodTransitionIfNeeded() {
        let current = activeMood
        defer { lastObservedMood = current }
        guard current != lastObservedMood else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if current == .attention || current == .done {
            lastMoodCameoTimestamp = now
        }
        if current == .done {
            lastDoneEnteredTimestamp = now
        }
    }

    /// Detects macOS Low Power Mode or unplugged battery power (IOKit.ps, 0 permissions).
    public static func detectPowerSavingDisplay() -> Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            return true
        }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sourceType = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else {
            return false
        }
        return sourceType == (kIOPSBatteryPowerValue as String)
    }

    public func refreshPowerState() {
        let next = Self.detectPowerSavingDisplay()
        if next != isPowerSavingDisplay {
            isPowerSavingDisplay = next
        }
        lastPowerPollAt = Date()
    }

    /// Smart adaptive VSync interval tuned for silky visuals AND ultra-low idle/active CPU:
    /// - Idle (when not in active click-summon cameo): calm 20 FPS (0.050s)
    /// - Compact 22pt notch capsule (active): crisp 30 FPS (0.033s) — 4x less GPU/CPU than 120Hz with zero judder
    /// - Expanded hero / click cameo: smooth 60 FPS (0.0165s) across 60Hz/120Hz/240Hz displays
    public func animationTimelineInterval(for mood: IslandMood, isCompact: Bool = false) -> TimeInterval? {
        let maxHz = max(60, displayMaxRefreshRate)
        if mood == .idle && !isPokeCameoActive {
            return 0.050
        }
        if isCompact && !isPokeCameoActive {
            return 0.033
        }
        if isPowerSavingDisplay {
            return maxHz <= 65 ? 0.033 : 0.025
        }
        return maxHz <= 65 ? nil : 0.0165
    }

    public func start() {
        if activityToken == nil {
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "Monitor AI desktop conversation states in real time"
            )
        }
        refreshPowerState()
        if powerStateObserver == nil {
            powerStateObserver = NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPowerState()
                }
            }
        }
        refreshNow()
        hardwareBridge.start()

        pollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 1.5, repeating: 1.5, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
        pollTimer = timer
        timer.resume()
    }

    public func stop() {
        hardwareBridge.stop()
        pollTimer?.cancel()
        pollTimer = nil
        pokeClearTask?.cancel()
        pokeClearTask = nil
        pokeCameoEndTask?.cancel()
        pokeCameoEndTask = nil
        autoReadCheckWorkItem?.cancel()
        autoReadCheckWorkItem = nil
        if let observer = powerStateObserver {
            NotificationCenter.default.removeObserver(observer)
            powerStateObserver = nil
        }
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    public func refreshNow(forceUsage: Bool = false) {
        if lastPowerPollAt == nil || Date().timeIntervalSince(lastPowerPollAt ?? .distantPast) >= 8.0 {
            refreshPowerState()
        }
        if isPolling {
            pendingRefresh = true
            return
        }
        isPolling = true
        pendingRefresh = false
        let pollEpoch = stateEpoch
        let allowedApps = enabledApps
        let agy = antigravityMonitor
        let codex = codexMonitor
        let codexAX = codexAXMonitor
        let claude = claudeMonitor
        let workBuddy = workBuddyMonitor
        let cursor = cursorMonitor
        let qwenWork = qwenWorkMonitor
        let openCode = openCodeMonitor
        let cline = clineMonitor
        let usageMon = localUsageMonitor
        let store = stateStore
        let shouldPollUsage = forceUsage
            || lastUsagePollAt == nil
            || Date().timeIntervalSince(lastUsagePollAt ?? .distantPast) >= Self.usagePollInterval

        pollQueue.async { [weak self] in
            let now = Date()
            var observed: [ObservedConversation] = []
            if allowedApps.contains(.antigravity) {
                observed.append(contentsOf: agy.poll(now: now))
            }
            if allowedApps.contains(.codex) {
                let codexLocal = codex.poll(now: now)
                let codexMerged = codexAX.poll(existingCodexConversations: codexLocal, now: now)
                observed.append(contentsOf: codexMerged)
            }
            if allowedApps.contains(.claude) {
                observed.append(contentsOf: claude.poll(now: now))
            }
            if allowedApps.contains(.workBuddy) {
                observed.append(contentsOf: workBuddy.poll(now: now))
            }
            if allowedApps.contains(.cursor) {
                observed.append(contentsOf: cursor.poll(now: now))
            }
            if allowedApps.contains(.qwenWork) {
                observed.append(contentsOf: qwenWork.poll(now: now))
            }
            if allowedApps.contains(.openCode) {
                observed.append(contentsOf: openCode.poll(now: now))
            }
            if allowedApps.contains(.cline) {
                observed.append(contentsOf: cline.poll(now: now))
            }
            let reconciled = store.reconcile(observed: observed)
            let trusted = CodexAccessibilityMonitor.isTrusted()
            let nextUsage: UsageSnapshot? = shouldPollUsage
                ? usageMon.poll(enabledApps: allowedApps, now: now)
                : nil

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPolling = false
                if self.stateEpoch != pollEpoch {
                    // User or auto-read mutated state while this poll was in flight; discard stale snapshot and re-poll.
                    self.pendingRefresh = false
                    self.refreshNow(forceUsage: shouldPollUsage)
                    return
                }
                if self.tasks != reconciled {
                    self.tasks = reconciled
                    self.recordMoodTransitionIfNeeded()
                }
                if self.previewMoodOverride == nil {
                    let idleSec = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
                    let pendingMessages = self.remotePushNotifier.extractMessagesToPush(
                        tasks: reconciled,
                        config: self.pushConfig,
                        systemIdleSeconds: idleSec
                    )
                    for msg in pendingMessages {
                        self.remotePushNotifier.sendAll(config: self.pushConfig, message: msg)
                    }
                    self.remotePushNotifier.syncLiveIsland(
                        tasks: reconciled,
                        config: self.pushConfig,
                        now: now
                    )
                }
                if self.isAccessibilityTrusted != trusted {
                    self.isAccessibilityTrusted = trusted
                }
                if let nextUsage {
                    self.lastUsagePollAt = now
                    if self.usageSnapshot != nextUsage {
                        self.usageSnapshot = nextUsage
                    }
                    self.maybeEmitBudgetWarningToast(now: now)
                }
                self.lastUpdated = now
                self.evaluateAutoRead(now: now)
                self.syncHardwareBridge()
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refreshNow()
                }
            }
        }
    }

    private func maybeEmitBudgetWarningToast(now: Date) {
        guard dailyTokenBudget > 0, let ratio = budgetUsageRatio, ratio >= 0.8 else { return }
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let dayKey = "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)-\(ratio >= 1.0 ? "over" : "warn")"
        guard lastBudgetWarnDayKey != dayKey else { return }
        lastBudgetWarnDayKey = dayKey
        let pct = Int(round(ratio * 100.0))
        pokeToastText = ratio >= 1.0
            ? "今日 Token 用量已达 \(pct)%，超过预算啦"
            : "今日 Token 用量已达 \(pct)%，注意节流哦～"
        pokeClearTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.pokeToastText = nil
            }
        }
        pokeClearTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }

    public func jump(to task: TaskItem) {
        guard previewMoodOverride == nil else {
            jumpedTaskKey = task.uniqueKey
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                if self?.jumpedTaskKey == task.uniqueKey { self?.jumpedTaskKey = nil }
            }
            return
        }
        AppJumper.jump(to: task)
        if autoReadGreen && task.state == .green {
            markRead(task)
        }
        jumpedTaskKey = task.uniqueKey
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.jumpedTaskKey == task.uniqueKey {
                self?.jumpedTaskKey = nil
            }
        }
    }

    public func markRead(_ task: TaskItem) {
        if previewMoodOverride != nil {
            previewMoodOverride = nil
            return
        }
        stateEpoch &+= 1
        tasks.removeAll { $0.uniqueKey == task.uniqueKey }
        greenFirstSeenAt.removeValue(forKey: task.uniqueKey)
        recordMoodTransitionIfNeeded()
        let store = stateStore
        let now = Date()
        pollQueue.async {
            store.markRead(task: task, now: now)
        }
        refreshNow()
    }

    public func markAllGreenRead() {
        if previewMoodOverride != nil {
            previewMoodOverride = nil
            return
        }
        stateEpoch &+= 1
        let snapshot = tasks
        tasks.removeAll { $0.state == .green }
        greenFirstSeenAt.removeAll()
        recordMoodTransitionIfNeeded()
        let store = stateStore
        let now = Date()
        pollQueue.async {
            store.markAllGreenRead(currentTasks: snapshot, now: now)
        }
        refreshNow()
    }

    public func toggleClaudeHook() {
        claudeHookErrorMessage = nil
        do {
            if hookManager.isInstalled() {
                try hookManager.uninstall()
            } else {
                try hookManager.install()
            }
            isClaudeHookInstalled = hookManager.isInstalled()
        } catch {
            isClaudeHookInstalled = hookManager.isInstalled()
            let message = error.localizedDescription
            claudeHookErrorMessage = message
            DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
                if self?.claudeHookErrorMessage == message {
                    self?.claudeHookErrorMessage = nil
                }
            }
        }
    }

    public func requestAccessibilityPermission() {
        CodexAccessibilityMonitor.requestPermissionPrompt()
        isAccessibilityTrusted = CodexAccessibilityMonitor.isTrusted()
    }

    // MARK: - Automatic Read-Clearing for Viewed Green Messages

    private func scheduleAutoReadCheckIfNeeded() {
        autoReadCheckWorkItem?.cancel()
        autoReadCheckWorkItem = nil
        guard autoReadGreen,
              previewMoodOverride == nil,
              let target = frontmostTarget,
              tasks.contains(where: { $0.state == .green && $0.app == target.app }) else {
            return
        }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.evaluateAutoRead(now: Date())
            }
        }
        autoReadCheckWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoReadDwellSingle + 0.15, execute: work)
    }

    private func evaluateAutoRead(now: Date) {
        // Keep first-seen timestamps synchronized with current green tasks
        let currentGreenKeys = Set(tasks.filter { $0.state == .green }.map(\.uniqueKey))
        greenFirstSeenAt = greenFirstSeenAt.filter { currentGreenKeys.contains($0.key) }
        for key in currentGreenKeys where greenFirstSeenAt[key] == nil {
            greenFirstSeenAt[key] = now
        }

        guard autoReadGreen, previewMoodOverride == nil else {
            return
        }

        let detected = Self.detectFrontmostTarget()
        if detected != frontmostTarget {
            frontmostTarget = detected
            activeViewingStartedAt = detected != nil ? now : nil
        }

        guard let target = frontmostTarget else {
            return
        }

        let greenForApp = tasks.filter { task in
            guard task.state == .green, task.app == target.app else { return false }
            switch target {
            case .claudeTerminal:
                // Terminal frontmost only considers Claude Code CLI sessions (not Claude Desktop local_/cse_/session_)
                return !Self.isClaudeDesktopSessionId(task.conversationId)
            case .claudeDesktop:
                // Claude Desktop frontmost only considers Desktop sessions (never wipes terminal CLI sessions)
                return Self.isClaudeDesktopSessionId(task.conversationId)
            case .antigravity, .codex, .workBuddy, .cursor, .qwenWork, .vscode:
                return true
            }
        }
        guard !greenForApp.isEmpty else {
            return
        }

        // Do not auto-clear while user is away from keyboard/mouse!
        let idleSeconds = Self.systemIdleSeconds()
        if idleSeconds > Self.maxUserIdleForAutoRead {
            activeViewingStartedAt = nil
            return
        }

        guard let viewStart = activeViewingStartedAt else {
            activeViewingStartedAt = now
            scheduleAutoReadCheckIfNeeded()
            return
        }

        var toMarkRead: [TaskItem] = []

        if target == .claudeTerminal {
            // Avoid wiping unrelated Claude Code sessions when the user is just using Terminal for shell work or Codex CLI.
            // Require the frontmost terminal window title to match the task title, project name, or explicitly indicate Claude.
            guard let frontTitle = NSWorkspace.shared.frontmostApplication.flatMap({
                Self.frontmostWindowTitle(for: $0.processIdentifier)
            }), !frontTitle.isEmpty else {
                return
            }
            let lowerWin = frontTitle.lowercased()
            let titleMatched = Self.tasksMatchingWindowTitle(greenForApp, windowTitle: frontTitle)
            let candidates: [TaskItem]
            let dwell: TimeInterval
            if !titleMatched.isEmpty {
                candidates = titleMatched
                dwell = Self.autoReadDwellSingle
            } else if lowerWin.contains("claude") {
                candidates = greenForApp
                dwell = greenForApp.count == 1 ? Self.autoReadDwellSingle : Self.autoReadDwellMultiple
            } else {
                return
            }
            for task in candidates {
                let effectiveStart = max(viewStart, greenFirstSeenAt[task.uniqueKey] ?? now)
                if now.timeIntervalSince(effectiveStart) >= dwell {
                    toMarkRead.append(task)
                }
            }
        } else if greenForApp.count == 1 {
            let task = greenForApp[0]
            let effectiveStart = max(viewStart, greenFirstSeenAt[task.uniqueKey] ?? now)
            if now.timeIntervalSince(effectiveStart) >= Self.autoReadDwellSingle {
                toMarkRead.append(task)
            }
        } else {
            // Multiple unread green tasks in the same desktop app:
            // Prefer clearing only the task matching the focused window title if identifiable.
            let frontTitle = NSWorkspace.shared.frontmostApplication.flatMap {
                Self.frontmostWindowTitle(for: $0.processIdentifier)
            }
            let matchedByTitle = frontTitle.map { Self.tasksMatchingWindowTitle(greenForApp, windowTitle: $0) } ?? []

            if !matchedByTitle.isEmpty {
                for task in matchedByTitle {
                    let effectiveStart = max(viewStart, greenFirstSeenAt[task.uniqueKey] ?? now)
                    if now.timeIntervalSince(effectiveStart) >= Self.autoReadDwellSingle {
                        toMarkRead.append(task)
                    }
                }
            } else {
                for task in greenForApp {
                    let effectiveStart = max(viewStart, greenFirstSeenAt[task.uniqueKey] ?? now)
                    if now.timeIntervalSince(effectiveStart) >= Self.autoReadDwellMultiple {
                        toMarkRead.append(task)
                    }
                }
            }
        }

        guard !toMarkRead.isEmpty else {
            return
        }

        stateEpoch &+= 1
        let keysToClear = Set(toMarkRead.map(\.uniqueKey))
        for key in keysToClear {
            greenFirstSeenAt.removeValue(forKey: key)
        }
        tasks.removeAll { keysToClear.contains($0.uniqueKey) }
        recordMoodTransitionIfNeeded()
        syncHardwareBridge()
        if previewMoodOverride == nil {
            remotePushNotifier.syncLiveIsland(tasks: tasks, config: pushConfig, now: now)
        }
        let store = stateStore
        let batch = toMarkRead
        pollQueue.async {
            for task in batch {
                store.markRead(task: task, now: now)
            }
        }
    }

    private static func isClaudeDesktopSessionId(_ id: String) -> Bool {
        id.hasPrefix("local_") || id.hasPrefix("cse_") || id.hasPrefix("session_")
    }

    private static func tasksMatchingWindowTitle(_ candidates: [TaskItem], windowTitle: String) -> [TaskItem] {
        guard !windowTitle.isEmpty else { return [] }
        let lowerWin = windowTitle.lowercased()
        return candidates.filter { task in
            if AntigravityAccessibilityJumper.titleMatches(candidate: windowTitle, target: task.title) {
                return true
            }
            let cleanTaskTitle = task.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if cleanTaskTitle.count >= 4 && lowerWin.contains(cleanTaskTitle) {
                return true
            }
            if let proj = task.projectName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               proj.count >= 3,
               lowerWin.contains(proj) {
                return true
            }
            return false
        }
    }

    private static func detectFrontmostTarget() -> FrontmostTarget? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bundleId = front.bundleIdentifier else {
            return nil
        }
        if bundleId == "com.google.antigravity" || bundleId.hasPrefix("com.google.antigravity") {
            return .antigravity
        }
        if bundleId == "com.openai.codex" {
            return .codex
        }
        if bundleId == "com.anthropic.claudefordesktop" {
            return .claudeDesktop
        }
        if bundleId == "com.tencent.workbuddy.mac" {
            return .workBuddy
        }
        if bundleId == "com.todesktop.230313mzl4w4u92" {
            return .cursor
        }
        if bundleId == "cn.qwenwork.desktop.mac" {
            return .qwenWork
        }
        if bundleId == "com.microsoft.VSCode" || bundleId == "com.microsoft.VSCodeInsiders" {
            return .vscode
        }
        if Self.isTerminalBundle(bundleId) {
            return .claudeTerminal
        }
        return nil
    }

    private static func isTerminalBundle(_ bundleId: String) -> Bool {
        let terminalBundles: Set<String> = [
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "dev.warp.Warp-Stable",
            "com.mitchellh.ghostty",
            "net.kovidgoyal.kitty",
            "org.alacritty"
        ]
        return terminalBundles.contains(bundleId)
    }

    private static func systemIdleSeconds() -> TimeInterval {
        let eventTypes: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .scrollWheel,
            .keyDown
        ]
        let times = eventTypes.map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
        return times.min() ?? 0
    }

    private static func frontmostWindowTitle(for pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.15)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef,
              CFGetTypeID(winRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let window = winRef as! AXUIElement
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String,
              !title.isEmpty else {
            return nil
        }
        return title
    }

    public static func previewTasks(for mood: IslandMood) -> [TaskItem] {
        let now = Date()
        switch mood {
        case .idle:
            return []
        case .working:
            return [
                TaskItem(
                    uniqueKey: "preview:agy-1",
                    app: .antigravity,
                    conversationId: "preview-agy-1",
                    title: "智屿动效优化与编译打包",
                    subtitle: "正在思考与执行",
                    state: .yellow,
                    stateTimestamp: now.timeIntervalSince1970,
                    updatedAt: now.addingTimeInterval(-18),
                    projectName: "ZhiIsle"
                ),
                TaskItem(
                    uniqueKey: "preview:codex-1",
                    app: .codex,
                    conversationId: "preview-codex-1",
                    title: "梳理月度门店数据看板异常波动",
                    subtitle: "正在执行任务",
                    state: .yellow,
                    stateTimestamp: now.timeIntervalSince1970,
                    updatedAt: now.addingTimeInterval(-45),
                    projectName: "store-boss"
                )
            ]
        case .attention:
            return [
                TaskItem(
                    uniqueKey: "preview:claude-1",
                    app: .claude,
                    conversationId: "preview-claude-1",
                    title: "重构自动化发布脚本并更新配置",
                    subtitle: "等待权限审批 (Bash)",
                    state: .red,
                    stateTimestamp: now.timeIntervalSince1970,
                    updatedAt: now.addingTimeInterval(-8),
                    projectName: "deploy-kit"
                ),
                TaskItem(
                    uniqueKey: "preview:agy-2",
                    app: .antigravity,
                    conversationId: "preview-agy-2",
                    title: "设计首页数据卡片交互方案",
                    subtitle: "正在思考与执行",
                    state: .yellow,
                    stateTimestamp: now.timeIntervalSince1970,
                    updatedAt: now.addingTimeInterval(-25),
                    projectName: "store-boss"
                ),
                TaskItem(
                    uniqueKey: "preview:codex-2",
                    app: .codex,
                    conversationId: "preview-codex-2",
                    title: "整理本周工作复盘摘要",
                    subtitle: "已完成，待查看",
                    state: .green,
                    stateTimestamp: now.timeIntervalSince1970,
                    updatedAt: now.addingTimeInterval(-110),
                    projectName: "weekly-notes"
                )
            ]
        case .done:
            return [
                TaskItem(
                    uniqueKey: "preview:agy-3",
                    app: .antigravity,
                    conversationId: "preview-agy-3",
                    title: "智屿 16 帧专属手绘动效上线",
                    subtitle: "已完成，待查看",
                    state: .green,
                    stateTimestamp: now.timeIntervalSince1970,
                    updatedAt: now.addingTimeInterval(-20),
                    projectName: "ZhiIsle"
                ),
                TaskItem(
                    uniqueKey: "preview:claude-2",
                    app: .claude,
                    conversationId: "preview-claude-2",
                    title: "核对移动端页面适配细节",
                    subtitle: "已完成，待查看",
                    state: .green,
                    stateTimestamp: now.timeIntervalSince1970,
                    updatedAt: now.addingTimeInterval(-190),
                    projectName: "web-ui"
                )
            ]
        }
    }
}
