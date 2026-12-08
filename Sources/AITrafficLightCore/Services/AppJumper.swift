import AppKit
import Foundation

public enum AppJumper {
    private static let axJumpQueue = DispatchQueue(label: "com.ainotchisland.ax-jump", qos: .userInitiated)

    /// Returns the native deep-link URL when supported by the target desktop app.
    /// Antigravity and Codex Cloud (`ax:`) conversations use Accessibility sidebar navigation instead.
    public static func deepLinkURL(for task: TaskItem) -> URL? {
        let id = task.conversationId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }

        switch task.app {
        case .codex:
            if id.hasPrefix("ax:") {
                return nil
            }
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            return URL(string: "codex://threads/\(encoded)")

        case .claude:
            if matchesRegex(id, pattern: #"^local_[A-Za-z0-9-]{1,64}$"#) {
                let encoded = urlQueryValue(id)
                let route = (task.state == .red)
                    ? "claude://code/needs-input?session=\(encoded)&source=desktop_action"
                    : "claude://code/continue?session=\(encoded)&source=desktop_action"
                return URL(string: route)
            }
            if matchesRegex(id, pattern: #"^(cse|session)_[A-Za-z0-9_-]+$"#) {
                let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
                return URL(string: "claude://code/\(encoded)")
            }
            if matchesRegex(id, pattern: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#) {
                let encoded = urlQueryValue(id)
                return URL(string: "claude://resume?session=\(encoded)")
            }
            return URL(string: "claude://code/continue?session=last&source=desktop_action")

        case .workBuddy:
            let segmentCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
            guard let encoded = id.addingPercentEncoding(withAllowedCharacters: segmentCharacters) else { return nil }
            return URL(string: "workbuddy://chat/\(encoded)")

        case .antigravity, .cursor, .qwenWork, .openCode, .cline:
            return nil
        }
    }

    /// Opens the target desktop app and navigates to the exact conversation.
    /// Intentionally does NOT mark the task as read; the user marks read manually.
    @MainActor
    public static func jump(to task: TaskItem) {
        switch task.app {
        case .codex:
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.openai.codex" })
            let alreadyActive = running?.isActive ?? false
            let runningPid = running?.processIdentifier

            if task.conversationId.hasPrefix("ax:") {
                let targetTitle = String(task.conversationId.dropFirst(3))
                activateApp(runningApp: running, bundlePaths: ["/Applications/Codex.app"])
                focusWithRetry(alreadyActive: alreadyActive) {
                    let pid = runningPid ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.openai.codex" })?.processIdentifier
                    guard let pid else { return false }
                    return CodexAccessibilityMonitor.focusSidebarConversation(pid: pid, titled: targetTitle)
                }
                return
            }

            let opened = deepLinkURL(for: task).map { NSWorkspace.shared.open($0) } ?? false
            activateApp(runningApp: running, bundlePaths: ["/Applications/Codex.app"])
            if !opened {
                let targetTitle = task.title
                focusWithRetry(alreadyActive: alreadyActive) {
                    let pid = runningPid ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.openai.codex" })?.processIdentifier
                    guard let pid else { return false }
                    return CodexAccessibilityMonitor.focusSidebarConversation(pid: pid, titled: targetTitle)
                }
            }

        case .claude:
            if let url = deepLinkURL(for: task) {
                _ = NSWorkspace.shared.open(url)
            }
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.anthropic.claudefordesktop" })
            activateApp(runningApp: running, bundlePaths: ["/Applications/Claude.app"])

        case .workBuddy:
            if let url = deepLinkURL(for: task), NSWorkspace.shared.open(url) {
                return
            }
            let bundleID = "com.tencent.workbuddy.mac"
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID })
            let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path ?? "/Applications/WorkBuddy.app"
            activateApp(runningApp: running, bundlePaths: [path])

        case .cursor:
            let bundleID = "com.todesktop.230313mzl4w4u92"
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID })
            let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path ?? "/Applications/Cursor.app"
            activateApp(runningApp: running, bundlePaths: [path])

        case .qwenWork:
            let bundleID = "cn.qwenwork.desktop.mac"
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID })
            let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path ?? "/Applications/QwenWorkCN.app"
            activateApp(runningApp: running, bundlePaths: [path])

        case .openCode:
            let desktopBundleIds = ["ai.opencode.desktop", "dev.opencode.desktop", "sh.opencode.desktop"]
            if let running = NSWorkspace.shared.runningApplications.first(where: { app in
                guard let bid = app.bundleIdentifier else { return false }
                return desktopBundleIds.contains(bid) || bid.lowercased().contains("opencode")
            }) {
                activateApp(runningApp: running, bundlePaths: [])
                return
            }
            if FileManager.default.fileExists(atPath: "/Applications/OpenCode.app") {
                activateApp(runningApp: nil, bundlePaths: ["/Applications/OpenCode.app"])
                return
            }
            // Fallback to active terminal emulator for OpenCode CLI sessions
            let terminalIds = [
                "com.mitchellh.ghostty",
                "dev.warp.Warp-Stable",
                "com.googlecode.iterm2",
                "net.kovidgoyal.kitty",
                "org.alacritty",
                "com.apple.Terminal"
            ]
            if let term = NSWorkspace.shared.runningApplications.first(where: { app in
                guard let bid = app.bundleIdentifier else { return false }
                return terminalIds.contains(bid)
            }) {
                activateApp(runningApp: term, bundlePaths: [])
            }

        case .cline:
            // conversationId carries host prefix: "code:...", "cursor:...", "code-insiders:..."
            let hostPrefix = task.conversationId.split(separator: ":").first.map(String.init) ?? "code"
            let targetBundleID: String
            let fallbackPath: String
            switch hostPrefix {
            case "cursor":
                targetBundleID = "com.todesktop.230313mzl4w4u92"
                fallbackPath = "/Applications/Cursor.app"
            case "code-insiders":
                targetBundleID = "com.microsoft.VSCodeInsiders"
                fallbackPath = "/Applications/Visual Studio Code - Insiders.app"
            default:
                targetBundleID = "com.microsoft.VSCode"
                fallbackPath = "/Applications/Visual Studio Code.app"
            }
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == targetBundleID })
            let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: targetBundleID)?.path ?? fallbackPath
            activateApp(runningApp: running, bundlePaths: [path])

        case .antigravity:
            let running = AntigravityAccessibilityJumper.runningAntigravityApp()
            let alreadyActive = running?.isActive ?? false
            let runningPid = running?.processIdentifier
            activateApp(runningApp: running, bundlePaths: ["/Applications/Antigravity.app", "/Applications/Antigravity IDE.app"])
            let targetId = task.conversationId
            let targetTitle = task.title
            focusWithRetry(alreadyActive: alreadyActive) {
                let pid = runningPid ?? NSWorkspace.shared.runningApplications.first(where: {
                    $0.bundleIdentifier == "com.google.antigravity" || $0.bundleIdentifier?.hasPrefix("com.google.antigravity") == true
                })?.processIdentifier
                guard let pid else { return false }
                return AntigravityAccessibilityJumper.focusConversation(pid: pid, id: targetId, title: targetTitle)
            }
        }
    }

    @MainActor
    private static func focusWithRetry(
        alreadyActive: Bool,
        action: @escaping @Sendable () -> Bool
    ) {
        let firstDelay: TimeInterval = alreadyActive ? 0.02 : 0.15
        let retryDelay: TimeInterval = alreadyActive ? 0.22 : 0.45
        axJumpQueue.asyncAfter(deadline: .now() + firstDelay) {
            if action() { return }
            axJumpQueue.asyncAfter(deadline: .now() + (retryDelay - firstDelay)) {
                _ = action()
            }
        }
    }

    @MainActor
    private static func activateApp(runningApp: NSRunningApplication?, bundlePaths: [String]) {
        if let runningApp {
            _ = runningApp.activate()
            return
        }
        for path in bundlePaths where FileManager.default.fileExists(atPath: path) {
            let appURL = URL(fileURLWithPath: path)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in }
            return
        }
    }

    private static func matchesRegex(_ value: String, pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    private static func urlQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
