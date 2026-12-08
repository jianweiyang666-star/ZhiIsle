import AppKit
import ApplicationServices
import Foundation

public enum AntigravityAccessibilityJumper {
    public static func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public static func matchesConversationURL(_ rawURL: String, conversationId: String) -> Bool {
        let trimmedTarget = conversationId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else { return false }

        let pathComponents: [String]
        if let url = URL(string: rawURL) {
            pathComponents = url.pathComponents
        } else {
            let beforeQuery = rawURL.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawURL
            let beforeFragment = beforeQuery.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? beforeQuery
            pathComponents = beforeFragment.split(separator: "/").map(String.init)
        }

        let cleaned = pathComponents
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "/" }

        guard cleaned.count >= 2 else { return false }
        for index in 0..<(cleaned.count - 1) {
            if cleaned[index].caseInsensitiveCompare("c") == .orderedSame,
               cleaned[index + 1].caseInsensitiveCompare(trimmedTarget) == .orderedSame {
                return true
            }
        }
        return false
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
    public static func focusConversation(id: String, title: String) -> Bool {
        guard let app = runningAntigravityApp() else {
            return false
        }
        return focusConversation(pid: app.processIdentifier, id: id, title: title)
    }

    public static func focusConversation(pid: pid_t, id: String, title: String) -> Bool {
        guard isTrusted() else {
            return false
        }

        let windows = resolveCandidateWindows(for: pid)
        guard !windows.isEmpty else {
            return false
        }

        var exactMatch: (window: AXUIElement, link: AXUIElement)?
        var fallbackMatch: (window: AXUIElement, link: AXUIElement)?
        let deadline = Date().addingTimeInterval(0.45)

        for window in windows {
            if Date() >= deadline || exactMatch != nil { break }
            var visited = 0

            func walk(_ el: AXUIElement, depth: Int) {
                if exactMatch != nil || depth > 36 || visited > 6000 || Date() >= deadline { return }
                visited += 1

                if attrString(el, kAXRoleAttribute) == "AXLink" {
                    let urlStr = attrString(el, kAXURLAttribute)
                    if !urlStr.isEmpty && matchesConversationURL(urlStr, conversationId: id) {
                        exactMatch = (window, el)
                        return
                    }

                    if fallbackMatch == nil && !title.isEmpty {
                        var candidateTitle = attrString(el, kAXDescriptionAttribute)
                        if candidateTitle.isEmpty {
                            candidateTitle = attrString(el, kAXTitleAttribute)
                        }
                        if candidateTitle.isEmpty {
                            candidateTitle = firstStaticTextValue(in: el)
                        }
                        if !candidateTitle.isEmpty && titleMatches(candidate: candidateTitle, target: title) {
                            fallbackMatch = (window, el)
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

        guard let target = exactMatch ?? fallbackMatch else {
            return false
        }

        _ = AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)
        _ = AXUIElementPerformAction(target.link, "AXScrollToVisible" as CFString)
        return AXUIElementPerformAction(target.link, kAXPressAction as CFString) == .success
    }

    @MainActor
    public static func runningAntigravityApp() -> NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications
        if let exact = apps.first(where: { $0.bundleIdentifier == "com.google.antigravity" }) {
            return exact
        }
        return apps.first(where: { $0.bundleIdentifier?.hasPrefix("com.google.antigravity") == true })
    }

    private static func resolveCandidateWindows(for pid: pid_t) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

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

    private static func firstStaticTextValue(in el: AXUIElement) -> String {
        for child in childrenOf(el) {
            if attrString(child, kAXRoleAttribute) == kAXStaticTextRole as String {
                let value = attrString(child, kAXValueAttribute)
                if !value.isEmpty {
                    return value
                }
            }
        }
        return ""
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
        guard AXUIElementCopyAttributeValue(el, key as CFString, &ref) == .success, let ref else {
            return ""
        }
        if let str = ref as? String {
            return str.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let url = ref as? URL {
            return url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private static func normalizeTitle(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
