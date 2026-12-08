import AppKit
import ApplicationServices
import Foundation

public final class CodexAccessibilityMonitor: @unchecked Sendable {
    public enum SidebarItemStatus: Equatable, Sendable {
        case needsInput(reason: String)
        case running
        case normal
    }

    public struct SidebarThreadSnapshot: Equatable, Sendable {
        public let title: String
        public let status: SidebarItemStatus

        public init(title: String, status: SidebarItemStatus) {
            self.title = title
            self.status = status
        }
    }

    private let lock = NSLock()
    private var enabledManualAXPids: Set<pid_t> = []
    private var activeNeedsInputStamps: [String: TimeInterval] = [:]
    private var runningSince: [String: TimeInterval] = [:]
    private var cloudFinishedStamps: [String: TimeInterval] = [:]
    private var lastNonEmptySnapshots: [SidebarThreadSnapshot] = []
    private var lastNonEmptySnapshotsAt: Date?
    private let snapshotCacheTTL: TimeInterval = 600.0

    public init() {}

    public static func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @MainActor
    public static func requestPermissionPrompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func classifySidebarLabels(_ labels: [String]) -> SidebarItemStatus {
        let joined = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !joined.isEmpty else { return .normal }

        let needsInputPatterns = [
            "需要用户输入", "等待输入", "等待审批", "需要审批", "需要确认", "等待确认",
            "needs user input", "waiting for input", "needs approval", "waiting for approval",
            "needs confirmation", "awaiting input", "requires approval"
        ]
        for label in joined {
            let lower = label.lowercased()
            if needsInputPatterns.contains(where: { lower.contains($0) }) {
                return .needsInput(reason: label)
            }
        }

        let runningPatterns = [
            "正在运行", "进行中", "正在思考", "执行中",
            "running", "in progress", "thinking", "working"
        ]
        for label in joined {
            let lower = label.lowercased()
            if runningPatterns.contains(where: { lower.contains($0) }) {
                return .running
            }
        }

        return .normal
    }

    public func poll(existingCodexConversations: [ObservedConversation], now: Date = Date()) -> [ObservedConversation] {
        guard Self.isTrusted() else {
            return existingCodexConversations
        }
        let isCodexRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.openai.codex" }
        guard isCodexRunning else {
            lock.lock()
            lastNonEmptySnapshots.removeAll()
            lastNonEmptySnapshotsAt = nil
            lock.unlock()
            return existingCodexConversations
        }

        if let snapshots = readCodexSidebarSnapshots(), !snapshots.isEmpty {
            lock.lock()
            lastNonEmptySnapshots = snapshots
            lastNonEmptySnapshotsAt = now
            lock.unlock()
            return merge(existingCodexConversations: existingCodexConversations, sidebarSnapshots: snapshots, now: now)
        }

        lock.lock()
        let isFresh = lastNonEmptySnapshotsAt.map { now.timeIntervalSince($0) <= snapshotCacheTTL } ?? false
        let cached = isFresh ? lastNonEmptySnapshots : []
        if !isFresh {
            lastNonEmptySnapshots.removeAll()
        }
        lock.unlock()
        guard !cached.isEmpty else {
            return existingCodexConversations
        }
        return merge(existingCodexConversations: existingCodexConversations, sidebarSnapshots: cached, now: now)
    }

    public func merge(
        existingCodexConversations: [ObservedConversation],
        sidebarSnapshots: [SidebarThreadSnapshot],
        now: Date = Date()
    ) -> [ObservedConversation] {
        let nowTs = now.timeIntervalSince1970
        var merged = existingCodexConversations

        var indexByTitle: [String: Int] = [:]
        for (idx, item) in merged.enumerated() {
            let norm = Self.normalizeTitle(item.title)
            if indexByTitle[norm] == nil {
                indexByTitle[norm] = idx
            }
        }

        var seenTitles = Set<String>()

        lock.lock()
        defer { lock.unlock() }

        for snap in sidebarSnapshots {
            let normTitle = Self.normalizeTitle(snap.title)
            guard !normTitle.isEmpty else { continue }
            guard seenTitles.insert(normTitle).inserted else { continue }

            if let existingIdx = indexByTitle[normTitle] {
                let existing = merged[existingIdx]
                switch snap.status {
                case .needsInput(let reason):
                    let stamp = activeNeedsInputStamps[normTitle] ?? nowTs
                    activeNeedsInputStamps[normTitle] = stamp
                    runningSince.removeValue(forKey: normTitle)
                    cloudFinishedStamps.removeValue(forKey: normTitle)

                    if case .needsInput = existing.rawStatus {
                        // Keep more specific local rollout status if already red
                    } else {
                        merged[existingIdx] = ObservedConversation(
                            app: .codex,
                            conversationId: existing.conversationId,
                            title: existing.title,
                            subtitle: reason,
                            rawStatus: .needsInput(reason: reason, stamp: stamp),
                            updatedAt: Date(timeIntervalSince1970: stamp),
                            projectName: existing.projectName
                        )
                    }

                case .running:
                    activeNeedsInputStamps.removeValue(forKey: normTitle)
                    if runningSince[normTitle] == nil {
                        runningSince[normTitle] = nowTs
                    }
                    cloudFinishedStamps.removeValue(forKey: normTitle)

                    if case .idle = existing.rawStatus {
                        merged[existingIdx] = ObservedConversation(
                            app: .codex,
                            conversationId: existing.conversationId,
                            title: existing.title,
                            subtitle: "正在执行任务",
                            rawStatus: .running,
                            updatedAt: now,
                            projectName: existing.projectName
                        )
                    }

                case .normal:
                    activeNeedsInputStamps.removeValue(forKey: normTitle)
                    runningSince.removeValue(forKey: normTitle)
                }
                continue
            }

            // Sidebar thread not present in local SQLite (typically a Codex Cloud ☁️ thread)
            switch snap.status {
            case .needsInput(let reason):
                let stamp = activeNeedsInputStamps[normTitle] ?? nowTs
                activeNeedsInputStamps[normTitle] = stamp
                runningSince.removeValue(forKey: normTitle)
                cloudFinishedStamps.removeValue(forKey: normTitle)

                merged.append(ObservedConversation(
                    app: .codex,
                    conversationId: "ax:\(snap.title)",
                    title: snap.title,
                    subtitle: "云端 · \(reason)",
                    rawStatus: .needsInput(reason: "云端 · \(reason)", stamp: stamp),
                    updatedAt: Date(timeIntervalSince1970: stamp),
                    projectName: "云端"
                ))

            case .running:
                activeNeedsInputStamps.removeValue(forKey: normTitle)
                if runningSince[normTitle] == nil {
                    runningSince[normTitle] = nowTs
                }
                cloudFinishedStamps.removeValue(forKey: normTitle)

                merged.append(ObservedConversation(
                    app: .codex,
                    conversationId: "ax:\(snap.title)",
                    title: snap.title,
                    subtitle: "云端 · 正在执行",
                    rawStatus: .running,
                    updatedAt: now,
                    projectName: "云端"
                ))

            case .normal:
                activeNeedsInputStamps.removeValue(forKey: normTitle)
                if let startedAt = runningSince[normTitle] {
                    let finishedAt = cloudFinishedStamps[normTitle] ?? nowTs
                    cloudFinishedStamps[normTitle] = finishedAt
                    if nowTs - finishedAt < 3.0 {
                        merged.append(ObservedConversation(
                            app: .codex,
                            conversationId: "ax:\(snap.title)",
                            title: snap.title,
                            subtitle: "云端 · 正在收尾",
                            rawStatus: .running,
                            updatedAt: Date(timeIntervalSince1970: max(startedAt, finishedAt)),
                            projectName: "云端"
                        ))
                    } else {
                        runningSince.removeValue(forKey: normTitle)
                        merged.append(ObservedConversation(
                            app: .codex,
                            conversationId: "ax:\(snap.title)",
                            title: snap.title,
                            subtitle: "云端 · 已完成，待查看",
                            rawStatus: .completed(stamp: finishedAt),
                            updatedAt: Date(timeIntervalSince1970: finishedAt),
                            projectName: "云端"
                        ))
                    }
                } else if let finishedAt = cloudFinishedStamps[normTitle], nowTs - finishedAt < 24 * 3600 {
                    merged.append(ObservedConversation(
                        app: .codex,
                        conversationId: "ax:\(snap.title)",
                        title: snap.title,
                        subtitle: "云端 · 已完成，待查看",
                        rawStatus: .completed(stamp: finishedAt),
                        updatedAt: Date(timeIntervalSince1970: finishedAt),
                        projectName: "云端"
                    ))
                }
            }
        }

        // Clean up active trackers for items no longer in the sidebar and stale 24h entries
        for key in Array(activeNeedsInputStamps.keys) where !seenTitles.contains(key) {
            activeNeedsInputStamps.removeValue(forKey: key)
        }
        let expiryCutoff = nowTs - 24 * 3600
        cloudFinishedStamps = cloudFinishedStamps.filter { $0.value > expiryCutoff }
        runningSince = runningSince.filter { $0.value > expiryCutoff }

        return merged
    }

    public static func titleMatches(candidate: String, target: String) -> Bool {
        let normCandidate = normalizeTitle(candidate).lowercased()
        let normTarget = normalizeTitle(target).lowercased()
        guard !normCandidate.isEmpty, !normTarget.isEmpty else { return false }
        if normCandidate == normTarget {
            return true
        }
        if normCandidate.count >= 8 && normTarget.count >= 8 {
            return normTarget.hasPrefix(normCandidate) || normCandidate.hasPrefix(normTarget)
        }
        return false
    }

    @MainActor
    public static func focusSidebarConversation(titled targetTitle: String) -> Bool {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.openai.codex" }) else {
            return false
        }
        return focusSidebarConversation(pid: app.processIdentifier, titled: targetTitle)
    }

    public static func focusSidebarConversation(pid: pid_t, titled targetTitle: String) -> Bool {
        guard isTrusted() else {
            return false
        }
        let windows = resolveCandidateWindows(for: pid, enableManualAX: true)
        guard !windows.isEmpty else {
            return false
        }

        let targetNorm = normalizeTitle(targetTitle).lowercased()
        var exactMatch: (window: AXUIElement, button: AXUIElement)?
        var fallbackMatch: (window: AXUIElement, button: AXUIElement)?
        let deadline = Date().addingTimeInterval(0.45)

        for window in windows {
            if Date() >= deadline || exactMatch != nil { break }
            var visited = 0

            func walk(_ el: AXUIElement, depth: Int) {
                if exactMatch != nil || depth > 36 || visited > 4000 || Date() >= deadline { return }
                visited += 1

                let sub = attrString(el, kAXSubroleAttribute)
                if sub == "AXApplicationGroup" {
                    let (title, button) = extractGroupTitleAndButton(el)
                    if let title, let button {
                        if normalizeTitle(title).lowercased() == targetNorm {
                            exactMatch = (window, button)
                            return
                        }
                        if fallbackMatch == nil && titleMatches(candidate: title, target: targetTitle) {
                            fallbackMatch = (window, button)
                        }
                    }
                    return
                }

                for child in childrenOf(el) {
                    if Date() >= deadline || exactMatch != nil { break }
                    walk(child, depth: depth + 1)
                }
            }

            walk(window, depth: 0)
        }

        guard let target = exactMatch ?? fallbackMatch else { return false }
        _ = AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)
        _ = AXUIElementPerformAction(target.button, "AXScrollToVisible" as CFString)
        return AXUIElementPerformAction(target.button, kAXPressAction as CFString) == .success
    }

    private func readCodexSidebarSnapshots() -> [SidebarThreadSnapshot]? {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.openai.codex" }) else {
            return nil
        }
        let pid = app.processIdentifier
        let shouldEnableAX: Bool
        lock.lock()
        shouldEnableAX = !enabledManualAXPids.contains(pid)
        if shouldEnableAX {
            enabledManualAXPids.insert(pid)
        }
        lock.unlock()

        guard let mainWin = Self.resolveMainWindow(for: pid, enableManualAX: shouldEnableAX) else {
            lock.lock()
            enabledManualAXPids.remove(pid)
            lock.unlock()
            return nil
        }

        var snapshots: [SidebarThreadSnapshot] = []
        var visited = 0
        let deadline = Date().addingTimeInterval(0.40)

        func walk(_ el: AXUIElement, depth: Int) {
            if depth > 36 || visited > 4000 || Date() >= deadline { return }
            visited += 1

            if Self.attrString(el, kAXSubroleAttribute) == "AXApplicationGroup" {
                if let snap = Self.parseSidebarGroup(el, deadline: deadline) {
                    snapshots.append(snap)
                }
                return
            }

            for child in Self.childrenOf(el) {
                if Date() >= deadline { break }
                walk(child, depth: depth + 1)
            }
        }

        walk(mainWin, depth: 0)
        if snapshots.isEmpty {
            lock.lock()
            enabledManualAXPids.remove(pid)
            lock.unlock()
        }
        return snapshots
    }

    private static func resolveMainWindow(for pid: pid_t, enableManualAX: Bool) -> AXUIElement? {
        resolveCandidateWindows(for: pid, enableManualAX: enableManualAX).first
    }

    private static func resolveCandidateWindows(for pid: pid_t, enableManualAX: Bool) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        if enableManualAX {
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }

        var candidates: [AXUIElement] = []
        func appendUnique(_ el: AXUIElement) {
            if !candidates.contains(where: { CFEqual($0, el) }) {
                candidates.append(el)
            }
        }

        for attr in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, attr as CFString, &ref) == .success,
               let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() {
                appendUnique(ref as! AXUIElement)
            }
        }

        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement] {
            let standard = windows.filter { attrString($0, kAXSubroleAttribute) == kAXStandardWindowSubrole as String }
            let others = windows.filter { attrString($0, kAXSubroleAttribute) != kAXStandardWindowSubrole as String }
            for w in standard + others {
                appendUnique(w)
            }
        }
        return candidates
    }

    private static func parseSidebarGroup(_ group: AXUIElement, deadline: Date) -> SidebarThreadSnapshot? {
        let actionButtons: Set<String> = [
            "置顶聊天", "取消置顶聊天", "归档聊天",
            "Pin chat", "Unpin chat", "Archive chat", "Unarchive chat"
        ]
        var titleCandidate = attrString(group, kAXTitleAttribute)
        var statusLabels: [String] = []
        var visited = 0

        func collect(_ el: AXUIElement, depth: Int) {
            guard depth <= 16, visited < 64, Date() < deadline else { return }
            visited += 1
            let role = attrString(el, kAXRoleAttribute)
            let title = attrString(el, kAXTitleAttribute)
            let value = attrString(el, kAXValueAttribute)

            if role == kAXButtonRole as String, !title.isEmpty, !actionButtons.contains(title) {
                if titleCandidate.isEmpty {
                    titleCandidate = title
                } else if normalizeTitle(title) != normalizeTitle(titleCandidate) {
                    statusLabels.append(title)
                }
            } else if role == kAXStaticTextRole as String, !value.isEmpty {
                if normalizeTitle(value) != normalizeTitle(titleCandidate) {
                    statusLabels.append(value)
                }
            }

            for child in childrenOf(el) {
                guard visited < 64, Date() < deadline else { break }
                collect(child, depth: depth + 1)
            }
        }

        collect(group, depth: 0)
        let cleanedTitle = titleCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTitle.isEmpty else { return nil }
        let status = classifySidebarLabels(statusLabels)
        return SidebarThreadSnapshot(title: cleanedTitle, status: status)
    }

    private static func extractGroupTitleAndButton(_ group: AXUIElement) -> (String?, AXUIElement?) {
        let actionButtons: Set<String> = [
            "置顶聊天", "取消置顶聊天", "归档聊天",
            "Pin chat", "Unpin chat", "Archive chat", "Unarchive chat"
        ]
        var titleCandidate = attrString(group, kAXTitleAttribute)
        var primaryButton: AXUIElement?

        var visited = 0
        func collect(_ el: AXUIElement, depth: Int) {
            if depth > 16 || visited > 200 || primaryButton != nil { return }
            visited += 1
            let role = attrString(el, kAXRoleAttribute)
            let title = attrString(el, kAXTitleAttribute)
            if role == kAXButtonRole as String, !title.isEmpty, !actionButtons.contains(title) {
                if primaryButton == nil {
                    primaryButton = el
                }
                if titleCandidate.isEmpty {
                    titleCandidate = title
                }
                return
            }
            for child in childrenOf(el) {
                collect(child, depth: depth + 1)
            }
        }

        collect(group, depth: 0)
        let cleaned = titleCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? nil : cleaned, primaryButton)
    }

    private static func childrenOf(_ el: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let arr = ref as? [AXUIElement] else {
            return []
        }
        return arr
    }

    private static func attrString(_ el: AXUIElement, _ key: String) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, key as CFString, &ref) == .success,
              let str = ref as? String else {
            return ""
        }
        return str.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeTitle(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
