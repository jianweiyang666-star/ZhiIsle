import AppKit
import ApplicationServices
import Foundation

public enum TaskRemoteDecision: String, Sendable {
    case approve
    case deny
    case jump
}

public enum TaskRemoteActionResult: Equatable, Sendable {
    case approvedViaClaudeHook
    case deniedViaClaudeHook
    case clickedAXButton(String)
    case jumpedToApp(String)
    case noTargetFound
}

public enum TaskRemoteActionExecutor {
    private static let axQueue = DispatchQueue(label: "com.ainotchisland.remote-confirm", qos: .userInitiated)

    /// Executes a remote approval, denial, or window-jump requested from the ESP32 desk screen.
    /// - Claude Code CLI: resolves directly via official `PermissionRequest` hook decision file (zero focus steal).
    /// - Antigravity / Codex / Claude Desktop / Cursor / WorkBuddy: brings the exact conversation forward
    ///   and (for approve/deny when Accessibility is trusted) clicks the matching confirmation AXButton.
    @MainActor
    public static func execute(
        decision: TaskRemoteDecision,
        task: TaskItem?,
        fallbackAppName: String = "",
        fallbackTaskKey: String = "",
        completion: (@MainActor (TaskRemoteActionResult) -> Void)? = nil
    ) {
        let inferredClaude = (task?.app == .claude)
            || fallbackTaskKey.lowercased().hasPrefix("claude:")
            || fallbackAppName.lowercased().contains("claude")

        // 1. Claude Code CLI background hook decision (fastest, 100% reliable, works in background)
        if decision != .jump, inferredClaude {
            let sid = task?.conversationId
                ?? (fallbackTaskKey.hasPrefix("claude:") ? String(fallbackTaskKey.dropFirst("claude:".count)) : nil)
            if ClaudeHookManager.writeRemoteDecision(sessionId: sid, allow: decision == .approve) {
                completion?(decision == .approve ? .approvedViaClaudeHook : .deniedViaClaudeHook)
                return
            }
        }

        guard let task else {
            completion?(.noTargetFound)
            return
        }

        // 2. Always bring the target app & conversation to the front
        AppJumper.jump(to: task)

        if decision == .jump {
            completion?(.jumpedToApp(task.app.displayName))
            return
        }

        // 3. GUI Auto-Confirm via macOS Accessibility (Antigravity / Codex / Claude Desktop / Cursor / WorkBuddy)
        guard AXIsProcessTrusted() else {
            completion?(.jumpedToApp(task.app.displayName))
            return
        }

        let targetApp = task.app
        axQueue.asyncAfter(deadline: .now() + 0.34) {
            let clicked = attemptAXButtonPress(for: targetApp, approve: decision == .approve)
            Task { @MainActor in
                if let label = clicked {
                    completion?(.clickedAXButton(label))
                } else {
                    completion?(.jumpedToApp(targetApp.displayName))
                }
            }
        }
    }

    private static func resolveTargetPID(for app: AIApp) -> pid_t? {
        let running = NSWorkspace.shared.runningApplications
        let bundleCandidates: [String]
        let nameHints: [String]

        switch app {
        case .antigravity:
            bundleCandidates = ["com.google.antigravity", "com.google.Antigravity"]
            nameHints = ["antigravity"]
        case .codex:
            bundleCandidates = ["com.openai.codex"]
            nameHints = ["codex"]
        case .claude:
            bundleCandidates = ["com.anthropic.claudefordesktop"]
            nameHints = ["claude"]
        case .cursor:
            bundleCandidates = ["com.todesktop.230313mzl4w4u92"]
            nameHints = ["cursor"]
        case .workBuddy:
            bundleCandidates = ["com.tencent.workbuddy.mac"]
            nameHints = ["workbuddy"]
        case .qwenWork:
            bundleCandidates = ["cn.qwenwork.desktop.mac"]
            nameHints = ["qwenwork"]
        case .openCode:
            bundleCandidates = ["ai.opencode.desktop", "dev.opencode.desktop", "sh.opencode.desktop"]
            nameHints = ["opencode"]
        case .cline:
            bundleCandidates = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"]
            nameHints = ["code", "cursor"]
        }

        if let hit = running.first(where: { r in
            guard let bid = r.bundleIdentifier else { return false }
            return bundleCandidates.contains(where: { $0.caseInsensitiveCompare(bid) == .orderedSame })
        }) {
            return hit.processIdentifier
        }
        if let hit = running.first(where: { r in
            let lname = (r.localizedName ?? "").lowercased()
            return nameHints.contains(where: { lname.contains($0) })
        }) {
            return hit.processIdentifier
        }
        return nil
    }

    private static func attemptAXButtonPress(for app: AIApp, approve: Bool) -> String? {
        guard let pid = resolveTargetPID(for: app) else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)

        var windows: [AXUIElement] = []
        if let focused = copyElementAttr(axApp, kAXFocusedWindowAttribute) {
            windows.append(focused)
        }
        if let mainWin = copyElementAttr(axApp, kAXMainWindowAttribute),
           !windows.contains(where: { CFEqual($0, mainWin) }) {
            windows.append(mainWin)
        }
        for w in copyElementArrayAttr(axApp, kAXWindowsAttribute).prefix(2) {
            if !windows.contains(where: { CFEqual($0, w) }) {
                windows.append(w)
            }
        }
        guard !windows.isEmpty else { return nil }

        let deadline = Date().addingTimeInterval(0.55)
        var bestCandidate: (score: Int, label: String, element: AXUIElement)?

        for win in windows {
            if Date() >= deadline { break }
            let winFrame = copyFrame(win)
            var visited = 0

            func walk(_ el: AXUIElement, depth: Int) {
                if depth > 34 || visited > 4500 || Date() >= deadline { return }
                visited += 1

                let role = copyStringAttr(el, kAXRoleAttribute)
                if role == "AXButton" {
                    if isEnabled(el) {
                        let rawLabel = buttonLabel(el)
                        if !rawLabel.isEmpty {
                            let score = scoreButton(
                                label: rawLabel,
                                frame: copyFrame(el),
                                winFrame: winFrame,
                                approve: approve
                            )
                            if score > 0, (bestCandidate == nil || score > bestCandidate!.score) {
                                bestCandidate = (score, rawLabel, el)
                            }
                        }
                    }
                    return
                }

                for child in copyElementArrayAttr(el, kAXChildrenAttribute) {
                    if Date() >= deadline { break }
                    walk(child, depth: depth + 1)
                }
            }

            walk(win, depth: 0)
            if bestCandidate != nil { break }
        }

        guard let picked = bestCandidate else { return nil }
        let err = AXUIElementPerformAction(picked.element, kAXPressAction as CFString)
        return (err == .success) ? picked.label : nil
    }

    private static func scoreButton(
        label: String,
        frame: CGRect?,
        winFrame: CGRect?,
        approve: Bool
    ) -> Int {
        let norm = label
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !norm.isEmpty, norm.count <= 42 else { return 0 }

        // Avoid window titlebar traffic lights & tiny top toolbar controls
        if let f = frame, let wf = winFrame {
            if f.width < 22 || f.height < 16 { return 0 }
            if f.minY < wf.minY + 44 { return 0 }
        }

        let approveExact: [String] = [
            "allow", "allow once", "allow this conversation", "allow for this session",
            "approve", "accept", "accept all", "run", "run command", "proceed",
            "confirm", "yes", "continue",
            "允许", "仅此次允许", "仅本次允许", "批准", "确认", "同意", "运行", "执行", "接受", "继续"
        ]
        let approveForbidden: [String] = [
            "deny", "reject", "cancel", "decline", "don't", "dont", "disallow", "always allow",
            "delete", "remove", "close", "quit", "stop", "reset",
            "拒绝", "取消", "不允许", "删除", "关闭", "停止"
        ]
        let denyExact: [String] = [
            "deny", "reject", "decline", "don't allow", "dont allow", "cancel",
            "拒绝", "不允许", "驳回", "取消"
        ]

        var baseScore = 0
        if approve {
            if approveForbidden.contains(where: { norm.contains($0) }) { return 0 }
            if approveExact.contains(norm) {
                baseScore = 100
            } else if approveExact.contains(where: { norm.hasPrefix($0 + " ") || norm.hasPrefix($0 + "(") || norm.hasPrefix($0 + "（") }) {
                baseScore = 82
            } else {
                return 0
            }
        } else {
            if denyExact.contains(norm) {
                baseScore = 100
            } else if denyExact.contains(where: { norm.hasPrefix($0 + " ") }) {
                baseScore = 80
            } else {
                return 0
            }
        }

        // Prefer buttons in the main chat/composer pane rather than the left navigation sidebar
        if let f = frame, let wf = winFrame, wf.width > 640 {
            if f.minX > wf.minX + 210 {
                baseScore += 18
            } else {
                baseScore -= 25
            }
            // Prefer lower half where interactive approval cards usually appear
            if f.midY > wf.minY + wf.height * 0.35 {
                baseScore += 8
            }
        }
        return baseScore
    }

    private static func buttonLabel(_ el: AXUIElement) -> String {
        let title = copyStringAttr(el, kAXTitleAttribute)
        if !title.isEmpty { return title }
        let desc = copyStringAttr(el, kAXDescriptionAttribute)
        if !desc.isEmpty { return desc }
        let val = copyStringAttr(el, kAXValueAttribute)
        if !val.isEmpty { return val }
        for child in copyElementArrayAttr(el, kAXChildrenAttribute).prefix(4) {
            let role = copyStringAttr(child, kAXRoleAttribute)
            if role == "AXStaticText" {
                let text = copyStringAttr(child, kAXValueAttribute)
                if !text.isEmpty { return text }
            }
        }
        return ""
    }

    private static func isEnabled(_ el: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &ref) == .success else {
            return true
        }
        return (ref as? Bool) ?? true
    }

    private static func copyStringAttr(_ el: AXUIElement, _ attr: String) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
              let s = ref as? String else {
            return ""
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func copyElementAttr(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
              let ref,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return (ref as! AXUIElement)
    }

    private static func copyElementArrayAttr(_ el: AXUIElement, _ attr: String) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
              let arr = ref as? [AXUIElement] else {
            return []
        }
        return arr
    }

    private static func copyFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }
}
