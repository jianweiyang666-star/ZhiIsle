import AITrafficLightCore
import Darwin
import Foundation

public struct ESP32UsageAppItem: Equatable, Sendable {
    public let id: String       // AIApp.rawValue e.g. "antigravity", "codex", "claude"
    public let label: String    // Display short tag e.g. "Antigravity", "Codex", "Claude"
    public let tokens: Int
    public let pct: Int         // 0..100
    public let costUSD: Double

    public init(id: String, label: String = "", tokens: Int, pct: Int, costUSD: Double = 0) {
        self.id = id
        self.label = label.isEmpty ? id : label
        self.tokens = tokens
        self.pct = pct
        self.costUSD = costUSD
    }
}

public struct ESP32TaskSummaryItem: Equatable, Sendable {
    public let key: String
    public let app: String
    public let state: String    // "red", "yellow", "green"
    public let title: String
    public let subtitle: String
    public let contextPercent: Int
    public let canApprove: Bool

    public init(
        key: String = "",
        app: String,
        state: String,
        title: String,
        subtitle: String = "",
        contextPercent: Int = 0,
        canApprove: Bool = false
    ) {
        self.key = key
        self.app = app
        self.state = state
        self.title = title
        self.subtitle = subtitle
        self.contextPercent = contextPercent
        self.canApprove = canApprove
    }
}

public struct ESP32BoardAction: Equatable, Sendable {
    public let kind: String
    public let actionId: Int
    public let taskKey: String
    public let taskApp: String
    public let taskTitle: String
    public let skin: String
}

public struct ESP32SavedDevice: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var host: String
    public var board: String
    public var pairCode: String

    public var boardShortLabel: String {
        if board.contains("amoled") || board.contains("c6") { return "2.16\" AMOLED" }
        if board.contains("8048") { return "4.3\" 触控屏" }
        if board.contains("s3cam") { return "2.0\" 副屏" }
        return "ESP32"
    }
}

public struct ESP32HardwarePayload: Equatable, Sendable {
    public let skin: String
    public let mood: String
    public let red: Int
    public let yellow: Int
    public let green: Int
    public let redApps: String
    public let yellowApps: String
    public let greenApps: String
    public let activeApp: String
    public let poke: Int
    public let todayTokens: Int
    public let todayInputTokens: Int
    public let todayOutputTokens: Int
    public let todayCacheTokens: Int
    public let todayCostCents: Int
    public let dailyBudget: Int
    public let codex5hPct: Int?
    public let usageApps: [ESP32UsageAppItem]
    public let topTasks: [ESP32TaskSummaryItem]

    public init(
        skin: String,
        mood: String,
        red: Int,
        yellow: Int,
        green: Int,
        redApps: String = "",
        yellowApps: String = "",
        greenApps: String = "",
        activeApp: String,
        poke: Int,
        todayTokens: Int = 0,
        todayInputTokens: Int = 0,
        todayOutputTokens: Int = 0,
        todayCacheTokens: Int = 0,
        todayCostCents: Int = 0,
        dailyBudget: Int = 0,
        codex5hPct: Int? = nil,
        usageApps: [ESP32UsageAppItem] = [],
        topTasks: [ESP32TaskSummaryItem] = []
    ) {
        self.skin = skin
        self.mood = mood
        self.red = red
        self.yellow = yellow
        self.green = green
        self.redApps = redApps
        self.yellowApps = yellowApps
        self.greenApps = greenApps
        self.activeApp = activeApp
        self.poke = poke
        self.todayTokens = todayTokens
        self.todayInputTokens = todayInputTokens
        self.todayOutputTokens = todayOutputTokens
        self.todayCacheTokens = todayCacheTokens
        self.todayCostCents = todayCostCents
        self.dailyBudget = dailyBudget
        self.codex5hPct = codex5hPct
        self.usageApps = usageApps
        self.topTasks = topTasks
    }
}

public struct ESP32DiscoveredDevice: Equatable, Identifiable, Sendable {
    public let id: String           // Unique 4-hex suffix e.g. "A3F9" or "B4C2"
    public let serviceName: String  // Bonjour instance name
    public let name: String         // Customizable display name e.g. "AINotch-A3F9"
    public let host: String         // Resolved IPv4 e.g. "192.168.1.100"
    public let hostname: String     // e.g. "ainotch-a3f9.local"
    public let board: String        // "esp32-c6-amoled-2.16", "esp32-8048s043c", or "esp32s3-s3cam"
    public let pairRequired: Bool
    public let paired: Bool

    public var boardShortLabel: String {
        if board.contains("amoled") || board.contains("c6") { return "2.16\" AMOLED" }
        if board.contains("8048") { return "4.3\" 触控屏" }
        if board.contains("s3cam") { return "2.0\" 副屏" }
        return "ESP32"
    }

    public init(
        id: String,
        serviceName: String = "",
        name: String,
        host: String,
        hostname: String = "",
        board: String = "",
        pairRequired: Bool = true,
        paired: Bool = false
    ) {
        self.id = id
        self.serviceName = serviceName.isEmpty ? name : serviceName
        self.name = name
        self.host = host
        self.hostname = hostname
        self.board = board
        self.pairRequired = pairRequired
        self.paired = paired
    }
}

public struct ESP32USBDeviceInfo: Equatable, Sendable {
    public let port: String
    public let deviceId: String
    public let deviceName: String
    public let board: String
    public let netMode: String
    public let ssid: String
    public let ip: String
    public let pairCode: String
    public let savedWifis: [String]

    public var boardShortLabel: String {
        if board.contains("amoled") || board.contains("c6") { return "2.16\" AMOLED" }
        if board.contains("8048") { return "4.3\" 触控屏" }
        if board.contains("s3cam") { return "2.0\" 副屏" }
        return board.isEmpty ? "ESP32" : board
    }
}

public struct ESP32USBWifiNetwork: Equatable, Sendable {
    public let ssid: String
    public let rssi: Int
}

public struct ESP32USBProvisionResult: Equatable, Sendable {
    public let saved: Bool
    public let connected: Bool
    public let deviceInfo: ESP32USBDeviceInfo?
    public let message: String
}

/// Discovers AINotchIsland / ZhiIsle ESP32 desk displays (2.16" AMOLED `esp32-c6-amoled-2.16`,
/// 4.3" touch `esp32-8048s043c`, and 2.0" dashboard `esp32s3-s3cam`) over Bonjour (`_ainotch._tcp`)
/// with unified alphanumeric/numeric pairing PIN authentication, USB serial direct fallback,
/// and one-click USB Wi-Fi provisioning.
@MainActor
public final class ESP32HardwareBridge: NSObject, ObservableObject {
    @Published public var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledDefaultsKey)
            if isEnabled {
                start()
                pushCurrentIfAvailable(force: true)
            } else {
                stop()
                isConnected = false
                isUSBConnected = false
                pairRejected = false
            }
        }
    }

    @Published public var usbDirectEnabled: Bool {
        didSet {
            UserDefaults.standard.set(usbDirectEnabled, forKey: Self.usbDirectDefaultsKey)
            if !usbDirectEnabled {
                isUSBConnected = false
            } else if isEnabled {
                pushCurrentIfAvailable(force: true)
            }
        }
    }

    @Published public var customHost: String {
        didSet {
            let trimmed = Self.normalizeHost(customHost)
            UserDefaults.standard.set(trimmed, forKey: Self.customHostDefaultsKey)
            pairRejected = false
            if isEnabled && !isUpdatingBinding {
                pushCurrentIfAvailable(force: true)
            }
        }
    }

    @Published public var boundDeviceID: String {
        didSet {
            let clean = boundDeviceID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            UserDefaults.standard.set(clean, forKey: Self.boundDeviceIDDefaultsKey)
        }
    }

    @Published public var boundDeviceName: String {
        didSet {
            UserDefaults.standard.set(boundDeviceName, forKey: Self.boundDeviceNameDefaultsKey)
        }
    }

    @Published public var pairCode: String {
        didSet {
            let cleaned = Self.normalizePairCode(pairCode)
            UserDefaults.standard.set(cleaned, forKey: Self.pairCodeDefaultsKey)
            pairRejected = false
            if isEnabled && !isUpdatingBinding {
                pushCurrentIfAvailable(force: true)
            }
        }
    }

    @Published public private(set) var discoveredDevices: [ESP32DiscoveredDevice] = []
    @Published public private(set) var savedDevices: [ESP32SavedDevice] = []
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var isUSBConnected: Bool = false
    @Published public private(set) var activeUSBPort: String? = nil
    @Published public private(set) var standbyOwnerName: String? = nil
    @Published public private(set) var pairRejected: Bool = false
    @Published public private(set) var lastError: String? = nil

    private static let enabledDefaultsKey = "ZhiIsle.ESP32Bridge.Enabled"
    private static let usbDirectDefaultsKey = "ZhiIsle.ESP32Bridge.USBDirectEnabled"
    private static let customHostDefaultsKey = "ZhiIsle.ESP32Bridge.CustomHost"
    private static let boundDeviceIDDefaultsKey = "ZhiIsle.ESP32Bridge.BoundDeviceID"
    private static let boundDeviceNameDefaultsKey = "ZhiIsle.ESP32Bridge.BoundDeviceName"
    private static let pairCodeDefaultsKey = "ZhiIsle.ESP32Bridge.PairCode"
    private static let savedDevicesDefaultsKey = "ZhiIsle.ESP32Bridge.SavedDevices"

    public var onBoardAction: (@MainActor (ESP32BoardAction) -> Void)?

    private let browser = NetServiceBrowser()
    private var resolvingServices: [NetService] = []
    private let session: URLSession
    private let serialQueue = DispatchQueue(label: "com.xiaozhi.notchisland.esp32.serial", qos: .utility)
    private var heartbeatTimer: Timer?
    private var actionPollTimer: Timer?
    private var actionPollInterval: TimeInterval = 0
    private var actionPollInFlight = false
    private var lastHandledActionId: Int = 0
    private var lastPayload: ESP32HardwarePayload?
    private var lastSentPayload: ESP32HardwarePayload?
    private var lastSentTarget: String = ""
    private var lastAcknowledgedPoke: Int = 0
    private var lastSentAt: Date = .distantPast
    private var inFlight = false
    private var pendingForcePush = false
    private var pendingTakeover = false
    private var isUpdatingBinding = false
    private let localMacName: String

    public override init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.5
        cfg.timeoutIntervalForResource = 3.0
        cfg.waitsForConnectivity = false
        cfg.connectionProxyDictionary = [:] // Always connect directly over local LAN, never via proxy
        self.session = URLSession(configuration: cfg)

        if UserDefaults.standard.object(forKey: Self.enabledDefaultsKey) != nil {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        } else {
            self.isEnabled = true
        }
        if UserDefaults.standard.object(forKey: Self.usbDirectDefaultsKey) != nil {
            self.usbDirectEnabled = UserDefaults.standard.bool(forKey: Self.usbDirectDefaultsKey)
        } else {
            self.usbDirectEnabled = true
        }
        self.customHost = UserDefaults.standard.string(forKey: Self.customHostDefaultsKey) ?? ""
        self.boundDeviceID = (UserDefaults.standard.string(forKey: Self.boundDeviceIDDefaultsKey) ?? "").uppercased()
        self.boundDeviceName = UserDefaults.standard.string(forKey: Self.boundDeviceNameDefaultsKey) ?? ""
        self.pairCode = Self.normalizePairCode(UserDefaults.standard.string(forKey: Self.pairCodeDefaultsKey) ?? "")
        if let rawSaved = UserDefaults.standard.data(forKey: Self.savedDevicesDefaultsKey),
           let decoded = try? JSONDecoder().decode([ESP32SavedDevice].self, from: rawSaved) {
            self.savedDevices = decoded
        }
        self.localMacName = Self.resolveCleanMacName()

        super.init()
        browser.delegate = self
    }

    /// Supports both 4-digit numeric PINs (e.g. "5391") and 4-8 char alphanumeric chip PINs (e.g. "A3F9", "B4C2").
    public var hasValidPairCode: Bool {
        let trimmed = Self.normalizePairCode(pairCode)
        return (4...8).contains(trimmed.count) && trimmed.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber)
        }
    }

    public var boundDevice: ESP32DiscoveredDevice? {
        guard !boundDeviceID.isEmpty else { return nil }
        return discoveredDevices.first { $0.id.caseInsensitiveCompare(boundDeviceID) == .orderedSame }
    }

    /// Resolved LAN host for the specifically bound device (never blindly grabs a colleague's device).
    public var effectiveHost: String? {
        let manual = Self.normalizeHost(customHost)
        if !manual.isEmpty {
            return manual
        }
        if let matched = boundDevice {
            return matched.host
        }
        if !boundDeviceID.isEmpty {
            return "ainotch-\(boundDeviceID.lowercased()).local"
        }
        if discoveredDevices.count == 1, let only = discoveredDevices.first {
            return only.host
        }
        return nil
    }

    public var effectiveDeviceLabel: String {
        if let dev = boundDevice {
            return dev.name
        }
        if !boundDeviceName.isEmpty {
            return boundDeviceName
        }
        return effectiveHost ?? "未绑定"
    }

    public var consoleHostDisplay: String {
        effectiveHost ?? discoveredDevices.first?.host ?? "未绑定"
    }

    public var consoleURL: URL? {
        guard let host = effectiveHost ?? discoveredDevices.first?.host else { return nil }
        return URL(string: "http://\(host)/")
    }

    public var menuStatusTitle: String {
        if !isEnabled {
            return "ESP32 桌面副屏：已暂离 / 关闭（⌃⌥E 接管）"
        }
        if let owner = standbyOwnerName, !owner.isEmpty {
            return "ESP32 桌面副屏：已让权给 \(owner)（⌃⌥E 抢回）"
        }
        if pairRejected {
            return "ESP32 桌面副屏：配对码不匹配（\(effectiveDeviceLabel)）"
        }
        if isConnected {
            return "ESP32 桌面副屏：已联动（\(effectiveDeviceLabel) · WiFi）"
        }
        if isUSBConnected {
            return "ESP32 桌面副屏：已联动（USB 直连）"
        }
        if !hasValidPairCode && boundDevice?.pairRequired != false {
            if discoveredDevices.isEmpty {
                return "ESP32 桌面副屏：待配对（自动发现中）"
            }
            return "ESP32 桌面副屏：待配对（发现 \(discoveredDevices.count) 台设备）"
        }
        if effectiveHost != nil {
            return "ESP32 桌面副屏：连接中（\(effectiveDeviceLabel)）"
        }
        return "ESP32 桌面副屏：搜索已绑定设备中..."
    }

    public func bindDevice(id: String, name: String, host: String?, pairCode code: String) {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHost = host.map { Self.normalizeHost($0) } ?? ""
        let cleanCode = Self.normalizePairCode(code)

        isUpdatingBinding = true
        boundDeviceID = cleanID
        boundDeviceName = cleanName
        customHost = cleanHost
        pairCode = cleanCode
        pairRejected = false
        standbyOwnerName = nil
        pendingTakeover = true
        isUpdatingBinding = false

        let keyID = cleanID.isEmpty ? cleanHost.uppercased() : cleanID
        if !keyID.isEmpty && !cleanCode.isEmpty {
            let discoveredBoard = discoveredDevices.first {
                $0.id.caseInsensitiveCompare(cleanID) == .orderedSame || $0.host == cleanHost
            }?.board ?? ""
            rememberSavedDevice(
                id: keyID,
                name: cleanName.isEmpty ? (cleanHost.isEmpty ? keyID : cleanHost) : cleanName,
                host: cleanHost,
                board: discoveredBoard,
                pairCode: cleanCode
            )
        }
        if !isEnabled {
            isEnabled = true
        } else {
            pushCurrentIfAvailable(force: true)
        }
    }

    public func savedDevice(matchingID id: String, host: String? = nil) -> ESP32SavedDevice? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanHost = host.map { Self.normalizeHost($0) } ?? ""
        return savedDevices.first { item in
            (!cleanID.isEmpty && item.id.caseInsensitiveCompare(cleanID) == .orderedSame)
                || (!cleanHost.isEmpty && item.host == cleanHost)
        }
    }

    public func quickSwitchToSavedDevice(_ saved: ESP32SavedDevice, resolvedHost: String? = nil) {
        let targetHost = (resolvedHost?.isEmpty == false) ? resolvedHost : (saved.host.isEmpty ? nil : saved.host)
        bindDevice(id: saved.id, name: saved.name, host: targetHost, pairCode: saved.pairCode)
    }

    @discardableResult
    public func takeoverActiveOrRecentDevice() -> Bool {
        if effectiveHost != nil && (hasValidPairCode || boundDevice?.pairRequired == false) {
            standbyOwnerName = nil
            pairRejected = false
            pendingTakeover = true
            if !isEnabled {
                isEnabled = true
            } else {
                pushCurrentIfAvailable(force: true)
            }
            return true
        }
        if let first = savedDevices.first {
            let discoveredHost = discoveredDevices.first {
                $0.id.caseInsensitiveCompare(first.id) == .orderedSame
            }?.host
            quickSwitchToSavedDevice(first, resolvedHost: discoveredHost)
            return true
        }
        return false
    }

    public var takeoverTargetLabel: String? {
        if effectiveHost != nil && (hasValidPairCode || boundDevice?.pairRequired == false) {
            return effectiveDeviceLabel
        }
        return savedDevices.first?.name
    }

    /// Pauses pushing to hand the screen over to another computer on the same Wi-Fi without losing saved PINs.
    public func releaseForOtherComputer() {
        if !boundDeviceID.isEmpty || !customHost.isEmpty {
            let keyID = boundDeviceID.isEmpty ? customHost.uppercased() : boundDeviceID
            if !pairCode.isEmpty {
                rememberSavedDevice(
                    id: keyID,
                    name: boundDeviceName.isEmpty ? (effectiveHost ?? keyID) : boundDeviceName,
                    host: effectiveHost ?? customHost,
                    board: boundDevice?.board ?? "",
                    pairCode: pairCode
                )
            }
        }
        isEnabled = false
    }

    public func unbindDevice() {
        boundDeviceID = ""
        boundDeviceName = ""
        customHost = ""
        pairCode = ""
        pairRejected = false
        standbyOwnerName = nil
        pendingTakeover = false
        isConnected = false
        lastError = nil
    }

    private func rememberSavedDevice(id: String, name: String, host: String, board: String, pairCode: String) {
        let existingBoard = savedDevices.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.board ?? ""
        let entry = ESP32SavedDevice(
            id: id,
            name: name,
            host: host,
            board: board.isEmpty ? existingBoard : board,
            pairCode: pairCode
        )
        savedDevices.removeAll { $0.id.caseInsensitiveCompare(id) == .orderedSame }
        savedDevices.insert(entry, at: 0)
        if savedDevices.count > 6 {
            savedDevices = Array(savedDevices.prefix(6))
        }
        if let encoded = try? JSONEncoder().encode(savedDevices) {
            UserDefaults.standard.set(encoded, forKey: Self.savedDevicesDefaultsKey)
        }
    }

    public func refreshDiscovery() {
        guard isEnabled else { return }
        discoveredDevices.removeAll()
        startDiscovery()
        pushCurrentIfAvailable(force: true)
    }

    public func start() {
        guard isEnabled else { return }
        startDiscovery()
        startHeartbeat()
        refreshActionPollCadence()
    }

    public func stop() {
        stopDiscovery()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        actionPollTimer?.invalidate()
        actionPollTimer = nil
        actionPollInterval = 0
    }

    public func sync(payload: ESP32HardwarePayload, force: Bool = false) {
        lastPayload = payload
        guard isEnabled else { return }
        refreshActionPollCadence()
        if standbyOwnerName != nil && !pendingTakeover && !force {
            return
        }
        let now = Date()
        let targetKey = "\(effectiveHost ?? "usb")|\(Self.normalizePairCode(pairCode))"
        let changed = (payload != lastSentPayload) || (targetKey != lastSentTarget)
        let heartbeatDue = now.timeIntervalSince(lastSentAt) >= 14.0
        guard force || pendingTakeover || changed || heartbeatDue else { return }
        sendPayload(payload, force: force)
    }

    public func pushCurrentIfAvailable(force: Bool = true) {
        if let payload = lastPayload {
            sync(payload: payload, force: force)
        }
    }

    /// Renames the currently bound ESP32 device over LAN using the saved pairing PIN.
    public func renameActiveDevice(to newName: String, completion: @escaping @MainActor (Bool, String?) -> Void) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let host = effectiveHost,
              let url = URL(string: "http://\(host)/api/device") else {
            completion(false, "请先绑定设备且设备名不能为空")
            return
        }
        let pin = Self.normalizePairCode(pairCode)
        let payload: [String: Any] = [
            "deviceName": trimmed,
            "pair": pin,
            "pairCode": pin
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(false, "JSON 编码失败")
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !pin.isEmpty {
            req.setValue(pin, forHTTPHeaderField: "X-AINotch-Pair")
            req.setValue(pin, forHTTPHeaderField: "X-Pair-Code")
        }
        req.httpBody = body

        session.dataTask(with: req) { [weak self] _, response, error in
            Task { @MainActor [weak self] in
                if let error {
                    completion(false, error.localizedDescription)
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    completion(false, "未收到设备响应")
                    return
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    self?.pairRejected = true
                    completion(false, "配对码不对，请先输入板子屏幕显示的 4 位配对码")
                    return
                }
                if (200..<300).contains(http.statusCode) {
                    self?.boundDeviceName = trimmed
                    self?.refreshDiscovery()
                    completion(true, nil)
                } else {
                    completion(false, "设备返回状态码 \(http.statusCode)")
                }
            }
        }.resume()
    }

    private func startDiscovery() {
        browser.stop()
        for svc in resolvingServices {
            svc.stop()
        }
        resolvingServices.removeAll()
        browser.searchForServices(ofType: "_ainotch._tcp.", inDomain: "local.")
    }

    private func stopDiscovery() {
        browser.stop()
        for svc in resolvingServices {
            svc.stop()
        }
        resolvingServices.removeAll()
    }

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled, self.standbyOwnerName == nil else { return }
                if let payload = self.lastPayload {
                    self.sendPayload(payload, force: false)
                }
            }
        }
    }

    private func refreshActionPollCadence() {
        guard isEnabled, standbyOwnerName == nil else {
            actionPollTimer?.invalidate()
            actionPollTimer = nil
            actionPollInterval = 0
            return
        }
        let hasRed = (lastPayload?.red ?? 0) > 0
        let desired: TimeInterval = hasRed ? 0.38 : 1.5
        if actionPollTimer != nil && abs(actionPollInterval - desired) < 0.05 {
            return
        }
        actionPollTimer?.invalidate()
        actionPollInterval = desired
        actionPollTimer = Timer.scheduledTimer(withTimeInterval: desired, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPendingBoardAction()
            }
        }
    }

    private func pollPendingBoardAction() {
        guard isEnabled,
              isConnected,
              standbyOwnerName == nil,
              !pairRejected,
              !actionPollInFlight,
              let host = effectiveHost,
              let url = URL(string: "http://\(host)/api/action") else {
            return
        }
        let cleanPin = Self.normalizePairCode(pairCode)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 1.6
        if !cleanPin.isEmpty {
            req.setValue(cleanPin, forHTTPHeaderField: "X-AINotch-Pair")
            req.setValue(cleanPin, forHTTPHeaderField: "X-Pair-Code")
        }
        req.setValue(localMacName, forHTTPHeaderField: "X-Host")

        actionPollInFlight = true
        session.dataTask(with: req) { [weak self] data, response, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.actionPollInFlight = false
                guard let http = response as? HTTPURLResponse else { return }
                if http.statusCode == 409 {
                    if let data,
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let owner = obj["owner"] as? String, !owner.isEmpty {
                        self.standbyOwnerName = owner
                        self.isConnected = false
                        self.lastError = "已让权给 \(owner)"
                        self.refreshActionPollCadence()
                    }
                    return
                }
                if (200..<300).contains(http.statusCode), let data {
                    self.consumeBoardActionIfPresent(from: data)
                }
            }
        }.resume()
    }

    private func consumeBoardActionIfPresent(from data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawKind = obj["pendingAction"] as? String,
              !rawKind.isEmpty else {
            return
        }
        let actionId = obj["actionId"] as? Int ?? 0
        if actionId > 0 && actionId == lastHandledActionId {
            return
        }
        if actionId > 0 {
            lastHandledActionId = actionId
        }
        let action = ESP32BoardAction(
            kind: rawKind,
            actionId: actionId,
            taskKey: (obj["taskKey"] as? String) ?? "",
            taskApp: (obj["taskApp"] as? String) ?? "",
            taskTitle: (obj["taskTitle"] as? String) ?? "",
            skin: (obj["pendingSkin"] as? String) ?? ""
        )
        onBoardAction?(action)
    }

    private func buildPayloadJSON(_ payload: ESP32HardwarePayload, outboundPoke: Int, pairCode: String?, takeover: Bool = false) -> [String: Any] {
        let tasksArr: [[String: Any]] = payload.topTasks.prefix(3).map { task in
            [
                "key": task.key,
                "app": task.app,
                "state": task.state,
                "title": String(task.title.prefix(52)),
                "subtitle": String(task.subtitle.prefix(56)),
                "ctx": task.contextPercent,
                "canApprove": task.canApprove
            ]
        }
        var jsonObj: [String: Any] = [
            "skin": payload.skin,
            "mood": payload.mood,
            "red": payload.red,
            "yellow": payload.yellow,
            "green": payload.green,
            "redApps": payload.redApps,
            "yellowApps": payload.yellowApps,
            "greenApps": payload.greenApps,
            "app": payload.activeApp,
            "host": localMacName,
            "macName": localMacName,
            "poke": outboundPoke,
            "ts": Int64(Date().timeIntervalSince1970),
            "usage": [
                "total": payload.todayTokens,
                "in": payload.todayInputTokens,
                "out": payload.todayOutputTokens,
                "cache": payload.todayCacheTokens,
                "cost": Double(payload.todayCostCents) / 100.0,
                "costCents": payload.todayCostCents,
                "budget": payload.dailyBudget,
                "codex5h": payload.codex5hPct ?? -1,
                "apps": payload.usageApps.prefix(5).map { item -> [String: Any] in
                    [
                        "id": item.id,
                        "label": item.label,
                        "tokens": item.tokens,
                        "pct": item.pct,
                        "cost": (item.costUSD * 100.0).rounded() / 100.0
                    ]
                }
            ] as [String: Any],
            "tasks": tasksArr
        ]
        if takeover {
            jsonObj["takeover"] = true
        }
        if let pairCode, !pairCode.isEmpty {
            // Send both fields for full compatibility across 2.16" AMOLED, 4.3" touch & 2.0" dashboard firmware
            jsonObj["pair"] = pairCode
            jsonObj["pairCode"] = pairCode
        }
        return jsonObj
    }

    private func sendPayload(_ payload: ESP32HardwarePayload, force: Bool = false) {
        if inFlight {
            pendingForcePush = pendingForcePush || force
            return
        }

        let outboundPoke = (payload.poke != lastAcknowledgedPoke) ? payload.poke : 0
        let cleanPairCode = Self.normalizePairCode(pairCode)
        let allowOpenBoard = (boundDevice?.pairRequired == false)
        let shouldTakeover = pendingTakeover

        if (hasValidPairCode || allowOpenBoard),
           let host = effectiveHost,
           let url = URL(string: "http://\(host)/api/state") {
            let jsonObj = buildPayloadJSON(payload, outboundPoke: outboundPoke, pairCode: cleanPairCode, takeover: shouldTakeover)
            guard let body = try? JSONSerialization.data(withJSONObject: jsonObj) else { return }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !cleanPairCode.isEmpty {
                req.setValue(cleanPairCode, forHTTPHeaderField: "X-AINotch-Pair")
                req.setValue(cleanPairCode, forHTTPHeaderField: "X-Pair-Code")
            }
            req.httpBody = body

            inFlight = true
            let sent = payload
            let sentTarget = "\(host)|\(cleanPairCode)"
            let sentPoke = outboundPoke
            let task = session.dataTask(with: req) { [weak self] data, response, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.inFlight = false
                    if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        self.isConnected = true
                        self.isUSBConnected = false
                        self.pairRejected = false
                        self.standbyOwnerName = nil
                        self.pendingTakeover = false
                        self.lastError = nil
                        self.lastSentPayload = sent
                        self.lastSentTarget = sentTarget
                        self.lastSentAt = Date()
                        if sentPoke != 0 {
                            self.lastAcknowledgedPoke = sentPoke
                        }
                        if let data {
                            self.consumeBoardActionIfPresent(from: data)
                        }
                        self.refreshActionPollCadence()
                    } else if let http = response as? HTTPURLResponse, http.statusCode == 409 {
                        var owner = "其他电脑"
                        if let data,
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let parsedOwner = obj["owner"] as? String,
                           !parsedOwner.isEmpty {
                            owner = parsedOwner
                        }
                        if !shouldTakeover && self.pendingTakeover {
                            self.pendingForcePush = true
                        } else {
                            self.isConnected = false
                            self.isUSBConnected = false
                            self.pendingTakeover = false
                            self.standbyOwnerName = owner
                            self.lastError = "已让权给 \(owner)"
                            self.lastSentAt = Date()
                        }
                    } else if let http = response as? HTTPURLResponse, (http.statusCode == 401 || http.statusCode == 403) {
                        self.isConnected = false
                        self.pairRejected = true
                        self.pendingTakeover = false
                        self.lastError = "配对码不匹配或已被重置（请输入板子屏幕显示的 4 位配对码）"
                        self.lastSentAt = Date()
                    } else {
                        self.isConnected = false
                        if let error {
                            self.lastError = error.localizedDescription
                        } else if let http = response as? HTTPURLResponse {
                            self.lastError = "HTTP \(http.statusCode)"
                        }
                        self.tryUSBDirectFallback(payload: sent, outboundPoke: sentPoke)
                    }

                    let latestTarget = "\(self.effectiveHost ?? "usb")|\(Self.normalizePairCode(self.pairCode))"
                    let needsFollowUp = self.pendingForcePush || self.pendingTakeover ||
                        (self.lastPayload != nil && (self.lastPayload != sent || latestTarget != sentTarget))
                    self.pendingForcePush = false
                    if needsFollowUp, let latest = self.lastPayload, self.isEnabled, !self.pairRejected,
                       (self.standbyOwnerName == nil || self.pendingTakeover) {
                        self.sendPayload(latest, force: false)
                    }
                }
            }
            task.resume()
            return
        }

        // No WiFi pair configured yet: automatically try physically attached USB cable if enabled
        isConnected = false
        tryUSBDirectFallback(payload: payload, outboundPoke: outboundPoke)
    }

    private func tryUSBDirectFallback(payload: ESP32HardwarePayload, outboundPoke: Int) {
        guard usbDirectEnabled else {
            isUSBConnected = false
            activeUSBPort = nil
            return
        }
        let jsonObj = buildPayloadJSON(payload, outboundPoke: outboundPoke, pairCode: nil)
        guard let jsonData = try? JSONSerialization.data(withJSONObject: jsonObj) else { return }
        var data = Data([0x0A]) // Leading '\n' clears any partial line buffer
        data.append(jsonData)
        data.append(0x0A) // Trailing '\n'

        let sent = payload
        let sentPoke = outboundPoke
        let sentTarget = "\(effectiveHost ?? "usb")|\(Self.normalizePairCode(pairCode))"
        serialQueue.async { [weak self] in
            let writtenPort = Self.writeJSONLineToUSBSerial(data)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let port = writtenPort {
                    self.isUSBConnected = true
                    self.activeUSBPort = port
                    self.lastSentPayload = sent
                    self.lastSentTarget = sentTarget
                    self.lastSentAt = Date()
                    if sentPoke != 0 {
                        self.lastAcknowledgedPoke = sentPoke
                    }
                } else {
                    self.isUSBConnected = false
                    self.activeUSBPort = nil
                }
            }
        }
    }

    public nonisolated static func candidateUSBSerialPorts() -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/dev") else {
            return []
        }
        return entries
            .filter {
                $0.hasPrefix("cu.usbserial-")
                    || $0.hasPrefix("cu.wchusbserial")
                    || $0.hasPrefix("cu.usbmodem")
            }
            .sorted()
            .map { "/dev/\($0)" }
    }

    public func probeUSBDevice(
        completion: @escaping @MainActor (ESP32USBDeviceInfo?, [ESP32USBWifiNetwork]) -> Void
    ) {
        serialQueue.async {
            let ports = Self.candidateUSBSerialPorts()
            for port in ports {
                if let info = Self.queryUSBDeviceInfo(port: port) {
                    let networks = Self.queryUSBWifiScan(port: port)
                    Task { @MainActor in
                        completion(info, networks)
                    }
                    return
                }
            }
            Task { @MainActor in
                completion(nil, [])
            }
        }
    }

    public func provisionWifiOverUSB(
        port: String? = nil,
        ssid: String,
        password: String,
        autoBind: Bool = true,
        completion: @escaping @MainActor (ESP32USBProvisionResult) -> Void
    ) {
        let cleanSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSSID.isEmpty else {
            completion(ESP32USBProvisionResult(saved: false, connected: false, deviceInfo: nil, message: "WiFi 名称不能为空"))
            return
        }
        serialQueue.async { [weak self] in
            let targetPort = port ?? Self.candidateUSBSerialPorts().first
            guard let targetPort else {
                Task { @MainActor in
                    completion(ESP32USBProvisionResult(saved: false, connected: false, deviceInfo: nil, message: "未检测到 USB 串口设备，请确认已插入支持数据传输的 USB 线"))
                }
                return
            }

            let cmdObj: [String: Any] = [
                "cmd": "wifi_add",
                "ssid": cleanSSID,
                "pass": password
            ]
            guard let cmdData = try? JSONSerialization.data(withJSONObject: cmdObj),
                  let cmdStr = String(data: cmdData, encoding: .utf8) else {
                Task { @MainActor in
                    completion(ESP32USBProvisionResult(saved: false, connected: false, deviceInfo: nil, message: "WiFi 指令编码失败"))
                }
                return
            }

            let ackLines = Self.exchangeUSBSerialLines(port: targetPort, command: cmdStr, readDurationSec: 2.0)
            let acked = ackLines.contains { line in
                guard let obj = Self.parseJSONObject(line) else { return false }
                return (obj["ok"] as? Bool) == true
            }

            var latestInfo: ESP32USBDeviceInfo? = nil
            var connected = false
            for _ in 0..<8 {
                usleep(1_500_000)
                if let info = Self.queryUSBDeviceInfo(port: targetPort) {
                    latestInfo = info
                    if info.netMode == "wifi", !info.ip.isEmpty, info.ip != "192.168.4.1" {
                        connected = true
                        break
                    }
                    if info.netMode == "portal" {
                        break
                    }
                }
            }

            let msg: String
            if connected, let info = latestInfo {
                msg = "已成功连上「\(cleanSSID)」，设备 \(info.deviceName) 获取到局域网 IP：\(info.ip)"
            } else if acked {
                msg = "已将「\(cleanSSID)」写入设备，但暂未连上 WiFi（请确认密码是否正确、或该网络是否为 2.4GHz 且免网页认证）。目前仍可通过 USB 直连同步状态。"
            } else {
                msg = "串口已发送配网指令，但未收到设备确认回执，请确认设备运行的是 AINotchIsland 固件。"
            }

            let result = ESP32USBProvisionResult(
                saved: acked,
                connected: connected,
                deviceInfo: latestInfo,
                message: msg
            )

            Task { @MainActor [weak self] in
                if autoBind, let self, let info = latestInfo, !info.deviceId.isEmpty {
                    let hostToBind = connected ? info.ip : ""
                    let pinToBind = info.pairCode.isEmpty ? info.deviceId : info.pairCode
                    self.bindDevice(
                        id: info.deviceId,
                        name: info.deviceName.isEmpty ? "AINotch-\(info.deviceId)" : info.deviceName,
                        host: hostToBind.isEmpty ? nil : hostToBind,
                        pairCode: pinToBind
                    )
                    self.refreshDiscovery()
                    self.pushCurrentIfAvailable(force: true)
                }
                completion(result)
            }
        }
    }

    private nonisolated static func writeJSONLineToUSBSerial(_ payload: Data) -> String? {
        let ports = candidateUSBSerialPorts()

        for port in ports {
            let fd = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
            if fd < 0 { continue }
            defer { Darwin.close(fd) }

            configureSerialPort(fd)
            usleep(60_000)

            let written = payload.withUnsafeBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.write(fd, base, rawBuf.count)
            }
            _ = tcdrain(fd)
            if written == payload.count {
                return port
            }
        }
        return nil
    }

    private nonisolated static func configureSerialPort(_ fd: Int32) {
        var attrs = termios()
        if tcgetattr(fd, &attrs) == 0 {
            attrs.c_iflag = 0
            attrs.c_oflag = 0
            attrs.c_lflag = 0
            attrs.c_cflag = (attrs.c_cflag & ~tcflag_t(HUPCL | CSIZE | PARENB | CSTOPB)) | tcflag_t(CS8 | CREAD | CLOCAL)
            cfsetispeed(&attrs, speed_t(B115200))
            cfsetospeed(&attrs, speed_t(B115200))
            _ = tcsetattr(fd, TCSANOW, &attrs)
        }
    }

    private nonisolated static func exchangeUSBSerialLines(
        port: String,
        command: String,
        readDurationSec: TimeInterval
    ) -> [String] {
        let fd = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
        if fd < 0 { return [] }
        defer { Darwin.close(fd) }

        configureSerialPort(fd)
        usleep(120_000)

        var drainBuf = [UInt8](repeating: 0, count: 1024)
        while Darwin.read(fd, &drainBuf, drainBuf.count) > 0 {}

        let framed = "\n\(command)\n"
        if let outData = framed.data(using: .utf8) {
            _ = outData.withUnsafeBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.write(fd, base, rawBuf.count)
            }
            _ = tcdrain(fd)
        }

        let deadline = Date().addingTimeInterval(readDurationSec)
        var collected = Data()
        var readBuf = [UInt8](repeating: 0, count: 2048)
        while Date() < deadline {
            let n = Darwin.read(fd, &readBuf, readBuf.count)
            if n > 0 {
                collected.append(contentsOf: readBuf.prefix(n))
            } else {
                usleep(40_000)
            }
        }

        guard let text = String(data: collected, encoding: .utf8) else { return [] }
        return text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private nonisolated static func parseJSONObject(_ line: String) -> [String: Any]? {
        guard line.hasPrefix("{"),
              let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private nonisolated static func queryUSBDeviceInfo(port: String) -> ESP32USBDeviceInfo? {
        let statusLines = exchangeUSBSerialLines(port: port, command: "{\"cmd\":\"status\"}", readDurationSec: 1.0)
        var statusObj: [String: Any]? = nil
        for line in statusLines.reversed() {
            if let obj = parseJSONObject(line), obj["deviceId"] != nil {
                statusObj = obj
                break
            }
        }

        let pairLines = exchangeUSBSerialLines(port: port, command: "{\"cmd\":\"pair_info\"}", readDurationSec: 0.7)
        var pairObj: [String: Any]? = nil
        for line in pairLines.reversed() {
            if let obj = parseJSONObject(line), obj["pairCode"] != nil || obj["deviceId"] != nil {
                pairObj = obj
                break
            }
        }

        guard let primary = statusObj ?? pairObj else { return nil }
        let deviceId = ((primary["deviceId"] as? String) ?? (pairObj?["deviceId"] as? String) ?? "").uppercased()
        guard !deviceId.isEmpty else { return nil }

        let deviceName = (primary["deviceName"] as? String) ?? (pairObj?["deviceName"] as? String) ?? "AINotch-\(deviceId)"
        let board = (primary["board"] as? String) ?? ""
        let netMode = (primary["netMode"] as? String) ?? ""
        let ssid = (primary["ssid"] as? String) ?? ""
        let ip = (primary["ip"] as? String) ?? (pairObj?["ip"] as? String) ?? ""
        let pairCode = ((pairObj?["pairCode"] as? String) ?? (primary["pairCode"] as? String) ?? deviceId).uppercased()
        let savedWifis = (primary["savedWifis"] as? [String]) ?? []

        return ESP32USBDeviceInfo(
            port: port,
            deviceId: deviceId,
            deviceName: deviceName,
            board: board,
            netMode: netMode,
            ssid: ssid,
            ip: ip,
            pairCode: pairCode,
            savedWifis: savedWifis
        )
    }

    private nonisolated static func queryUSBWifiScan(port: String) -> [ESP32USBWifiNetwork] {
        let lines = exchangeUSBSerialLines(port: port, command: "{\"cmd\":\"wifi_scan\"}", readDurationSec: 2.8)
        for line in lines.reversed() {
            guard let obj = parseJSONObject(line) else { continue }
            let rawList = (obj["wifiScan"] as? [[String: Any]]) ?? (obj["networks"] as? [[String: Any]])
            guard let rawList else { continue }
            var bestBySSID: [String: Int] = [:]
            for item in rawList {
                guard let ssid = item["ssid"] as? String, !ssid.isEmpty else { continue }
                let rssi = (item["rssi"] as? Int) ?? -99
                if let prev = bestBySSID[ssid] {
                    bestBySSID[ssid] = max(prev, rssi)
                } else {
                    bestBySSID[ssid] = rssi
                }
            }
            return bestBySSID
                .map { ESP32USBWifiNetwork(ssid: $0.key, rssi: $0.value) }
                .sorted { $0.rssi > $1.rssi }
        }
        return []
    }

    private static func normalizeHost(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "https://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func normalizePairCode(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private nonisolated static func resolveCleanMacName() -> String {
        let raw = ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty {
            return String(raw.prefix(24))
        }
        return "Mac"
    }
}

extension ESP32HardwareBridge: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            service.delegate = self
            if !self.resolvingServices.contains(where: { $0 === service }) {
                self.resolvingServices.append(service)
            }
            service.resolve(withTimeout: 5.0)
        }
    }

    nonisolated public func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let removedName = service.name
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.resolvingServices.removeAll { $0 === service }
            self.discoveredDevices.removeAll {
                $0.serviceName == removedName || $0.name == removedName || $0.id == removedName
            }
        }
    }

    nonisolated public func netServiceDidResolveAddress(_ sender: NetService) {
        let ipv4 = Self.extractIPv4(from: sender.addresses ?? [])
        let txt = Self.parseTXTRecord(sender.txtRecordData())
        let serviceName = sender.name
        let resolvedHost = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) ?? ""
        Task { @MainActor [weak self] in
            guard let self, let ipv4 else { return }
            let devId = (txt["id"] ?? serviceName).uppercased()
            let devName = txt["name"] ?? serviceName
            let mdns = txt["host"].map { "\($0).local" } ?? (resolvedHost.isEmpty ? "ainotch.local" : resolvedHost)
            let board = txt["board"] ?? ""
            let pairReq = (txt["pair"] ?? "1") == "1"
            let isPaired = (txt["paired"] == "1")
            let device = ESP32DiscoveredDevice(
                id: devId,
                serviceName: serviceName,
                name: devName,
                host: ipv4,
                hostname: mdns,
                board: board,
                pairRequired: pairReq,
                paired: isPaired
            )

            if let idx = self.discoveredDevices.firstIndex(where: { $0.id == devId || $0.host == ipv4 }) {
                self.discoveredDevices[idx] = device
            } else {
                self.discoveredDevices.append(device)
                self.discoveredDevices.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }

            if !self.boundDeviceID.isEmpty,
               devId.caseInsensitiveCompare(self.boundDeviceID) == .orderedSame {
                self.boundDeviceName = devName
                self.pushCurrentIfAvailable(force: true)
            }
        }
    }

    private nonisolated static func parseTXTRecord(_ data: Data?) -> [String: String] {
        guard let data else { return [:] }
        let dict = NetService.dictionary(fromTXTRecord: data)
        var out: [String: String] = [:]
        for (k, v) in dict {
            if let s = String(data: v, encoding: .utf8) {
                out[k] = s
            }
        }
        return out
    }

    private nonisolated static func extractIPv4(from addresses: [Data]) -> String? {
        for data in addresses {
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let ok = data.withUnsafeBytes { rawPtr -> Bool in
                guard let addr = rawPtr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else {
                    return false
                }
                guard addr.pointee.sa_family == sa_family_t(AF_INET) else { return false }
                return getnameinfo(
                    addr,
                    socklen_t(data.count),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0
            }
            if ok {
                let ip = String(cString: hostname)
                if !ip.isEmpty && !ip.hasPrefix("127.") {
                    return ip
                }
            }
        }
        return nil
    }
}
