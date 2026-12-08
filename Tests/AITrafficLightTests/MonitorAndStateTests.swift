import Foundation
import SQLite3
import Testing
@testable import AITrafficLightCore

struct MonitorAndStateTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aitl-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test
    func stateStoreBaselineAndManualMarkReadLifecycle() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("state.json")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let store = StateStore(storageURL: storeURL, initialNow: t0)

        // 1. Historical completed chat (before baseline) should NOT flood green
        let oldCompleted = ObservedConversation(
            app: .codex,
            conversationId: "old-1",
            title: "Old chat",
            subtitle: "",
            rawStatus: .completed(stamp: t0.timeIntervalSince1970 - 120),
            updatedAt: t0.addingTimeInterval(-120)
        )
        #expect(store.reconcile(observed: [oldCompleted]).isEmpty)

        // 2. Running conversation -> Yellow, then Completed -> Green
        let activeRunning = ObservedConversation(
            app: .antigravity,
            conversationId: "run-1",
            title: "Active chat",
            subtitle: "",
            rawStatus: .running,
            updatedAt: t0
        )
        let yellowTasks = store.reconcile(observed: [activeRunning])
        #expect(yellowTasks.count == 1)
        #expect(yellowTasks.first?.state == .yellow)

        let nowCompleted = ObservedConversation(
            app: .antigravity,
            conversationId: "run-1",
            title: "Active chat",
            subtitle: "",
            rawStatus: .completed(stamp: t0.timeIntervalSince1970 + 15),
            updatedAt: t0.addingTimeInterval(15)
        )
        let greenTasks = store.reconcile(observed: [nowCompleted])
        #expect(greenTasks.count == 1)
        #expect(greenTasks.first?.state == .green)

        // 3. Re-reconcile without markRead keeps Green visible (e.g. after jump)
        let stillGreen = store.reconcile(observed: [nowCompleted])
        #expect(stillGreen.count == 1)
        #expect(stillGreen.first?.state == .green)

        // 4. Reloading StateStore from disk preserves Green until explicitly marked read
        let reloadedStore = StateStore(storageURL: storeURL, initialNow: t0.addingTimeInterval(30))
        let persistedGreen = reloadedStore.reconcile(observed: [nowCompleted])
        #expect(persistedGreen.count == 1)
        #expect(persistedGreen.first?.state == .green)

        // 5. Explicit markRead clears Green
        reloadedStore.markRead(task: persistedGreen[0], now: t0.addingTimeInterval(40))
        #expect(reloadedStore.reconcile(observed: [nowCompleted]).isEmpty)

        // 6. New turn completed later triggers Green again
        let nextTurnCompleted = ObservedConversation(
            app: .antigravity,
            conversationId: "run-1",
            title: "Active chat",
            subtitle: "",
            rawStatus: .completed(stamp: t0.timeIntervalSince1970 + 90),
            updatedAt: t0.addingTimeInterval(90)
        )
        let greenAgain = reloadedStore.reconcile(observed: [nextTurnCompleted])
        #expect(greenAgain.count == 1)
        #expect(greenAgain.first?.state == .green)
    }

    @Test
    func stateStoreRedDismissalAndRetrigger() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = StateStore(storageURL: tempDir.appendingPathComponent("state.json"), initialNow: Date(timeIntervalSince1970: 1000))
        let redObs = ObservedConversation(
            app: .claude,
            conversationId: "c-1",
            title: "Claude Permission",
            subtitle: "等待权限审批",
            rawStatus: .needsInput(reason: "等待权限审批", stamp: 1010),
            updatedAt: Date(timeIntervalSince1970: 1010)
        )
        let first = store.reconcile(observed: [redObs])
        #expect(first.first?.state == .red)

        store.markRead(task: first[0], now: Date(timeIntervalSince1970: 1012))
        #expect(store.reconcile(observed: [redObs]).isEmpty)

        let redObs2 = ObservedConversation(
            app: .claude,
            conversationId: "c-1",
            title: "Claude Permission",
            subtitle: "等待权限审批",
            rawStatus: .needsInput(reason: "等待权限审批", stamp: 1020),
            updatedAt: Date(timeIntervalSince1970: 1020)
        )
        #expect(store.reconcile(observed: [redObs2]).first?.state == .red)
    }

    @Test
    func antigravityTranscriptDetection() {
        let askLines = [
            #"{"step_index":9,"type":"GENERIC","status":"DONE"}"#,
            #"{"step_index":10,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question"}]}"#
        ]
        #expect(AntigravityMonitor.detectWaitingInTranscript(lines: askLines) == "等待你选择/回答")

        let doneLines = [
            #"{"step_index":10,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question"}]}"#,
            #"{"step_index":11,"type":"USER_INPUT","status":"DONE"}"#,
            #"{"step_index":12,"type":"PLANNER_RESPONSE","status":"DONE"}"#
        ]
        #expect(AntigravityMonitor.detectWaitingInTranscript(lines: doneLines) == nil)
    }

    @Test
    func codexRolloutTailParsing() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let recentMtime = now.timeIntervalSince1970 - 5

        let runningLines = [
            #"{"timestamp":"2026-12-04T05:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-12-04T05:00:02Z","type":"event_msg","payload":{"type":"item_completed"}}"#
        ]
        let r1 = CodexMonitor.parseRolloutTail(lines: runningLines, fileMtime: recentMtime, now: now, fallbackUpdatedAt: recentMtime)
        #expect(r1.status == .running)

        let waitingLines = [
            #"{"timestamp":"2026-12-04T05:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-12-04T05:00:03Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","call_id":"call_1"}}"#
        ]
        let r2 = CodexMonitor.parseRolloutTail(lines: waitingLines, fileMtime: recentMtime, now: now, fallbackUpdatedAt: recentMtime)
        if case .needsInput = r2.status {} else {
            Issue.record("Expected needsInput, got \(r2.status)")
        }

        let completedLines = [
            #"{"timestamp":"2026-12-04T05:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-12-04T05:00:10Z","type":"event_msg","payload":{"type":"task_complete"}}"#
        ]
        // Settled >= 3s -> completed
        let settledNow = DateParsing.parse("2026-12-04T05:00:15Z")!
        let r3 = CodexMonitor.parseRolloutTail(lines: completedLines, fileMtime: settledNow.timeIntervalSince1970 - 5, now: settledNow, fallbackUpdatedAt: recentMtime)
        if case .completed = r3.status {} else {
            Issue.record("Expected completed, got \(r3.status)")
        }

        // Within 3s settle window -> stays running
        let unsettledNow = DateParsing.parse("2026-12-04T05:00:11Z")!
        let r3Unsettled = CodexMonitor.parseRolloutTail(lines: completedLines, fileMtime: unsettledNow.timeIntervalSince1970 - 1, now: unsettledNow, fallbackUpdatedAt: recentMtime)
        #expect(r3Unsettled.status == .running)

        // Active work after task_complete -> stays running
        let postCompleteWork = completedLines + [
            #"{"timestamp":"2026-12-04T05:00:12Z","type":"response_item","payload":{"type":"function_call","name":"js","call_id":"call_2"}}"#
        ]
        let r3PostWork = CodexMonitor.parseRolloutTail(lines: postCompleteWork, fileMtime: settledNow.timeIntervalSince1970 - 3, now: settledNow, fallbackUpdatedAt: recentMtime)
        #expect(r3PostWork.status == .running)

        let abortedLines = [
            #"{"timestamp":"2026-12-04T05:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-12-04T05:00:10Z","type":"event_msg","payload":{"type":"turn_aborted"}}"#
        ]
        let r4 = CodexMonitor.parseRolloutTail(lines: abortedLines, fileMtime: recentMtime, now: now, fallbackUpdatedAt: recentMtime)
        if case .idle = r4.status {} else {
            Issue.record("Expected idle, got \(r4.status)")
        }
    }

    @Test
    func claudeSessionAndHookParsing() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let recentMtime = now.timeIntervalSince1970 - 10

        let askLines = [
            #"{"type":"custom-title","customTitle":"Fix Auth Flow"}"#,
            #"{"type":"assistant","timestamp":"2026-12-04T05:00:00Z","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"AskUserQuestion"}]}}"#
        ]
        let parsedAsk = ClaudeMonitor.parseSessionTail(lines: askLines, fileMtime: recentMtime, now: now)
        #expect(parsedAsk.title == "Fix Auth Flow")
        if case .needsInput = parsedAsk.status {} else {
            Issue.record("Expected needsInput, got \(parsedAsk.status)")
        }

        let doneLines = [
            #"{"type":"assistant","timestamp":"2026-12-04T05:00:00Z","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Done"}]}}"#,
            #"{"type":"system","subtype":"stop_hook_summary","timestamp":"2026-12-04T05:00:01Z"}"#
        ]
        let parsedDone = ClaudeMonitor.parseSessionTail(lines: doneLines, fileMtime: recentMtime, now: now)
        if case .completed = parsedDone.status {} else {
            Issue.record("Expected completed, got \(parsedDone.status)")
        }

        let hookPerm = ClaudeHookEvent(
            ts: recentMtime + 5,
            event: "PermissionRequest",
            sessionId: "s-1",
            cwd: "/tmp/proj",
            notificationType: nil,
            toolName: "Bash"
        )
        let resolvedHook = ClaudeMonitor.statusFromHookEvent(hookPerm)
        if case .needsInput(let reason, _) = resolvedHook.status {
            #expect(reason.contains("Bash"))
        } else {
            Issue.record("Expected needsInput from hook")
        }
    }

    @Test
    func claudeHookManagerPreservesExistingSettings() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let initialJSON = """
        {
          "env": {
            "FOO": "bar"
          },
          "skipWorkflowUsageWarning": true
        }
        """
        try initialJSON.write(to: settingsURL, atomically: true, encoding: .utf8)

        let manager = ClaudeHookManager(settingsURL: settingsURL, supportDirectory: tempDir.appendingPathComponent("support"))
        #expect(!manager.isInstalled())

        try manager.install()
        #expect(manager.isInstalled())

        let dataAfterInstall = try Data(contentsOf: settingsURL)
        let objAfterInstall = try JSONSerialization.jsonObject(with: dataAfterInstall) as? [String: Any]
        #expect((objAfterInstall?["env"] as? [String: String])?["FOO"] == "bar")
        #expect(objAfterInstall?["skipWorkflowUsageWarning"] as? Bool == true)

        try manager.uninstall()
        #expect(!manager.isInstalled())
        let dataAfterUninstall = try Data(contentsOf: settingsURL)
        let objAfterUninstall = try JSONSerialization.jsonObject(with: dataAfterUninstall) as? [String: Any]
        #expect((objAfterUninstall?["env"] as? [String: String])?["FOO"] == "bar")
    }

    @Test
    func largeCodexRolloutExpandsPast64KBAndStaysRunning() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rolloutURL = tempDir.appendingPathComponent("large-rollout.jsonl")
        var content = #"{"timestamp":"2026-12-04T05:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"# + "\n"
        content += #"{"timestamp":"2026-12-04T05:00:02Z","type":"response_item","payload":{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"Working"}]}}"# + "\n"
        let filler = String(repeating: "x", count: 4096)
        for i in 0..<30 {
            content += #"{"timestamp":"2026-12-04T05:01:00Z","type":"response_item","payload":{"type":"function_call","name":"js","call_id":"c_\#(i)"}}"# + "\n"
            content += #"{"timestamp":"2026-12-04T05:01:01Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c_\#(i)","output":"\#(filler)"}}"# + "\n"
        }
        try content.write(to: rolloutURL, atomically: true, encoding: .utf8)

        let reader = TailFileReader()
        let (lines, mtime) = reader.readTailLinesUntilMatch(
            atPath: rolloutURL.path,
            initialBytes: 65_536,
            maxBytes: 16_777_216,
            matchAnyOf: ["\"task_started\"", "\"task_complete\"", "\"turn_aborted\""]
        )
        let now = Date(timeIntervalSince1970: (mtime ?? Date().timeIntervalSince1970) + 2)
        let parsed = CodexMonitor.parseRolloutTail(
            lines: lines,
            fileMtime: mtime ?? now.timeIntervalSince1970,
            now: now,
            fallbackUpdatedAt: now.timeIntervalSince1970
        )
        #expect(parsed.status == .running)
    }

    @Test
    func antigravityPendingToolCallStaysRunning() {
        let pendingToolLines = [
            #"{"step_index":15,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command"}]}"#
        ]
        let state = AntigravityMonitor.detectActiveOrWaitingInTranscript(lines: pendingToolLines, fileMtime: nil, now: Date())
        #expect(state == .running)
    }

    @Test
    func stateStoreGreenToRunningShowsOnlyYellow() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let store = StateStore(storageURL: tempDir.appendingPathComponent("state.json"), initialNow: t0)

        let completed = ObservedConversation(
            app: .codex,
            conversationId: "thread-1",
            title: "Thread 1",
            subtitle: "",
            rawStatus: .completed(stamp: t0.timeIntervalSince1970 + 10),
            updatedAt: t0.addingTimeInterval(10)
        )
        let greenOnly = store.reconcile(observed: [completed])
        #expect(greenOnly.count == 1)
        #expect(greenOnly[0].state == .green)

        let runningAgain = ObservedConversation(
            app: .codex,
            conversationId: "thread-1",
            title: "Thread 1",
            subtitle: "正在执行任务",
            rawStatus: .running,
            updatedAt: t0.addingTimeInterval(20)
        )
        let yellowOnly = store.reconcile(observed: [runningAgain])
        #expect(yellowOnly.count == 1)
        #expect(yellowOnly[0].state == .yellow)
    }

    @Test
    func codexAsyncUserInputStaysRedAfterAcceptedAckUntilUserReplies() {
        let now = DateParsing.parse("2026-12-04T06:00:20Z")!
        let mtime = now.timeIntervalSince1970 - 2

        let asyncPromptActive = [
            #"{"timestamp":"2026-12-04T06:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-12-04T06:00:02Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","call_id":"call_async_1"}}"#,
            #"{"timestamp":"2026-12-04T06:00:02Z","type":"response_item","payload":{"type":"function_call_output","call_id":"call_async_1","output":"{\"accepted\":true}"}}"#,
            #"{"timestamp":"2026-12-04T06:00:05Z","type":"response_item","payload":{"type":"function_call","name":"spawn_agent","call_id":"call_sub_1"}}"#
        ]
        let rRed = CodexMonitor.parseRolloutTail(lines: asyncPromptActive, fileMtime: mtime, now: now, fallbackUpdatedAt: mtime)
        if case .needsInput = rRed.status {} else {
            Issue.record("Expected needsInput after accepted ack, got \(rRed.status)")
        }

        let afterUserReply = asyncPromptActive + [
            #"{"timestamp":"2026-12-04T06:00:12Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Option 2"}]}}"#
        ]
        let rYellow = CodexMonitor.parseRolloutTail(lines: afterUserReply, fileMtime: mtime, now: now, fallbackUpdatedAt: mtime)
        #expect(rYellow.status == .running)

        let afterComplete = asyncPromptActive + [
            #"{"timestamp":"2026-12-04T06:00:15Z","type":"event_msg","payload":{"type":"task_complete"}}"#
        ]
        let rGreen = CodexMonitor.parseRolloutTail(lines: afterComplete, fileMtime: mtime, now: now, fallbackUpdatedAt: mtime)
        if case .completed = rGreen.status {} else {
            Issue.record("Expected completed after task_complete, got \(rGreen.status)")
        }
    }

    @Test
    func antigravityPlanFeedbackAndClaudeNotificationNeedInput() {
        let feedbackLines = [
            #"{"step_index":20,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"write_file","arguments":{"ArtifactMetadata":{"RequestFeedback":true}}}]}"#,
            #"{"step_index":21,"type":"GENERIC","status":"DONE"}"#
        ]
        let agyState = AntigravityMonitor.detectActiveOrWaitingInTranscript(lines: feedbackLines, fileMtime: nil, now: Date())
        #expect(agyState == .needsInput(reason: "等待你确认计划"))

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let recentMtime = now.timeIntervalSince1970 - 5
        let exitPlanLines = [
            #"{"type":"assistant","timestamp":"2026-12-04T05:00:00Z","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"ExitPlanMode"}]}}"#
        ]
        let claudePlan = ClaudeMonitor.parseSessionTail(lines: exitPlanLines, fileMtime: recentMtime, now: now)
        if case .needsInput = claudePlan.status {} else {
            Issue.record("Expected needsInput for ExitPlanMode, got \(claudePlan.status)")
        }

        let hookElicit = ClaudeHookEvent(
            ts: recentMtime + 2,
            event: "Notification",
            sessionId: "s-2",
            cwd: "/tmp/proj",
            notificationType: "elicitation_dialog",
            toolName: nil
        )
        let resolvedElicit = ClaudeMonitor.statusFromHookEvent(hookElicit)
        if case .needsInput = resolvedElicit.status {} else {
            Issue.record("Expected needsInput for elicitation_dialog")
        }
    }

    @Test
    func codexAccessibilitySidebarClassificationAndCloudMerge() {
        #expect(CodexAccessibilityMonitor.classifySidebarLabels(["需要用户输入"]) == .needsInput(reason: "需要用户输入"))
        #expect(CodexAccessibilityMonitor.classifySidebarLabels(["等待审批"]) == .needsInput(reason: "等待审批"))
        #expect(CodexAccessibilityMonitor.classifySidebarLabels(["Needs user input"]) == .needsInput(reason: "Needs user input"))
        #expect(CodexAccessibilityMonitor.classifySidebarLabels(["正在运行"]) == .running)
        #expect(CodexAccessibilityMonitor.classifySidebarLabels(["其他无关文字"]) == .normal)

        let monitor = CodexAccessibilityMonitor()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let localIdle = ObservedConversation(
            app: .codex,
            conversationId: "local-123",
            title: "创建skill市场页面HTML原型",
            subtitle: "",
            rawStatus: .idle(stamp: now.timeIntervalSince1970 - 100),
            updatedAt: now.addingTimeInterval(-100)
        )

        let sidebar = [
            CodexAccessibilityMonitor.SidebarThreadSnapshot(
                title: "创建skill市场页面HTML原型",
                status: .needsInput(reason: "需要用户输入")
            ),
            CodexAccessibilityMonitor.SidebarThreadSnapshot(
                title: "介绍云端功能用途",
                status: .needsInput(reason: "需要用户输入")
            )
        ]

        let merged = monitor.merge(existingCodexConversations: [localIdle], sidebarSnapshots: sidebar, now: now)
        #expect(merged.count == 2)

        // Local thread upgraded to Red while preserving its real SQLite conversationId
        let upgradedLocal = merged.first { $0.conversationId == "local-123" }
        #expect(upgradedLocal != nil)
        if case .needsInput(let reason, _) = upgradedLocal?.rawStatus {
            #expect(reason == "需要用户输入")
        } else {
            Issue.record("Expected local thread upgraded to needsInput")
        }

        // Cloud thread emitted with ax: prefix and 云端 projectName
        let cloudItem = merged.first { $0.conversationId == "ax:介绍云端功能用途" }
        #expect(cloudItem != nil)
        #expect(cloudItem?.projectName == "云端")
        if case .needsInput = cloudItem?.rawStatus {} else {
            Issue.record("Expected cloud thread to be needsInput")
        }
    }

    @Test
    func appJumperDeepLinkRoutingForAllApps() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func makeTask(app: AIApp, id: String, title: String, state: TaskLightState) -> TaskItem {
            TaskItem(
                uniqueKey: "\(app.rawValue):\(id)",
                app: app,
                conversationId: id,
                title: title,
                subtitle: "",
                state: state,
                stateTimestamp: now.timeIntervalSince1970,
                updatedAt: now
            )
        }

        let codexLocal = makeTask(app: .codex, id: "01a23fa6-d5fa-7321-907b-95c5f4103238", title: "Codex Local", state: .green)
        #expect(AppJumper.deepLinkURL(for: codexLocal)?.absoluteString == "codex://threads/01a23fa6-d5fa-7321-907b-95c5f4103238")

        let codexCloud = makeTask(app: .codex, id: "ax:介绍云端功能用途", title: "介绍云端功能用途", state: .red)
        #expect(AppJumper.deepLinkURL(for: codexCloud) == nil)

        let claudeUUID = makeTask(app: .claude, id: "12345678-1234-1234-1234-1234567890ab", title: "Claude CLI", state: .green)
        #expect(AppJumper.deepLinkURL(for: claudeUUID)?.absoluteString == "claude://resume?session=12345678-1234-1234-1234-1234567890ab")

        let claudeLocalRed = makeTask(app: .claude, id: "local_abc-123", title: "Claude Desktop Red", state: .red)
        #expect(AppJumper.deepLinkURL(for: claudeLocalRed)?.absoluteString == "claude://code/needs-input?session=local_abc-123&source=desktop_action")

        let claudeLocalGreen = makeTask(app: .claude, id: "local_abc-123", title: "Claude Desktop Green", state: .green)
        #expect(AppJumper.deepLinkURL(for: claudeLocalGreen)?.absoluteString == "claude://code/continue?session=local_abc-123&source=desktop_action")

        let claudeSession = makeTask(app: .claude, id: "session_xyz_123", title: "Claude Session", state: .green)
        #expect(AppJumper.deepLinkURL(for: claudeSession)?.absoluteString == "claude://code/session_xyz_123")

        let claudeCse = makeTask(app: .claude, id: "cse_abc_789", title: "Claude CSE", state: .yellow)
        #expect(AppJumper.deepLinkURL(for: claudeCse)?.absoluteString == "claude://code/cse_abc_789")

        let antigravityTask = makeTask(app: .antigravity, id: "5db9a090-a7fb-46b9-9afe-500f2ac5e42b", title: "微信拆Tab修后复测", state: .green)
        #expect(AppJumper.deepLinkURL(for: antigravityTask) == nil)

        let workBuddy = makeTask(app: .workBuddy, id: "session-123", title: "WorkBuddy", state: .green)
        #expect(AppJumper.deepLinkURL(for: workBuddy)?.absoluteString == "workbuddy://chat/session-123")

        let workBuddyEscaped = makeTask(app: .workBuddy, id: "会话/1?#", title: "WorkBuddy", state: .red)
        #expect(AppJumper.deepLinkURL(for: workBuddyEscaped)?.absoluteString == "workbuddy://chat/%E4%BC%9A%E8%AF%9D%2F1%3F%23")
    }

    @Test
    func antigravityAndCodexAccessibilityMatching() {
        let targetId = "5db9a090-a7fb-46b9-9afe-500f2ac5e42b"
        #expect(AntigravityAccessibilityJumper.matchesConversationURL("https://127.0.0.1:61838/c/\(targetId)", conversationId: targetId))
        #expect(AntigravityAccessibilityJumper.matchesConversationURL("https://127.0.0.1:61838/c/\(targetId)/", conversationId: targetId))
        #expect(AntigravityAccessibilityJumper.matchesConversationURL("https://127.0.0.1:61838/c/\(targetId)?tab=1", conversationId: targetId))
        #expect(AntigravityAccessibilityJumper.matchesConversationURL("https://127.0.0.1:61838/c/\(targetId.uppercased())", conversationId: targetId))
        #expect(!AntigravityAccessibilityJumper.matchesConversationURL("https://127.0.0.1:61838/c/other-id", conversationId: targetId))
        #expect(!AntigravityAccessibilityJumper.matchesConversationURL("https://127.0.0.1:61838/?project=default-cli-project", conversationId: targetId))

        #expect(AntigravityAccessibilityJumper.titleMatches(candidate: "AI Chat Traffic Light Widget", target: "AI Chat Traffic Light Widget"))
        #expect(AntigravityAccessibilityJumper.titleMatches(candidate: "AI Chat Traffic Light Wid…", target: "AI Chat Traffic Light Widget"))
        #expect(!AntigravityAccessibilityJumper.titleMatches(candidate: "Short", target: "Short Extra"))

        #expect(CodexAccessibilityMonitor.titleMatches(candidate: "创建skill市场页面HTML原型", target: "创建skill市场页面HTML原型"))
        #expect(CodexAccessibilityMonitor.titleMatches(candidate: "创建skill市场页面HT…", target: "创建skill市场页面HTML原型"))
        #expect(!CodexAccessibilityMonitor.titleMatches(candidate: "ABC", target: "ABCDEFGH"))
    }

    @Test
    func sqliteReaderReadsWALDatabaseAfterWriterClosesWithoutShm() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("wal_test.db").path
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        #expect(openRC == SQLITE_OK)
        guard let db else {
            Issue.record("Failed to create test SQLite DB")
            return
        }

        let setupSQL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE t (id TEXT);
        INSERT INTO t VALUES ('ok');
        PRAGMA wal_checkpoint(TRUNCATE);
        """
        let execRC = sqlite3_exec(db, setupSQL, nil, nil, nil)
        #expect(execRC == SQLITE_OK)
        let closeRC = sqlite3_close(db)
        #expect(closeRC == SQLITE_OK)

        // Ensure -shm and -wal are absent just like when Antigravity checkpoints & idles
        let shmPath = dbPath + "-shm"
        let walPath = dbPath + "-wal"
        try? FileManager.default.removeItem(atPath: shmPath)
        try? FileManager.default.removeItem(atPath: walPath)
        #expect(!FileManager.default.fileExists(atPath: shmPath))
        #expect(!FileManager.default.fileExists(atPath: walPath))

        let rows = SQLiteReader().queryOptional(databasePath: dbPath, sql: "SELECT id FROM t")
        #expect(rows?.count == 1)
        #expect(rows?.first?["id"]?.stringValue == "ok")
        #expect(!FileManager.default.fileExists(atPath: shmPath))
    }

    @Test
    func codexAccessibilityRetainsLastSnapshotsWhenWindowUnavailable() {
        let monitor = CodexAccessibilityMonitor()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Cloud task running at t0
        let runningSnap = [
            CodexAccessibilityMonitor.SidebarThreadSnapshot(title: "云端长任务", status: .running)
        ]
        _ = monitor.merge(existingCodexConversations: [], sidebarSnapshots: runningSnap, now: t0)

        // Leaves running at t0 + 10 -> starts 3s settle window, settles into .completed at t0 + 14
        let normalSnap = [
            CodexAccessibilityMonitor.SidebarThreadSnapshot(title: "云端长任务", status: .normal),
            CodexAccessibilityMonitor.SidebarThreadSnapshot(title: "云端待确认", status: .needsInput(reason: "需要用户输入"))
        ]
        _ = monitor.merge(existingCodexConversations: [], sidebarSnapshots: normalSnap, now: t0.addingTimeInterval(10))
        let firstCompleted = monitor.merge(existingCodexConversations: [], sidebarSnapshots: normalSnap, now: t0.addingTimeInterval(14))
        #expect(firstCompleted.count == 2)
        if case .completed = firstCompleted.first(where: { $0.title == "云端长任务" })?.rawStatus {} else {
            Issue.record("Expected Cloud task to become completed after 3s settle window")
        }

        // Later re-merging the cached snapshot (simulating Space switch where window isn't visible) keeps both states
        let cachedMerged = monitor.merge(existingCodexConversations: [], sidebarSnapshots: normalSnap, now: t0.addingTimeInterval(60))
        #expect(cachedMerged.count == 2)
        if case .completed = cachedMerged.first(where: { $0.title == "云端长任务" })?.rawStatus {} else {
            Issue.record("Expected Cloud completed state to persist across cached merges")
        }
        if case .needsInput = cachedMerged.first(where: { $0.title == "云端待确认" })?.rawStatus {} else {
            Issue.record("Expected Cloud needsInput state to persist across cached merges")
        }
    }

    @Test
    func tailFileReaderPreservesChineseUTF8AcrossMidCharBoundary() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("utf8_chinese.jsonl")
        let chineseChunk = String(repeating: "中文对话标题测试", count: 40)
        var content = ""
        for i in 0..<25 {
            content += #"{"idx":\#(i),"text":"\#(chineseChunk)"}"# + "\n"
        }
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        let reader = TailFileReader()
        // Pick an intentionally awkward byte offset that slices mid-3-byte Chinese UTF-8 sequence
        let (tailLines, _) = reader.readTailLines(atPath: fileURL.path, maxBytes: 1001)
        #expect(!tailLines.isEmpty)
        #expect(tailLines.last?.contains("中文对话标题测试") == true)

        let headLines = reader.readHeadLines(atPath: fileURL.path, maxBytes: 1001)
        #expect(!headLines.isEmpty)
        #expect(headLines.first?.contains("中文对话标题测试") == true)
    }

    @Test
    func claudeHookManagerRefusesToOverwriteInvalidJSON() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let brokenJSON = "{ \"env\": broken_unquoted_value"
        try brokenJSON.write(to: settingsURL, atomically: true, encoding: .utf8)

        let manager = ClaudeHookManager(settingsURL: settingsURL, supportDirectory: tempDir.appendingPathComponent("support"))
        var threw = false
        do {
            try manager.install()
        } catch {
            threw = true
        }
        #expect(threw)
        let after = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(after == brokenJSON)
    }

    @Test
    func staleClaudeRunningHookExpiresToIdle() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let staleHook = ClaudeHookEvent(
            ts: now.timeIntervalSince1970 - 900,
            event: "PreToolUse",
            sessionId: "crashed-session",
            cwd: "/tmp/proj",
            notificationType: nil,
            toolName: "Bash"
        )
        let resolved = ClaudeMonitor.statusFromHookEvent(staleHook, now: now)
        if case .idle = resolved.status {} else {
            Issue.record("Expected stale running hook (>600s) to expire to idle, got \(resolved.status)")
        }
    }

    @Test
    func stateStoreDeduplicatesDuplicateUniqueKeys() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let t0 = Date(timeIntervalSince1970: 1_900_000_000)
        let store = StateStore(storageURL: tempDir.appendingPathComponent("state.json"), initialNow: t0)
        let dup1 = ObservedConversation(app: .codex, conversationId: "ax:重复标题", title: "重复标题", subtitle: "", rawStatus: .running, updatedAt: t0)
        let dup2 = ObservedConversation(app: .codex, conversationId: "ax:重复标题", title: "重复标题", subtitle: "需要输入", rawStatus: .needsInput(reason: "需要输入", stamp: t0.timeIntervalSince1970 + 1), updatedAt: t0.addingTimeInterval(1))
        let reconciled = store.reconcile(observed: [dup1, dup2])
        #expect(reconciled.count == 1)
        #expect(reconciled[0].state == .red)
    }

    @Test
    func antigravityMonitorExcludesWorkflowSubagentsWithEmptyParent() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("conversation_summaries.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        guard let db else { return }

        let setupSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT '',
            preview TEXT NOT NULL DEFAULT '',
            step_count INTEGER NOT NULL DEFAULT 0,
            last_modified_time DATETIME NOT NULL,
            status TEXT NOT NULL DEFAULT '',
            agent_name TEXT NOT NULL DEFAULT '',
            parent_conversation_id TEXT NOT NULL DEFAULT '',
            nesting_depth INTEGER NOT NULL DEFAULT 0,
            not_fully_idle NUMERIC NOT NULL DEFAULT 0,
            killed NUMERIC NOT NULL DEFAULT 0,
            last_user_input_time DATETIME NOT NULL DEFAULT ''
        );
        INSERT INTO conversation_summaries VALUES
            ('main-1', 'libtv 插件', '', 10, '2026-12-06 11:24:29+00:00', 'CASCADE_RUN_STATUS_IDLE', '', '', 0, 1, 0, ''),
            ('wf-sub-1', '', 'workflow prompt', 5, '2026-12-06 11:25:28+00:00', 'CASCADE_RUN_STATUS_RUNNING', 'self', '', 0, 1, 0, ''),
            ('child-1', '', 'subagent', 3, '2026-12-06 11:25:30+00:00', 'CASCADE_RUN_STATUS_RUNNING', 'browser', 'main-1', 1, 1, 0, '');
        """
        #expect(sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_close(db) == SQLITE_OK)

        let monitor = AntigravityMonitor(baseDirectory: tempDir)
        let now = DateParsing.parse("2026-12-06T11:26:00Z")!
        let observed = monitor.poll(now: now)
        #expect(observed.count == 1)
        #expect(observed.first?.conversationId == "main-1")
        #expect(observed.first?.rawStatus == .running)
    }

    @Test
    func antigravityRawSummaryWaitingStepsAndSubagentBubbling() throws {
        func makeProto(field8Text: String?) -> Data {
            var data = Data([0x0A, 0x04]) // field 1, string len 4
            data.append(contentsOf: "Test".utf8)
            data.append(contentsOf: [0x10, 0x03]) // field 2 = 3
            if let field8Text {
                let payload = Data(field8Text.utf8)
                data.append(0x42) // (8 << 3) | 2
                data.append(UInt8(payload.count))
                data.append(payload)
            }
            return data
        }

        let noWait = makeProto(field8Text: nil)
        let browserWait = makeProto(field8Text: "call_1 webview_browser zhihu.com")
        let cmdWait = makeProto(field8Text: "run_command ls -la")

        #expect(AntigravityMonitor.waitingReasonFromRawSummary(noWait) == nil)
        #expect(AntigravityMonitor.waitingReasonFromRawSummary(browserWait) == "等待你审批浏览器操作")
        #expect(AntigravityMonitor.waitingReasonFromRawSummary(cmdWait) == "等待你审批命令执行")

        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("conversation_summaries.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        guard let db else {
            Issue.record("Failed to open test conversation_summaries.db")
            return
        }
        defer { sqlite3_close(db) }

        let createSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT,
            preview TEXT,
            status TEXT,
            not_fully_idle INTEGER,
            killed INTEGER,
            last_modified_time TEXT,
            last_user_input_time TEXT,
            parent_conversation_id TEXT,
            step_count INTEGER,
            raw_summary BLOB
        );
        """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)

        let insertSQL = """
        INSERT INTO conversation_summaries
        (conversation_id, title, preview, status, not_fully_idle, killed, last_modified_time, last_user_input_time, parent_conversation_id, step_count, raw_summary)
        VALUES (?, ?, ?, ?, ?, 0, '2026-12-04T09:47:07Z', '2026-12-04T09:46:00Z', ?, 10, ?);
        """

        func insertRow(id: String, title: String, status: String, notFullyIdle: Int32, parent: String, blob: Data) {
            var stmt: OpaquePointer?
            #expect(sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK)
            guard let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, id, -1, transient)
            sqlite3_bind_text(stmt, 2, title, -1, transient)
            sqlite3_bind_text(stmt, 3, title, -1, transient)
            sqlite3_bind_text(stmt, 4, status, -1, transient)
            sqlite3_bind_int(stmt, 5, notFullyIdle)
            sqlite3_bind_text(stmt, 6, parent, -1, transient)
            _ = blob.withUnsafeBytes { rawBuf in
                sqlite3_bind_blob(stmt, 7, rawBuf.baseAddress, Int32(blob.count), transient)
            }
            #expect(sqlite3_step(stmt) == SQLITE_DONE)
        }

        // Top-level conversation looks IDLE+nfi=1 (no field 8), while active child subagent waits on webview_browser approval
        insertRow(id: "parent-conv", title: "老乡鸡小程序首页Tabbar优化复核", status: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: 1, parent: "", blob: noWait)
        insertRow(id: "child-subagent", title: "", status: "CASCADE_RUN_STATUS_RUNNING", notFullyIdle: 1, parent: "parent-conv", blob: browserWait)

        let observed = AntigravityMonitor(baseDirectory: tempDir).poll(now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(observed.count == 1)
        if case .needsInput(let reason, _) = observed.first?.rawStatus {
            #expect(reason == "等待你审批浏览器操作")
        } else {
            Issue.record("Expected parent conversation to bubble subagent approval as needsInput, got \(String(describing: observed.first?.rawStatus))")
        }
    }

    @Test
    func claudeHookManagerFailClosedOnMalformedJSONAndPreservesPermissions() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
        let manager = ClaudeHookManager(settingsURL: settingsURL, supportDirectory: supportDir)

        // 1. Malformed JSON (comment + trailing comma): MUST throw invalidJSONFormat and leave file untouched
        let malformed = "{ // comment\n  \"permissions\": {\"deny\": [\"Read(.env)\"]},\n}\n"
        try malformed.write(to: settingsURL, atomically: true, encoding: .utf8)
        let malformedDataBefore = try Data(contentsOf: settingsURL)

        var threwInvalidJSON = false
        do {
            try manager.install()
        } catch let err as ClaudeHookError {
            threwInvalidJSON = (err == .invalidJSONFormat)
        }
        #expect(threwInvalidJSON)
        #expect(try Data(contentsOf: settingsURL) == malformedDataBefore)

        // 2. Non-object JSON or non-dictionary `hooks`: MUST throw and leave file untouched
        try "[\"not-an-object\"]".write(to: settingsURL, atomically: true, encoding: .utf8)
        let nonObjBefore = try Data(contentsOf: settingsURL)
        #expect(throws: ClaudeHookError.self) {
            try manager.install()
        }
        #expect(try Data(contentsOf: settingsURL) == nonObjBefore)

        try #"{"hooks": "invalid", "permissions": {"deny": ["Read(.env)"]}}"#.write(to: settingsURL, atomically: true, encoding: .utf8)
        let badHooksBefore = try Data(contentsOf: settingsURL)
        #expect(throws: ClaudeHookError.self) {
            try manager.install()
        }
        #expect(try Data(contentsOf: settingsURL) == badHooksBefore)

        // 3. Valid JSON with UTF-8 BOM + 0600 permissions: MUST succeed, preserve permissions & deny rules, and create 0600 backup
        let validJSON = """
        {
          "env": { "SECRET_KEY": "abc" },
          "permissions": { "deny": ["Read(.env)"] }
        }
        """
        var bomData = Data([0xEF, 0xBB, 0xBF])
        bomData.append(Data(validJSON.utf8))
        try bomData.write(to: settingsURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)

        try manager.install()
        #expect(manager.isInstalled())

        let permsAfterInstall = (try FileManager.default.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(permsAfterInstall == 0o600)

        let installedObj = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        let permsObj = installedObj?["permissions"] as? [String: Any]
        #expect((permsObj?["deny"] as? [String]) == ["Read(.env)"])
        #expect((installedObj?["env"] as? [String: String])?["SECRET_KEY"] == "abc")

        // Backup created with 0600
        #expect(FileManager.default.fileExists(atPath: manager.backupSettingsURL.path))
        let backupPerms = (try FileManager.default.attributesOfItem(atPath: manager.backupSettingsURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(backupPerms == 0o600)

        // Uninstall also keeps 0600 and existing keys
        try manager.uninstall()
        #expect(!manager.isInstalled())
        let permsAfterUninstall = (try FileManager.default.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(permsAfterUninstall == 0o600)
        let uninstalledObj = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        #expect(((uninstalledObj?["permissions"] as? [String: Any])?["deny"] as? [String]) == ["Read(.env)"])

        // 4. Non-existent settings.json defaults to 0600 on creation
        try FileManager.default.removeItem(at: settingsURL)
        try manager.install()
        let createdPerms = (try FileManager.default.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(createdPerms == 0o600)
    }

    @Test
    func tailFileReaderHandlesSplitMultibyteUTF8AndByteBoundedCache() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Put Chinese UTF-8 lines before and after the seek boundary so seeking splits mid-rune
        let fileURL = tempDir.appendingPathComponent("utf8_split.jsonl")
        let header = String(repeating: "中", count: 80) + "\n"
        let tailLine = "中文测试标题不乱码\n"
        // Construct ~500 bytes where tail window of 64 bytes lands inside a 3-byte Chinese rune
        var body = String(repeating: "汉", count: 150) + "\n"
        body += tailLine
        try (header + body).write(to: fileURL, atomically: true, encoding: .utf8)

        // Tail read across mid-UTF8 cut must NOT corrupt tailLine into Latin-1 mojibake
        let smallReader = TailFileReader(maxCachedFiles: 4, maxCachedBytes: 2048)
        let (tailLines, _) = smallReader.readTailLines(atPath: fileURL.path, maxBytes: 40)
        #expect(tailLines.contains("中文测试标题不乱码"))

        // Head read where maxBytes splits a Chinese rune must keep prior intact Chinese lines
        let (headLines) = smallReader.readHeadLines(atPath: fileURL.path, maxBytes: 40)
        #expect(headLines.isEmpty || headLines.allSatisfy { !$0.contains("ä¸") })

        // Byte-bounded LRU cache must never exceed maxCachedBytes (2048)
        for idx in 0..<6 {
            let f = tempDir.appendingPathComponent("cache_\(idx).txt")
            try (String(repeating: "A", count: 800) + "\n").write(to: f, atomically: true, encoding: .utf8)
            _ = smallReader.readTailLines(atPath: f.path, maxBytes: 2048)
        }
        #expect(smallReader.currentCachedBytes <= 2048)
    }

    @Test
    func claudeHookManagerUsesIsolatedPythonChecksAllEventsAndCleansUpScript() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
        let manager = ClaudeHookManager(settingsURL: settingsURL, supportDirectory: supportDir)

        try manager.install()
        #expect(manager.isInstalled())
        #expect(FileManager.default.fileExists(atPath: manager.reporterScriptURL.path))

        // Verify python3 -I -c isolated mode in generated script
        let scriptText = try String(contentsOf: manager.reporterScriptURL, encoding: .utf8)
        #expect(scriptText.contains("/usr/bin/python3 -I -c"))

        // Partial hook entry (missing PostToolUse / PermissionRequest) must report NOT installed
        let data = try Data(contentsOf: settingsURL)
        var obj = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        var hooks = (obj["hooks"] as? [String: Any]) ?? [:]
        hooks.removeValue(forKey: "PostToolUse")
        obj["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]).write(to: settingsURL)
        #expect(!manager.isInstalled())

        // Uninstall must clean up reporter script as well
        try manager.uninstall()
        #expect(!manager.isInstalled())
        #expect(!FileManager.default.fileExists(atPath: manager.reporterScriptURL.path))
    }

    @Test
    func claudeMonitorIgnoresIdlePromptAndGenericNotifications() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // idle_prompt should NOT trigger Red
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let idleEv = ClaudeHookEvent(ts: now.timeIntervalSince1970, event: "Notification", sessionId: "s-idle", cwd: "/tmp/p", notificationType: "idle_prompt", toolName: nil)
        let idleStatus = ClaudeMonitor.statusFromHookEvent(idleEv)
        if case .idle = idleStatus.status {} else {
            Issue.record("Expected idle_prompt to resolve to idle, got \(idleStatus.status)")
        }

        // Generic Notification after Stop must NOT overwrite Stop (Green)
        let eventsURL = tempDir.appendingPathComponent("claude-hook-events.jsonl")
        let projectDir = tempDir.appendingPathComponent("projects/-tmp-p", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let sessionURL = projectDir.appendingPathComponent("11111111-1111-1111-1111-111111111111.jsonl")
        try #"{"type":"assistant","timestamp":"2026-12-04T05:00:00Z","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Done"}]}}"#.appending("\n").write(to: sessionURL, atomically: true, encoding: .utf8)

        let stopTs = now.timeIntervalSince1970 - 5
        let notifTs = now.timeIntervalSince1970 - 2
        let hookLines = """
        {"ts":\(stopTs),"event":"Stop","session_id":"11111111-1111-1111-1111-111111111111","cwd":"/tmp/p","notification_type":"","tool_name":""}
        {"ts":\(notifTs),"event":"Notification","session_id":"11111111-1111-1111-1111-111111111111","cwd":"/tmp/p","notification_type":"idle_prompt","tool_name":""}
        """
        try (hookLines + "\n").write(to: eventsURL, atomically: true, encoding: .utf8)

        let observed = ClaudeMonitor(claudeDirectory: tempDir, hookEventsURL: eventsURL).poll(now: now)
        #expect(observed.count == 1)
        if case .completed = observed.first?.rawStatus {} else {
            Issue.record("Expected completed (Stop) to survive generic idle_prompt Notification, got \(String(describing: observed.first?.rawStatus))")
        }
    }

    @Test
    func stateStorePruningAdvancesBaselineToPreventResurrection() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let storeURL = tempDir.appendingPathComponent("state.json")
        let store = StateStore(storageURL: storeURL, initialNow: t0)

        let oldStamp = t0.timeIntervalSince1970 + 100
        let obsOld = ObservedConversation(
            app: .codex,
            conversationId: "old-read",
            title: "Old Read",
            subtitle: "",
            rawStatus: .completed(stamp: oldStamp),
            updatedAt: Date(timeIntervalSince1970: oldStamp)
        )
        let initialTasks = store.reconcile(observed: [obsOld])
        #expect(initialTasks.count == 1)
        store.markRead(task: initialTasks[0], now: Date(timeIntervalSince1970: oldStamp + 10))

        // Trigger pruning 40 days later via another markRead -> old-read stamp is pruned,
        // and baselineTimestamp advances to (40 days - 30 days) = t0 + 10 days > oldStamp
        let fortyDaysLater = t0.addingTimeInterval(40 * 24 * 3600)
        let obsNew = ObservedConversation(
            app: .codex,
            conversationId: "new-read",
            title: "New Read",
            subtitle: "",
            rawStatus: .completed(stamp: fortyDaysLater.timeIntervalSince1970),
            updatedAt: fortyDaysLater
        )
        let newTasks = store.reconcile(observed: [obsOld, obsNew])
        #expect(newTasks.count == 1)
        store.markRead(task: newTasks[0], now: fortyDaysLater)

        // old-read MUST NOT resurrect as Green after its stamp was pruned!
        let afterPrune = store.reconcile(observed: [obsOld])
        #expect(afterPrune.isEmpty)
    }

    @Test
    func newAgentPlatformClassifiersCoverCursorQwenWorkOpenCodeAndCline() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recent = now.addingTimeInterval(-10)

        // 1. Cursor
        let curRed = CursorMonitor.classifyComposer(header: ["hasBlockingPendingActions": true], diskData: [:], updatedAt: recent, now: now)
        if case .needsInput = curRed?.status {} else { Issue.record("Expected Cursor needsInput") }
        let curRun = CursorMonitor.classifyComposer(header: [:], diskData: ["generatingBubbleIds": ["b1"]], updatedAt: recent, now: now)
        #expect(curRun?.status == .running)
        let curDone = CursorMonitor.classifyComposer(header: ["hasUnreadMessages": true], diskData: [:], updatedAt: recent, now: now)
        if case .completed = curDone?.status {} else { Issue.record("Expected Cursor completed") }

        // 2. QwenWork (千问办公)
        let qwRed = QwenWorkMonitor.classifySession(
            streamId: "",
            isRunLogActive: false,
            inlineMessagesJSON: nil,
            latestNormalizedMessage: (role: "assistant", partsJSON: #"[{"type":"tool-AskUserQuestion","toolName":"AskUserQuestion","state":"call"}]"#, metadataJSON: "{}"),
            updatedAt: recent,
            now: now
        )
        if case .needsInput = qwRed?.status {} else { Issue.record("Expected QwenWork needsInput") }
        let qwRun = QwenWorkMonitor.classifySession(streamId: "stream-1", isRunLogActive: false, inlineMessagesJSON: nil, latestNormalizedMessage: nil, updatedAt: recent, now: now)
        #expect(qwRun?.status == .running)
        let qwDone = QwenWorkMonitor.classifySession(
            streamId: "",
            isRunLogActive: false,
            inlineMessagesJSON: nil,
            latestNormalizedMessage: (role: "assistant", partsJSON: #"[{"type":"text"}]"#, metadataJSON: #"{"resultSubtype":"success"}"#),
            updatedAt: recent,
            now: now
        )
        if case .completed = qwDone?.status {} else { Issue.record("Expected QwenWork completed") }

        // 3. OpenCode
        let ocRed = OpenCodeMonitor.classifyMessage(
            messageData: ["role": "assistant"],
            parts: [["type": "tool", "tool": "question", "state": ["status": "running"]]],
            updatedAt: recent,
            now: now
        )
        if case .needsInput = ocRed?.status {} else { Issue.record("Expected OpenCode needsInput") }
        let ocDone = OpenCodeMonitor.classifyMessage(
            messageData: ["role": "assistant", "finish": "stop", "time": ["completed": recent.timeIntervalSince1970]],
            parts: [],
            updatedAt: recent,
            now: now
        )
        if case .completed = ocDone?.status {} else { Issue.record("Expected OpenCode completed") }

        // 4. Cline / Roo Code
        let clineRed = ClineMonitor.classifyUIMessages([["type": "ask", "ask": "command", "ts": recent.timeIntervalSince1970]], fileMtime: recent.timeIntervalSince1970, now: now)
        if case .needsInput = clineRed?.status {} else { Issue.record("Expected Cline needsInput") }
        let clineRun = ClineMonitor.classifyUIMessages([["type": "say", "say": "text", "partial": true, "ts": recent.timeIntervalSince1970]], fileMtime: recent.timeIntervalSince1970, now: now)
        #expect(clineRun?.status == .running)
        let clineDone = ClineMonitor.classifyUIMessages([["type": "ask", "ask": "completion_result", "ts": recent.timeIntervalSince1970]], fileMtime: recent.timeIntervalSince1970, now: now)
        if case .completed = clineDone?.status {} else { Issue.record("Expected Cline completed") }
    }

    @Test
    func auditFixesForCursorNullTimestampQwenWorkDedupOpenCodeToolCallsAndClineCache() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        // 1. CursorMonitor: NULL lastUpdatedAt falls back to createdAt
        let cursorDBPath = tempDir.appendingPathComponent("cursor_state.vscdb").path
        var curDB: OpaquePointer?
        #expect(sqlite3_open_v2(cursorDBPath, &curDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        if let curDB {
            let sql = """
            CREATE TABLE composerHeaders (composerId TEXT PRIMARY KEY, workspaceId TEXT, createdAt INTEGER, lastUpdatedAt INTEGER, isArchived INTEGER, isSubagent INTEGER, value TEXT);
            CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO composerHeaders VALUES ('c-null', 'ws', \(nowMs - 15000), NULL, 0, 0, '{"name":"Null UpdatedAt","hasUnreadMessages":true}');
            """
            #expect(sqlite3_exec(curDB, sql, nil, nil, nil) == SQLITE_OK)
            sqlite3_close(curDB)
        }
        let cursorObs = CursorMonitor(stateDatabasePath: cursorDBPath).poll(now: now)
        #expect(cursorObs.count == 1)
        #expect(cursorObs.first?.conversationId == "c-null")
        if case .completed = cursorObs.first?.rawStatus {} else {
            Issue.record("Expected Cursor NULL lastUpdatedAt row to fall back to createdAt and classify completed")
        }

        // 2. QwenWorkMonitor: multi-sub_chats under same chat_id deduplicate to newest active sub_chat
        let qwDBPath = tempDir.appendingPathComponent("qwen_agents.db").path
        let nowSec = Int64(now.timeIntervalSince1970)
        var qwDB: OpaquePointer?
        #expect(sqlite3_open_v2(qwDBPath, &qwDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        if let qwDB {
            let sql = """
            CREATE TABLE chats (id TEXT PRIMARY KEY, name TEXT, created_at INTEGER, updated_at INTEGER, archived_at INTEGER, deleted_at INTEGER, worktree_path TEXT);
            CREATE TABLE sub_chats (id TEXT PRIMARY KEY, chat_id TEXT, name TEXT, stream_id TEXT, messages TEXT, created_at INTEGER, updated_at INTEGER);
            CREATE TABLE messages (id TEXT PRIMARY KEY, sub_chat_id TEXT, sequence INTEGER, role TEXT, parts TEXT, metadata TEXT, updated_at INTEGER);
            CREATE TABLE task_run_logs (id TEXT PRIMARY KEY, chat_id TEXT, sub_chat_id TEXT, run_at INTEGER, status TEXT);
            INSERT INTO chats VALUES ('chat-multi', '周报整理', \(nowSec - 120), \(nowSec - 5), NULL, NULL, NULL);
            INSERT INTO sub_chats VALUES ('sc-old', 'chat-multi', 'old', '', '[]', \(nowSec - 120), \(nowSec - 50));
            INSERT INTO messages VALUES ('m-old', 'sc-old', 1, 'assistant', '[{"type":"text","text":"done"}]', '{"resultSubtype":"success"}', \(nowSec - 50));
            INSERT INTO sub_chats VALUES ('sc-new', 'chat-multi', 'new', 'stream-live', '[]', \(nowSec - 10), \(nowSec - 5));
            """
            #expect(sqlite3_exec(qwDB, sql, nil, nil, nil) == SQLITE_OK)
            sqlite3_close(qwDB)
        }
        let qwObs = QwenWorkMonitor(databasePath: qwDBPath).poll(now: now)
        #expect(qwObs.count == 1)
        #expect(qwObs.first?.rawStatus == .running)

        // 3. OpenCodeMonitor: finish == "tool-calls" stays .running (not completed)
        let recent = now.addingTimeInterval(-8)
        let ocToolRun = OpenCodeMonitor.classifyMessage(
            messageData: ["role": "assistant", "finish": "tool-calls", "time": ["completed": recent.timeIntervalSince1970]],
            parts: [],
            updatedAt: recent,
            now: now
        )
        #expect(ocToolRun?.status == .running)

        // 4. ClineMonitor: caches unchanged ui_messages.json and invalidates when rewritten
        let clineRoot = tempDir.appendingPathComponent("cline_root", isDirectory: true)
        let taskDir = clineRoot.appendingPathComponent("tasks/2001", isDirectory: true)
        try FileManager.default.createDirectory(at: taskDir, withIntermediateDirectories: true)
        let uiURL = taskDir.appendingPathComponent("ui_messages.json")
        let runningPayload = #"[{"ts":\#(nowMs - 5000),"type":"say","say":"task","text":"Cache test"},{"ts":\#(nowMs - 2000),"type":"say","say":"text","text":"Working","partial":true}]"#
        try runningPayload.write(to: uiURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2)], ofItemAtPath: uiURL.path)

        let clineMonitor = ClineMonitor(roots: [ClineMonitor.ExtensionRoot(hostId: "code", flavorName: "Cline", rootURL: clineRoot)])
        let firstPoll = clineMonitor.poll(now: now)
        #expect(firstPoll.first?.rawStatus == .running)

        let completedPayload = #"[{"ts":\#(nowMs - 5000),"type":"say","say":"task","text":"Cache test"},{"ts":\#(nowMs - 4000),"type":"ask","ask":"completion_result","text":"Done!"}]"#
        try completedPayload.write(to: uiURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-4)], ofItemAtPath: uiURL.path)
        let secondPoll = clineMonitor.poll(now: now)
        if case .completed = secondPoll.first?.rawStatus {} else {
            Issue.record("Expected ClineMonitor cache invalidation to detect updated completed state")
        }
    }

    @Test
    func localUsageMonitorAggregatesTokensAndHighContextUsage() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = DateParsing.parse("2026-12-07T15:00:00Z")!
        let todayISO = "2026-12-07T14:30:00Z"

        // Antigravity transcript with 82% context
        let agyDir = tempDir.appendingPathComponent("agy", isDirectory: true)
        let agyLogDir = agyDir.appendingPathComponent("brain/conv-1/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: agyLogDir, withIntermediateDirectories: true)
        let agyLog = agyLogDir.appendingPathComponent("transcript.jsonl")
        let agyLine = #"{"type":"PLANNER_RESPONSE","created_at":"\#(todayISO)","model":"gemini-4","input_tokens":20000,"cache_read_tokens":800000,"output_tokens":4000}"# + "\n"
        try agyLine.write(to: agyLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: agyLog.path)

        // Claude session with deduped message.id
        let claudeDir = tempDir.appendingPathComponent("claude", isDirectory: true)
        let claudeProj = claudeDir.appendingPathComponent("projects/-proj", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeProj, withIntermediateDirectories: true)
        let claudeFile = claudeProj.appendingPathComponent("sess-1.jsonl")
        let claudeLines = [
            #"{"timestamp":"\#(todayISO)","message":{"id":"m1","model":"claude-sonnet","usage":{"input_tokens":1000,"output_tokens":50,"cache_read_input_tokens":150000}}}"#,
            #"{"timestamp":"\#(todayISO)","message":{"id":"m1","model":"claude-sonnet","usage":{"input_tokens":1000,"output_tokens":200,"cache_read_input_tokens":150000}}}"#
        ].joined(separator: "\n") + "\n"
        try claudeLines.write(to: claudeFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: claudeFile.path)

        let monitor = LocalUsageMonitor(
            antigravityDir: agyDir,
            claudeDir: claudeDir,
            codexDir: tempDir.appendingPathComponent("no_codex", isDirectory: true),
            workBuddyDBPath: tempDir.appendingPathComponent("no_wb.db").path,
            qwenWorkDBPath: tempDir.appendingPathComponent("no_qw.db").path,
            openCodeBaseDirs: [],
            clineRoots: []
        )
        let snap = monitor.poll(enabledApps: [.antigravity, .claude], now: now)
        #expect(snap.todayTotalTokens == 975_200)
        #expect(snap.contextByTaskKey["antigravity:conv-1"]?.percent == 82)
        #expect(snap.contextByTaskKey["claude:sess-1"]?.percent == 76)
        #expect(snap.highContextTaskCount == 2)
        #expect(UsageSnapshot.formatTokens(1_323_200) == "1.32M")
    }

    @Test
    func remotePushNotifierPreparesAllChannelsAndDeduplicates() {
        #expect(RemotePushNotifier.normalizeBarkURL("https://api.day.app/MyKey123/这里改成你自己的推送内容")?.absoluteString == "https://api.day.app/MyKey123")
        #expect(RemotePushNotifier.normalizeBarkURL("ftp://invalid.host/k") == nil)

        let msg = PushMessage(
            event: "needs_input",
            app: "claude",
            appLabel: "Claude Code",
            title: "部署脚本审批",
            subtitle: "等待权限审批",
            isUrgent: true,
            timestamp: 1_796_660_000
        )
        let now = Date(timeIntervalSince1970: 1_796_660_000)

        let dtCfg = RemotePushConfig(enabled: true, channel: .dingtalk, endpointURL: "https://oapi.dingtalk.com/robot/send?access_token=abc", secret: "SECtest")
        if case .success(let req) = RemotePushNotifier.prepareRequest(config: dtCfg, message: msg, now: now) {
            #expect(req.url.absoluteString.contains("sign="))
        } else {
            Issue.record("Expected valid DingTalk signed request")
        }

        let notifier = RemotePushNotifier()
        let barkCfg = RemotePushConfig(enabled: true, channel: .bark, endpointURL: "https://api.day.app/Key1")
        let t1 = TaskItem(uniqueKey: "claude:1", app: .claude, conversationId: "1", title: "T1", subtitle: "等待审批", state: .red, stateTimestamp: 100, updatedAt: now)
        #expect(notifier.extractMessagesToPush(tasks: [t1], config: barkCfg, systemIdleSeconds: 0).isEmpty)
        let t2 = TaskItem(uniqueKey: "codex:2", app: .codex, conversationId: "2", title: "T2", subtitle: "已完成", state: .green, stateTimestamp: 200, updatedAt: now)
        #expect(notifier.extractMessagesToPush(tasks: [t1, t2], config: barkCfg, systemIdleSeconds: 0).count == 1)
        #expect(notifier.extractMessagesToPush(tasks: [t1, t2], config: barkCfg, systemIdleSeconds: 0).isEmpty)

        // 5-minute unhandled delay + 5-minute minimum duration for green completion
        let delayedNotifier = RemotePushNotifier()
        let filteredCfg = RemotePushConfig(
            enabled: true,
            channel: .dingtalk,
            endpointURL: "https://oapi.dingtalk.com/robot/send?access_token=abc",
            pendingDelaySeconds: 300,
            minDurationForGreenSeconds: 300
        )
        let base = Date(timeIntervalSince1970: 1_796_670_000)
        // Seed empty
        #expect(delayedNotifier.extractMessagesToPush(tasks: [], config: filteredCfg, systemIdleSeconds: 0, now: base).isEmpty)

        // Short task runs 30s -> completes -> suppressed permanently even after 10 min
        let shortRun = TaskItem(uniqueKey: "claude:short", app: .claude, conversationId: "s", title: "Short", subtitle: "运行中", state: .yellow, stateTimestamp: 1, updatedAt: base)
        #expect(delayedNotifier.extractMessagesToPush(tasks: [shortRun], config: filteredCfg, systemIdleSeconds: 0, now: base).isEmpty)
        let shortDone = TaskItem(uniqueKey: "claude:short", app: .claude, conversationId: "s", title: "Short", subtitle: "已完成", state: .green, stateTimestamp: 30, updatedAt: base.addingTimeInterval(30))
        #expect(delayedNotifier.extractMessagesToPush(tasks: [shortDone], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(30)).isEmpty)
        #expect(delayedNotifier.extractMessagesToPush(tasks: [shortDone], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(600)).isEmpty)

        // Long task runs 6 min -> completes -> waits 5 min unhandled -> pushes once
        let longRun = TaskItem(uniqueKey: "claude:long", app: .claude, conversationId: "l", title: "Long", subtitle: "运行中", state: .yellow, stateTimestamp: 1, updatedAt: base)
        #expect(delayedNotifier.extractMessagesToPush(tasks: [longRun], config: filteredCfg, systemIdleSeconds: 0, now: base).isEmpty)
        let longDone = TaskItem(uniqueKey: "claude:long", app: .claude, conversationId: "l", title: "Long", subtitle: "已完成", state: .green, stateTimestamp: 360, updatedAt: base.addingTimeInterval(360))
        #expect(delayedNotifier.extractMessagesToPush(tasks: [longDone], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(360)).isEmpty)
        #expect(delayedNotifier.extractMessagesToPush(tasks: [longDone], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(600)).isEmpty)
        let longPush = delayedNotifier.extractMessagesToPush(tasks: [longDone], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(661))
        #expect(longPush.count == 1)
        #expect(longPush[0].subtitle.contains("耗时 6 分钟"))

        // Red approval stuck unhandled for 5 min -> pushes even if run was short; if cleared earlier -> never pushes
        let redTask = TaskItem(uniqueKey: "claude:red", app: .claude, conversationId: "r", title: "Red", subtitle: "待审批", state: .red, stateTimestamp: 500, updatedAt: base.addingTimeInterval(500))
        #expect(delayedNotifier.extractMessagesToPush(tasks: [redTask], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(500)).isEmpty)
        #expect(delayedNotifier.extractMessagesToPush(tasks: [redTask], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(700)).isEmpty)
        let redPush = delayedNotifier.extractMessagesToPush(tasks: [redTask], config: filteredCfg, systemIdleSeconds: 0, now: base.addingTimeInterval(801))
        #expect(redPush.count == 1)
        #expect(redPush[0].subtitle.contains("已挂起 5 分钟未处理"))

        // Per-channel independent toggle: Bark off, DingTalk on -> only DingTalk in activeTargets
        var dualCfg = RemotePushConfig(
            enabled: true,
            channel: .dingtalk,
            channelConfigs: [
                PushChannel.bark.rawValue: PushChannelEntry(endpointURL: "https://api.day.app/BarkKey", enabled: false),
                PushChannel.dingtalk.rawValue: PushChannelEntry(endpointURL: "https://oapi.dingtalk.com/robot/send?access_token=abc", enabled: true)
            ]
        )
        #expect(dualCfg.activeTargets.map(\.channel) == [.dingtalk])
        // Turn Bark on as well -> both active simultaneously
        var barkEntry = dualCfg.entry(for: .bark)
        barkEntry.enabled = true
        dualCfg.setEntry(barkEntry, for: .bark)
        #expect(dualCfg.activeTargets.map(\.channel) == [.bark, .dingtalk])

        // Regression: turning both channels OFF must leave activeTargets empty (no legacy resurrection)
        var dtEntry = dualCfg.entry(for: .dingtalk)
        dtEntry.enabled = false
        dualCfg.setEntry(dtEntry, for: .dingtalk)
        barkEntry.enabled = false
        dualCfg.setEntry(barkEntry, for: .bark)
        #expect(dualCfg.activeTargets.isEmpty)

        // ActivitySmith & PushWard iPhone Live Island real-time sync
        let liveNotifier = RemotePushNotifier()
        let liveCfg = RemotePushConfig(
            enabled: true,
            channel: .activitysmith,
            channelConfigs: [
                PushChannel.activitysmith.rawValue: PushChannelEntry(endpointURL: "Bearer ask_live_demo_key", enabled: true),
                PushChannel.pushward.rawValue: PushChannelEntry(endpointURL: "hlk_live_demo_key", enabled: true)
            ]
        )
        #expect(liveCfg.activeAlertTargets.isEmpty)
        #expect(liveCfg.activeLiveActivityTargets.count == 2)
        let workingTask = TaskItem(uniqueKey: "claude:w1", app: .claude, conversationId: "w1", title: "Live Sync", subtitle: "运行中", state: .yellow, stateTimestamp: 10, updatedAt: base)
        let firstActions = liveNotifier.extractLiveIslandActions(tasks: [workingTask], config: liveCfg, now: base)
        #expect(firstActions.count == 2)
        #expect(firstActions[0].snapshot.trafficValue == "🔴0 🟡1 🟢0")
        // Unchanged poll -> 0 actions (no APNs spam!)
        #expect(liveNotifier.extractLiveIslandActions(tasks: [workingTask], config: liveCfg, now: base.addingTimeInterval(2)).isEmpty)
        // Idle 0/0/0 waits 5s settle before sending .end
        #expect(liveNotifier.extractLiveIslandActions(tasks: [], config: liveCfg, now: base.addingTimeInterval(10)).isEmpty)
        let endActions = liveNotifier.extractLiveIslandActions(tasks: [], config: liveCfg, now: base.addingTimeInterval(16))
        #expect(endActions.count == 2)
        #expect(endActions.allSatisfy { $0.action == .end })

        // Verify exact ActivitySmith PUT and PushWard PATCH payloads
        if case .success(let asReq) = RemotePushNotifier.prepareLiveActivityRequest(channel: .activitysmith, rawKey: "Bearer ask_demo", snapshot: LiveIslandSnapshot(redCount: 1, yellowCount: 2, greenCount: 0, leadAppLabel: "Claude Code", leadTitle: "审批"), action: .upsert, sound: "callout") {
            #expect(asReq.method == "PUT")
            #expect(asReq.headers["Authorization"] == "Bearer ask_demo")
        } else {
            Issue.record("Expected valid ActivitySmith PUT request")
        }
        if case .success(let pwReq) = RemotePushNotifier.prepareLiveActivityRequest(channel: .pushward, rawKey: "hlk_demo", snapshot: LiveIslandSnapshot(redCount: 0, yellowCount: 1, greenCount: 0), action: .upsert) {
            #expect(pwReq.method == "PATCH")
            #expect(pwReq.headers["Content-Type"] == "application/merge-patch+json")
        } else {
            Issue.record("Expected valid PushWard PATCH request")
        }
    }
}
