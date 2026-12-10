import AITrafficLightCore
import Darwin
import Foundation

public struct ESP32UsageAppItem: Equatable, Sendable {
    public let id: String       // AIApp.rawValue e.g. "antigravity", "codex", "claude"
    public let tokens: Int
    public let pct: Int         // 0..100

    public init(id: String, tokens: Int, pct: Int) {
        self.id = id
        self.tokens = tokens
        self.pct = pct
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
    public let todayCostCents: Int
    public let dailyBudget: Int
    public let codex5hPct: Int?
    public let usageApps: [ESP32UsageAppItem]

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
        todayCostCents: Int = 0,
        dailyBudget: Int = 0,
        codex5hPct: Int? = nil,
        usageApps: [ESP32UsageAppItem] = []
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
        self.todayCostCents = todayCostCents
        self.dailyBudget = dailyBudget
        self.codex5hPct = codex5hPct
        self.usageApps = usageApps
    }
}

public struct ESP32DiscoveredDevice: Equatable, Identifiable, Sendable {
    public let id: String        // Unique 4-hex suffix e.g. "A3F9" (or service name fallback)
    public let name: String      // Display name e.g. "AI-A3F9"
    public let host: String      // Resolved IPv4 e.g. "10.60.9.209"
    public let paired: Bool

    public init(id: String, name: String, host: String, paired: Bool) {
        self.id = id
        self.name = name
        self.host = host
        self.paired = paired
    }
}

/// Discovers AINotchIsland ESP32-S3 desk displays over Bonjour (`_ainotch._tcp`)
/// with 1-to-1 device binding + 4-digit pair code authentication so colleagues on shared WiFi
/// never overwrite each other's screens, plus automatic USB serial direct fallback.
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
            if isEnabled {
                pushCurrentIfAvailable(force: true)
            }
        }
    }

    @Published public var boundDeviceID: String {
        didSet {
            UserDefaults.standard.set(boundDeviceID, forKey: Self.boundDeviceIDDefaultsKey)
        }
    }

    @Published public var boundDeviceName: String {
        didSet {
            UserDefaults.standard.set(boundDeviceName, forKey: Self.boundDeviceNameDefaultsKey)
        }
    }

    @Published public var pairCode: String {
        didSet {
            let cleaned = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(cleaned, forKey: Self.pairCodeDefaultsKey)
            pairRejected = false
            if isEnabled {
                pushCurrentIfAvailable(force: true)
            }
        }
    }

    @Published public private(set) var discoveredDevices: [ESP32DiscoveredDevice] = []
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var isUSBConnected: Bool = false
    @Published public private(set) var activeUSBPort: String? = nil
    @Published public private(set) var pairRejected: Bool = false
    @Published public private(set) var lastError: String? = nil

    private static let enabledDefaultsKey = "ZhiIsle.ESP32Bridge.Enabled"
    private static let usbDirectDefaultsKey = "ZhiIsle.ESP32Bridge.USBDirectEnabled"
    private static let customHostDefaultsKey = "ZhiIsle.ESP32Bridge.CustomHost"
    private static let boundDeviceIDDefaultsKey = "ZhiIsle.ESP32Bridge.BoundDeviceID"
    private static let boundDeviceNameDefaultsKey = "ZhiIsle.ESP32Bridge.BoundDeviceName"
    private static let pairCodeDefaultsKey = "ZhiIsle.ESP32Bridge.PairCode"

    private let browser = NetServiceBrowser()
    private var resolvingServices: [NetService] = []
    private let session: URLSession
    private let serialQueue = DispatchQueue(label: "com.ainotchisland.esp32.serial", qos: .utility)
    private var heartbeatTimer: Timer?
    private var lastPayload: ESP32HardwarePayload?
    private var lastSentPayload: ESP32HardwarePayload?
    private var lastSentTarget: String = ""
    private var lastAcknowledgedPoke: Int = 0
    private var lastSentAt: Date = .distantPast
    private var inFlight = false
    private var pendingForcePush = false

    public override init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.5
        cfg.timeoutIntervalForResource = 3.0
        cfg.waitsForConnectivity = false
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
        self.boundDeviceID = UserDefaults.standard.string(forKey: Self.boundDeviceIDDefaultsKey) ?? ""
        self.boundDeviceName = UserDefaults.standard.string(forKey: Self.boundDeviceNameDefaultsKey) ?? ""
        self.pairCode = UserDefaults.standard.string(forKey: Self.pairCodeDefaultsKey) ?? ""

        super.init()
        browser.delegate = self
    }

    public var hasValidPairCode: Bool {
        let trimmed = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 4 && trimmed.allSatisfy(\.isNumber)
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

    public var consoleHostDisplay: String {
        effectiveHost ?? discoveredDevices.first?.host ?? "未绑定"
    }

    public var consoleURL: URL? {
        guard let host = effectiveHost ?? discoveredDevices.first?.host else { return nil }
        return URL(string: "http://\(host)/")
    }

    public var menuStatusTitle: String {
        if !isEnabled {
            return "ESP32 桌面副屏：已关闭"
        }
        if pairRejected {
            return "ESP32 桌面副屏：配对码已失效，请重新配对"
        }
        if isConnected {
            let label = !boundDeviceName.isEmpty ? boundDeviceName : (effectiveHost ?? "WiFi")
            return "ESP32 桌面副屏：已联动（\(label) · WiFi）"
        }
        if isUSBConnected {
            return "ESP32 桌面副屏：已联动（USB 直连）"
        }
        if !hasValidPairCode {
            if discoveredDevices.isEmpty {
                return "ESP32 桌面副屏：待配对（自动发现中）"
            }
            return "ESP32 桌面副屏：待配对（发现 \(discoveredDevices.count) 台设备）"
        }
        if let host = effectiveHost {
            let label = !boundDeviceName.isEmpty ? boundDeviceName : host
            return "ESP32 桌面副屏：连接中（\(label)）"
        }
        return "ESP32 桌面副屏：搜索已绑定设备中..."
    }

    public func bindDevice(id: String, name: String, host: String?, pairCode code: String) {
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        boundDeviceID = id
        boundDeviceName = name
        if let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            customHost = Self.normalizeHost(host)
        } else {
            customHost = ""
        }
        pairCode = cleanCode
        pairRejected = false
        if isEnabled {
            pushCurrentIfAvailable(force: true)
        }
    }

    public func unbindDevice() {
        boundDeviceID = ""
        boundDeviceName = ""
        customHost = ""
        pairCode = ""
        pairRejected = false
        isConnected = false
        lastError = nil
    }

    public func start() {
        guard isEnabled else { return }
        startDiscovery()
        startHeartbeat()
    }

    public func stop() {
        stopDiscovery()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    public func sync(payload: ESP32HardwarePayload, force: Bool = false) {
        lastPayload = payload
        guard isEnabled else { return }
        let now = Date()
        let targetKey = "\(effectiveHost ?? "usb")|\(pairCode)"
        let changed = (payload != lastSentPayload) || (targetKey != lastSentTarget)
        let heartbeatDue = now.timeIntervalSince(lastSentAt) >= 14.0
        guard force || changed || heartbeatDue else { return }
        sendPayload(payload, force: force)
    }

    public func pushCurrentIfAvailable(force: Bool = true) {
        if let payload = lastPayload {
            sync(payload: payload, force: force)
        }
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
                guard let self, self.isEnabled else { return }
                if let payload = self.lastPayload {
                    self.sendPayload(payload, force: false)
                }
            }
        }
    }

    private func buildPayloadJSON(_ payload: ESP32HardwarePayload, outboundPoke: Int, pairCode: String?) -> [String: Any] {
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
            "poke": outboundPoke,
            "ts": Int64(Date().timeIntervalSince1970),
            "usage": [
                "total": payload.todayTokens,
                "costCents": payload.todayCostCents,
                "budget": payload.dailyBudget,
                "codex5h": payload.codex5hPct ?? -1,
                "apps": payload.usageApps.prefix(4).map { item -> [String: Any] in
                    [
                        "id": item.id,
                        "tokens": item.tokens,
                        "pct": item.pct
                    ]
                }
            ] as [String: Any]
        ]
        if let pairCode, !pairCode.isEmpty {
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
        let cleanPairCode = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)

        // Only send over LAN when paired with a 4-digit owner code and a target host is known
        if hasValidPairCode, let host = effectiveHost, let url = URL(string: "http://\(host)/api/state") {
            let jsonObj = buildPayloadJSON(payload, outboundPoke: outboundPoke, pairCode: cleanPairCode)
            guard let body = try? JSONSerialization.data(withJSONObject: jsonObj) else { return }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(cleanPairCode, forHTTPHeaderField: "X-Pair-Code")
            req.httpBody = body

            inFlight = true
            let sent = payload
            let sentTarget = "\(host)|\(cleanPairCode)"
            let sentPoke = outboundPoke
            let task = session.dataTask(with: req) { [weak self] _, response, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.inFlight = false
                    if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        self.isConnected = true
                        self.isUSBConnected = false
                        self.pairRejected = false
                        self.lastError = nil
                        self.lastSentPayload = sent
                        self.lastSentTarget = sentTarget
                        self.lastSentAt = Date()
                        if sentPoke != 0 {
                            self.lastAcknowledgedPoke = sentPoke
                        }
                    } else if let http = response as? HTTPURLResponse, http.statusCode == 403 {
                        self.isConnected = false
                        self.pairRejected = true
                        self.lastError = "配对码不匹配或已被重置"
                        self.tryUSBDirectFallback(payload: sent, outboundPoke: sentPoke)
                    } else {
                        self.isConnected = false
                        if let error {
                            self.lastError = error.localizedDescription
                        }
                        self.tryUSBDirectFallback(payload: sent, outboundPoke: sentPoke)
                    }

                    let latestTarget = "\(self.effectiveHost ?? "usb")|\(self.pairCode)"
                    let needsFollowUp = self.pendingForcePush ||
                        (self.lastPayload != nil && (self.lastPayload != sent || latestTarget != sentTarget))
                    self.pendingForcePush = false
                    if needsFollowUp, let latest = self.lastPayload, self.isEnabled, !self.pairRejected {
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
        var data = Data([0x0A]) // Leading '\n' clears any partial line buffer on CH340C
        data.append(jsonData)
        data.append(0x0A) // Trailing '\n'

        let sent = payload
        let sentPoke = outboundPoke
        let sentTarget = "\(effectiveHost ?? "usb")|\(pairCode)"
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

    private nonisolated static func writeJSONLineToUSBSerial(_ payload: Data) -> String? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/dev") else {
            return nil
        }
        let ports = entries
            .filter { $0.hasPrefix("cu.usbserial-") || $0.hasPrefix("cu.wchusbserial") }
            .sorted()
            .map { "/dev/\($0)" }

        for port in ports {
            let fd = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
            if fd < 0 { continue }
            defer { Darwin.close(fd) }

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
            usleep(60_000) // Allow CH340C UART baud config to settle before writing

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

    private static func normalizeHost(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "https://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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
            self.discoveredDevices.removeAll { $0.name == removedName || $0.id == removedName }
        }
    }

    nonisolated public func netServiceDidResolveAddress(_ sender: NetService) {
        let ipv4 = Self.extractIPv4(from: sender.addresses ?? [])
        let txt = Self.parseTXTRecord(sender.txtRecordData())
        let serviceName = sender.name
        Task { @MainActor [weak self] in
            guard let self, let ipv4 else { return }
            let devId = txt["id"] ?? serviceName
            let devName = txt["name"] ?? serviceName
            let isPaired = (txt["paired"] == "1")
            let device = ESP32DiscoveredDevice(id: devId, name: devName, host: ipv4, paired: isPaired)

            if let idx = self.discoveredDevices.firstIndex(where: { $0.id == devId || $0.host == ipv4 }) {
                self.discoveredDevices[idx] = device
            } else {
                self.discoveredDevices.append(device)
                self.discoveredDevices.sort { $0.name < $1.name }
            }

            // If this is our bound device, immediately push latest state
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
