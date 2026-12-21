import Darwin
import Foundation

public enum ClaudeHookError: LocalizedError, Equatable {
    case unreadableSettings(String)
    case invalidJSONFormat
    case invalidHooksStructure(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableSettings(let detail):
            return "无法读取 ~/.claude/settings.json（未修改原文件）：\(detail)"
        case .invalidJSONFormat:
            return "~/.claude/settings.json 不是合法 JSON（含注释、尾逗号或语法错误），已安全中止，未改动原文件"
        case .invalidHooksStructure(let field):
            return "~/.claude/settings.json 中 \(field) 结构非预期，已安全中止，未改动原文件"
        }
    }
}

public final class ClaudeHookManager {
    public static let reporterScriptName = "claude-hook-reporter.sh"
    public static let eventsFileName = "claude-hook-events.jsonl"
    public static let pendingApprovalsDirName = "pending-approvals"
    public static let backupFileName = "settings.json.backup"
    private static let hookEvents = [
        "UserPromptSubmit",
        "PermissionRequest",
        "PostToolUse",
        "Notification",
        "Stop",
        "SessionEnd"
    ]

    public let settingsURL: URL
    public let supportDirectory: URL

    public static func defaultSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("AITrafficLight", isDirectory: true)
    }

    public static func defaultHookEventsURL() -> URL {
        defaultSupportDirectory().appendingPathComponent(eventsFileName, isDirectory: false)
    }

    public static func defaultPendingApprovalsURL() -> URL {
        defaultSupportDirectory().appendingPathComponent(pendingApprovalsDirName, isDirectory: true)
    }

    /// Writes an allow/deny decision file consumed by an active Claude Code `PermissionRequest` hook.
    /// Returns true if a live pending request (<60s old) was matched and signaled.
    public static func writeRemoteDecision(
        sessionId: String?,
        allow: Bool,
        pendingDir: URL = ClaudeHookManager.defaultPendingApprovalsURL()
    ) -> Bool {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: pendingDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        let now = Date().timeIntervalSince1970
        let pendingFiles = items.filter { $0.lastPathComponent.hasSuffix(".pending.json") }

        var chosenId: String?
        if let sid = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty {
            let safeId = sid.replacingOccurrences(of: "/", with: "_")
            let exact = pendingDir.appendingPathComponent("\(safeId).pending.json")
            if fm.fileExists(atPath: exact.path) {
                chosenId = safeId
            }
        }
        if chosenId == nil {
            let newest = pendingFiles
                .compactMap { url -> (String, TimeInterval)? in
                    let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
                    guard now - mtime <= 65.0 else { return nil }
                    let base = url.lastPathComponent.replacingOccurrences(of: ".pending.json", with: "")
                    return (base, mtime)
                }
                .sorted { $0.1 > $1.1 }
                .first
            chosenId = newest?.0
        }

        guard let targetId = chosenId, !targetId.isEmpty else {
            return false
        }
        let payload: [String: Any] = [
            "decision": allow ? "allow" : "deny",
            "message": allow ? "" : "用户在 ESP32 桌面副屏拒绝了此操作",
            "ts": now
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return false
        }
        let decisionURL = pendingDir.appendingPathComponent("\(targetId).decision.json")
        let tmpURL = pendingDir.appendingPathComponent(".\(targetId).decision.tmp.\(UUID().uuidString)")
        do {
            try data.write(to: tmpURL, options: .atomic)
            _ = try? fm.removeItem(at: decisionURL)
            try fm.moveItem(at: tmpURL, to: decisionURL)
            return true
        } catch {
            _ = try? fm.removeItem(at: tmpURL)
            return false
        }
    }

    public func ensureReporterScriptUpToDate() {
        guard isInstalled() else { return }
        if let existing = try? String(contentsOf: reporterScriptURL, encoding: .utf8),
           existing.contains("PENDING_DIR=") && existing.contains("hookSpecificOutput") {
            return
        }
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try? writeReporterScript()
    }

    public init(
        settingsURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json", isDirectory: false),
        supportDirectory: URL = ClaudeHookManager.defaultSupportDirectory()
    ) {
        self.settingsURL = settingsURL
        self.supportDirectory = supportDirectory
    }

    public var reporterScriptURL: URL {
        supportDirectory.appendingPathComponent(Self.reporterScriptName, isDirectory: false)
    }

    public var hookEventsURL: URL {
        supportDirectory.appendingPathComponent(Self.eventsFileName, isDirectory: false)
    }

    public var backupSettingsURL: URL {
        supportDirectory.appendingPathComponent(Self.backupFileName, isDirectory: false)
    }

    public var hookCommand: String {
        let escaped = reporterScriptURL.path.replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    public func isInstalled() -> Bool {
        guard let rawData = try? Data(contentsOf: settingsURL),
              let json = try? JSONSerialization.jsonObject(with: stripUTF8BOM(rawData)) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else {
            return false
        }
        let marker = Self.reporterScriptName
        for eventName in Self.hookEvents {
            guard let groups = hooks[eventName] as? [[String: Any]] else {
                return false
            }
            let hasMarker = groups.contains { group in
                let innerHooks = (group["hooks"] as? [[String: Any]]) ?? []
                return innerHooks.contains { ($0["command"] as? String)?.contains(marker) == true }
            }
            if !hasMarker {
                return false
            }
        }
        return true
    }

    public func install() throws {
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try withHookLock {
            let loaded = try loadExistingSettingsForMutation()
            var root = loaded.root
            var hooks: [String: Any] = [:]
            if let existingHooks = root["hooks"] {
                guard let dict = existingHooks as? [String: Any] else {
                    throw ClaudeHookError.invalidHooksStructure("hooks")
                }
                hooks = dict
            }

            let marker = Self.reporterScriptName
            for eventName in Self.hookEvents {
                var groups: [[String: Any]] = []
                if let existingGroups = hooks[eventName] {
                    guard let typedGroups = existingGroups as? [[String: Any]] else {
                        throw ClaudeHookError.invalidHooksStructure("hooks.\(eventName)")
                    }
                    groups = typedGroups
                }

                let alreadyPresent = groups.contains { group in
                    let inner = (group["hooks"] as? [[String: Any]]) ?? []
                    return inner.contains { ($0["command"] as? String)?.contains(marker) == true }
                }
                if !alreadyPresent {
                    let entry: [String: Any] = [
                        "hooks": [
                            [
                                "type": "command",
                                "command": hookCommand,
                                "timeout": 3
                            ]
                        ]
                    ]
                    groups.append(entry)
                }
                hooks[eventName] = groups
            }

            root["hooks"] = hooks

            try writeReporterScript()
            if loaded.existed, let rawData = loaded.rawData {
                try writeDataAtomically(rawData, to: backupSettingsURL, mode: 0o600)
            }
            try writeSettingsJSON(root, targetPermissions: loaded.permissions)
        }
    }

    public func uninstall() throws {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else {
            return
        }
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try withHookLock {
            let loaded = try loadExistingSettingsForMutation()
            var root = loaded.root
            guard let existingHooks = root["hooks"] else {
                return
            }
            guard var hooks = existingHooks as? [String: Any] else {
                throw ClaudeHookError.invalidHooksStructure("hooks")
            }

            let marker = Self.reporterScriptName
            for eventName in Array(hooks.keys) {
                guard var groups = hooks[eventName] as? [[String: Any]] else { continue }
                groups = groups.compactMap { group in
                    guard var inner = group["hooks"] as? [[String: Any]] else { return group }
                    inner.removeAll { ($0["command"] as? String)?.contains(marker) == true }
                    if inner.isEmpty {
                        return nil
                    }
                    var updated = group
                    updated["hooks"] = inner
                    return updated
                }
                if groups.isEmpty {
                    hooks.removeValue(forKey: eventName)
                } else {
                    hooks[eventName] = groups
                }
            }

            if hooks.isEmpty {
                root.removeValue(forKey: "hooks")
            } else {
                root["hooks"] = hooks
            }

            if loaded.existed, let rawData = loaded.rawData {
                try writeDataAtomically(rawData, to: backupSettingsURL, mode: 0o600)
            }
            try writeSettingsJSON(root, targetPermissions: loaded.permissions)
            try? FileManager.default.removeItem(at: reporterScriptURL)
        }
    }

    private func loadExistingSettingsForMutation() throws -> (root: [String: Any], existed: Bool, rawData: Data?, permissions: Int?) {
        let path = settingsURL.path
        var st = stat()
        let existsAsLink = (lstat(path, &st) == 0)
        let exists = FileManager.default.fileExists(atPath: path)

        if !exists {
            if existsAsLink {
                throw ClaudeHookError.unreadableSettings("目标配置文件为无效符号链接")
            }
            return ([:], false, nil, nil)
        }

        let resolvedPath = settingsURL.resolvingSymlinksInPath().path
        let permissions = (try? FileManager.default.attributesOfItem(atPath: resolvedPath)[.posixPermissions] as? NSNumber)?.intValue

        let rawData: Data
        do {
            rawData = try Data(contentsOf: settingsURL)
        } catch {
            throw ClaudeHookError.unreadableSettings(error.localizedDescription)
        }

        let cleaned = stripUTF8BOM(rawData)
        if let text = String(data: cleaned, encoding: .utf8),
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ([:], true, rawData, permissions)
        }

        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: cleaned, options: [])
        } catch {
            throw ClaudeHookError.invalidJSONFormat
        }
        guard let root = parsed as? [String: Any] else {
            throw ClaudeHookError.invalidJSONFormat
        }
        return (root, true, rawData, permissions)
    }

    private func stripUTF8BOM(_ data: Data) -> Data {
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
            return data.subdata(in: 3..<data.count)
        }
        return data
    }

    private func withHookLock<T>(_ body: () throws -> T) throws -> T {
        let lockPath = supportDirectory.appendingPathComponent(".settings.lock", isDirectory: false).path
        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, mode_t(0o600))
        if fd >= 0 {
            var fl = Darwin.flock()
            fl.l_type = Int16(F_WRLCK)
            fl.l_whence = Int16(SEEK_SET)
            fl.l_start = 0
            fl.l_len = 0
            _ = Darwin.fcntl(fd, F_SETLKW, &fl)
            defer {
                fl.l_type = Int16(F_UNLCK)
                _ = Darwin.fcntl(fd, F_SETLK, &fl)
                _ = Darwin.close(fd)
            }
            return try body()
        }
        return try body()
    }

    private func writeReporterScript() throws {
        let eventsPath = hookEventsURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let pendingPath = supportDirectory.appendingPathComponent(Self.pendingApprovalsDirName, isDirectory: true)
            .path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/usr/bin/env bash
        set -u
        EVENTS_FILE='\(eventsPath)'
        PENDING_DIR='\(pendingPath)'
        mkdir -p "$(dirname "$EVENTS_FILE")" "$PENDING_DIR"
        /usr/bin/python3 -I -c '
        import json, os, sys, time
        raw = sys.stdin.read()
        if not raw.strip():
            sys.exit(0)
        try:
            d = json.loads(raw)
        except Exception:
            sys.exit(0)
        ev = d.get("hook_event_name") or ""
        sid = d.get("session_id") or ""
        tool = d.get("tool_name") or ""
        t_in = d.get("tool_input") or {}
        summary = ""
        if isinstance(t_in, dict):
            for k in ("command", "file_path", "path", "pattern", "url", "query"):
                v = t_in.get(k)
                if isinstance(v, str) and v.strip():
                    summary = " ".join(v.strip().split())[:56]
                    break
        out = {
            "ts": time.time(),
            "event": ev,
            "session_id": sid,
            "cwd": d.get("cwd") or "",
            "notification_type": d.get("notification_type") or "",
            "tool_name": tool,
            "tool_summary": summary,
        }
        path = sys.argv[1]
        pdir = sys.argv[2]
        if sid:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as f:
                f.write(json.dumps(out, ensure_ascii=False) + "\\n")
            try:
                if os.path.getsize(path) > 262144:
                    with open(path, "r", encoding="utf-8", errors="ignore") as rf:
                        lines = rf.readlines()[-400:]
                    tmp = path + ".tmp"
                    tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                    with os.fdopen(tfd, "w", encoding="utf-8") as wf:
                        wf.writelines(lines)
                    os.replace(tmp, path)
            except Exception:
                pass
        if ev == "PermissionRequest" and sid:
            safe_id = sid.replace("/", "_")
            pfile = os.path.join(pdir, safe_id + ".pending.json")
            dfile = os.path.join(pdir, safe_id + ".decision.json")
            try:
                if os.path.exists(dfile):
                    os.unlink(dfile)
            except Exception:
                pass
            try:
                pfd = os.open(pfile, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                with os.fdopen(pfd, "w", encoding="utf-8") as pf:
                    pf.write(json.dumps(out, ensure_ascii=False))
            except Exception:
                sys.exit(0)
            deadline = time.time() + 55.0
            try:
                while time.time() < deadline:
                    if os.path.exists(dfile):
                        try:
                            with open(dfile, "r", encoding="utf-8") as df:
                                dec = json.load(df)
                        except Exception:
                            dec = {}
                        try:
                            os.unlink(dfile)
                        except Exception:
                            pass
                        behavior = "allow" if dec.get("decision") == "allow" else "deny"
                        resp = {
                            "hookSpecificOutput": {
                                "hookEventName": "PermissionRequest",
                                "decision": {"behavior": behavior}
                            }
                        }
                        if behavior == "deny":
                            resp["hookSpecificOutput"]["decision"]["message"] = dec.get("message") or "Denied from ESP32 desk screen"
                        sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\\n")
                        sys.stdout.flush()
                        break
                    time.sleep(0.15)
            finally:
                try:
                    if os.path.exists(pfile):
                        os.unlink(pfile)
                except Exception:
                    pass
        ' "$EVENTS_FILE" "$PENDING_DIR" 2>/dev/null || true
        """
        try writeDataAtomically(Data(script.utf8), to: reporterScriptURL, mode: 0o755)
    }

    private func writeSettingsJSON(_ root: [String: Any], targetPermissions: Int?) throws {
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        let mode = mode_t((targetPermissions ?? 0o600) & 0o777)
        let targetURL = FileManager.default.fileExists(atPath: settingsURL.path)
            ? settingsURL.resolvingSymlinksInPath()
            : settingsURL
        try writeDataAtomically(data, to: targetURL, mode: mode)
    }

    private func writeDataAtomically(_ data: Data, to targetURL: URL, mode: mode_t) throws {
        let dir = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let tmpURL = dir.appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)", isDirectory: false)
        let tmpPath = tmpURL.path
        let fd = Darwin.open(tmpPath, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var cleanupTmp = true
        defer {
            if cleanupTmp {
                _ = Darwin.unlink(tmpPath)
            }
        }

        _ = Darwin.fchmod(fd, mode)
        let writeOK: Bool = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var remaining = rawBuf.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                remaining -= written
                offset += written
            }
            return true
        }
        let writeErr = errno
        let syncOK = (Darwin.fsync(fd) == 0)
        _ = Darwin.close(fd)

        guard writeOK && syncOK else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(writeErr))
        }

        guard Darwin.rename(tmpPath, targetURL.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        cleanupTmp = false
    }
}
