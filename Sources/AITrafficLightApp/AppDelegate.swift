import AITrafficLightCore
import AppKit
import Carbon.HIToolbox
import Combine
import QuartzCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let coordinator = MonitorCoordinator()
    private var islandPanel: DynamicIslandPanel!
    private var perimeterOverlayPanel: PerimeterOverlayPanel?
    private var statusItem: NSStatusItem!
    private var globalClickMonitor: Any?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var espTakeoverHotKeyRef: EventHotKeyRef?
    private var espHotKeyHandlerRef: EventHandlerRef?
    private var cancellables = Set<AnyCancellable>()

    private var isPinnedOpen = false
    private var isTransitioningDrawer = false
    private var isPointerInIslandZone = false
    private var pendingFastSweepUpgrade = false
    private var lastMouseSamplePoint: NSPoint?
    private var lastMouseSampleTime: TimeInterval = 0
    private var smoothedMouseSpeed: CGFloat = 0
    private var lastCollapseStartedAt: TimeInterval = 0
    private var floatingAnchorTopCenter: NSPoint?
    private var hoverOpenWorkItem: DispatchWorkItem?
    private var hoverCloseWorkItem: DispatchWorkItem?
    private var collapseShrinkWorkItem: DispatchWorkItem?

    private let positionDefaultsKey = "XiaoZhiNotchIsland.FloatingTopCenter"
    private let dockModeDefaultsKey = "XiaoZhiNotchIsland.DockMode"
    private let launchAgentLabel = "com.xiaozhi.zhiisle.app"

    private var notchScreenLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        refreshScreenNotchMetrics()
        loadDockModePreference()
        floatingAnchorTopCenter = loadSavedFloatingTopCenter() ?? defaultFloatingTopCenter()
        setupIslandPanel()
        setupPerimeterOverlayPanel()
        setupStatusBar()
        bindCoordinator()
        observeScreenChanges()
        observeWorkspaceChanges()

        applyPanelLayout(immediate: true)
        installMouseTrackingMonitors()
        registerESP32TakeoverHotKey()
        coordinator.start()
        coordinator.handleFrontmostAppChanged()
        islandPanel.orderFrontRegardless()
        syncPerimeterOverlay(display: true)
        refreshPointerHitTest()

        // Background pre-warm of all 5 theme avatar sprites so the very first hover expand has 0ms disk I/O hitch
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
            CompanionSpriteStore.prewarmAvatars()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hoverOpenWorkItem?.cancel()
        hoverOpenWorkItem = nil
        hoverCloseWorkItem?.cancel()
        hoverCloseWorkItem = nil
        collapseShrinkWorkItem?.cancel()
        collapseShrinkWorkItem = nil
        coordinator.stop()
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
    }

    // MARK: - Setup

    private func refreshScreenNotchMetrics() {
        if let screen = findNotchScreen(),
           let auxLeft = screen.auxiliaryTopLeftArea,
           let auxRight = screen.auxiliaryTopRightArea {
            coordinator.hasNotchScreen = true
            coordinator.notchPhysicalWidth = max(120, auxRight.minX - auxLeft.maxX)
            coordinator.notchHeight = max(28, screen.safeAreaInsets.top)
            coordinator.displayMaxRefreshRate = max(60, screen.maximumFramesPerSecond)
        } else {
            coordinator.hasNotchScreen = false
            coordinator.notchPhysicalWidth = 188
            coordinator.notchHeight = 32
            let fallbackScreen = islandPanel?.screen ?? NSScreen.main ?? NSScreen.screens.first
            coordinator.displayMaxRefreshRate = max(60, fallbackScreen?.maximumFramesPerSecond ?? 60)
        }
    }

    private func loadDockModePreference() {
        if let raw = UserDefaults.standard.string(forKey: dockModeDefaultsKey),
           let saved = DockMode(rawValue: raw) {
            if saved == .notch && !coordinator.hasNotchScreen {
                coordinator.dockMode = .topIsland
            } else {
                coordinator.dockMode = saved
            }
        } else {
            coordinator.dockMode = coordinator.hasNotchScreen ? .notch : .topIsland
        }
    }

    private func saveDockMode(_ mode: DockMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: dockModeDefaultsKey)
    }

    private func findNotchScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            screen.safeAreaInsets.top > 0 &&
            screen.auxiliaryTopLeftArea != nil &&
            screen.auxiliaryTopRightArea != nil
        }
    }

    private func setupIslandPanel() {
        let initialFrame = usesPersistentStage ? persistentStageFrame() : compactPanelFrame()
        islandPanel = DynamicIslandPanel(contentRect: initialFrame)

        let islandView = DynamicIslandView(
            coordinator: coordinator,
            onTapExpand: { [weak self] filter in
                self?.handleTapExpand(filter: filter)
            },
            onHoverChanged: { _ in
                // Driven directly by native 120Hz HID mouse tracking in AppDelegate for zero-lag response
            },
            onCycleDockMode: { [weak self] in
                self?.cycleDockModeAction()
            },
            onResetPosition: { [weak self] in
                self?.resetFloatingPosition()
            },
            onClose: { [weak self] in
                self?.closeIsland()
            }
        )
        let hosting = NSHostingView(rootView: islandView)
        hosting.frame = NSRect(origin: .zero, size: initialFrame.size)
        hosting.autoresizingMask = [.width, .height]
        islandPanel.contentView = hosting

        islandPanel.onDragMoved = { [weak self] _ in
            self?.syncPerimeterOverlay(display: true)
        }
        islandPanel.onDragEnded = { [weak self] origin in
            guard let self else { return }
            let frame = self.islandPanel.frame
            let topCenter = NSPoint(x: frame.midX, y: frame.maxY)
            self.floatingAnchorTopCenter = topCenter
            self.saveFloatingTopCenter(topCenter)
            self.syncPerimeterOverlay(display: true)
            _ = origin
        }
        islandPanel.onEscapePressed = { [weak self] in
            guard let self else { return }
            if self.coordinator.isPushSettingsOpen {
                self.coordinator.isPushSettingsOpen = false
            } else if self.coordinator.isUsagePopoverOpen {
                self.coordinator.isUsagePopoverOpen = false
            } else if self.coordinator.isPlatformPickerOpen {
                self.coordinator.isPlatformPickerOpen = false
            } else if self.coordinator.isMoreMenuOpen {
                self.coordinator.isMoreMenuOpen = false
            } else {
                self.closeIsland()
            }
        }
    }

    private func setupPerimeterOverlayPanel() {
        // Minimalist in-notch design: downward perimeter excursion is permanently disabled,
        // so we avoid allocating an extra transparent NSPanel or 120Hz TimelineView.
        perimeterOverlayPanel = nil
    }

    private func perimeterOverlayFrame(for baseFrame: NSRect) -> NSRect {
        let side = IslandPerimeterMetrics.sideMargin
        let bottom = IslandPerimeterMetrics.bottomMargin
        return NSRect(
            x: baseFrame.minX - side,
            y: baseFrame.minY - bottom,
            width: baseFrame.width + side * 2,
            height: baseFrame.height + bottom
        )
    }

    private func syncPerimeterOverlay(display: Bool = true) {
        _ = display
        // Minimalist in-notch design: XiaoZhi appears purely inside the notch/card box as an Easter Egg
        // and never drops downward over browser tabs or window titlebars.
        perimeterOverlayPanel?.orderOut(nil)
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon()

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    // MARK: - Menu Bar

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggleTitle = islandPanel.isVisible ? "隐藏智屿" : "显示智屿"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleIslandVisibility), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let expandTitle = coordinator.isDrawerOpen ? "收起智屿" : "展开智屿"
        let expandItem = NSMenuItem(title: expandTitle, action: #selector(toggleExpandAction), keyEquivalent: "")
        expandItem.target = self
        menu.addItem(expandItem)

        menu.addItem(.separator())

        // Agent platform selection submenu (default: 全量)
        let platformTitle = "监控平台：\(coordinator.platformSummaryLabel)"
        let platformMenuItem = NSMenuItem(title: platformTitle, action: nil, keyEquivalent: "")
        let platformSubmenu = NSMenu()

        let allPlatformsItem = NSMenuItem(
            title: coordinator.isAllAppsEnabled ? "✓ 全量平台（全部监控）" : "全量平台（全部监控）",
            action: #selector(enableAllPlatformsMenuAction),
            keyEquivalent: ""
        )
        allPlatformsItem.target = self
        platformSubmenu.addItem(allPlatformsItem)

        let nonePlatformsItem = NSMenuItem(
            title: coordinator.enabledApps.isEmpty ? "✓ 全不选（暂停监控）" : "全不选（暂停监控）",
            action: #selector(disableAllPlatformsMenuAction),
            keyEquivalent: ""
        )
        nonePlatformsItem.target = self
        platformSubmenu.addItem(nonePlatformsItem)
        platformSubmenu.addItem(.separator())

        for app in AIApp.allCases {
            let enabled = coordinator.isAppEnabled(app)
            let entry = NSMenuItem(
                title: enabled ? "✓ \(app.selectorTitle)" : app.selectorTitle,
                action: #selector(togglePlatformMenuAction(_:)),
                keyEquivalent: ""
            )
            entry.target = self
            entry.representedObject = app.rawValue
            platformSubmenu.addItem(entry)
        }
        platformMenuItem.submenu = platformSubmenu
        menu.addItem(platformMenuItem)

        // Local usage & daily budget alert submenu
        let todayFormatted = UsageSnapshot.formatTokens(coordinator.usageSnapshot.todayTotalTokens)
        let budgetSummary: String
        if coordinator.dailyTokenBudget > 0, let ratio = coordinator.budgetUsageRatio {
            let pct = Int(round(ratio * 100.0))
            budgetSummary = "今日用量：\(todayFormatted)（预算 \(pct)%）"
        } else {
            budgetSummary = "今日用量：\(todayFormatted)"
        }
        let usageMenuItem = NSMenuItem(title: budgetSummary, action: nil, keyEquivalent: "")
        let usageSubmenu = NSMenu()
        let budgetPresets: [(Int, String)] = [
            (0, "关闭每日预算提醒（仅统计）"),
            (5_000_000, "每日提醒阈值：5M tokens"),
            (10_000_000, "每日提醒阈值：10M tokens"),
            (20_000_000, "每日提醒阈值：20M tokens"),
            (50_000_000, "每日提醒阈值：50M tokens")
        ]
        for (limit, label) in budgetPresets {
            let entry = NSMenuItem(
                title: coordinator.dailyTokenBudget == limit ? "✓ \(label)" : label,
                action: #selector(selectDailyBudgetMenuAction(_:)),
                keyEquivalent: ""
            )
            entry.target = self
            entry.tag = limit
            usageSubmenu.addItem(entry)
        }
        usageMenuItem.submenu = usageSubmenu
        menu.addItem(usageMenuItem)

        let activeTargetNames = coordinator.pushConfig.activeTargets.map { $0.channel.shortName }
        let pushTitle = coordinator.pushConfig.enabled && !activeTargetNames.isEmpty
            ? "手机/手表推送：已开启（\(activeTargetNames.joined(separator: " + "))）"
            : "手机/手表推送联动（Bark / 钉钉 / 飞书 / 企微）..."
        let pushMenuItem = NSMenuItem(title: pushTitle, action: #selector(openPushSettingsMenuAction), keyEquivalent: "")
        pushMenuItem.target = self
        menu.addItem(pushMenuItem)

        // ESP32-S3 Desk Hardware Monitor submenu (1-to-1 paired + USB direct fallback)
        let bridge = coordinator.hardwareBridge
        let espMenuItem = NSMenuItem(title: bridge.menuStatusTitle, action: nil, keyEquivalent: "")
        let espSubmenu = NSMenu()
        if let targetLabel = bridge.takeoverTargetLabel {
            let takeoverTitle: String
            if let owner = bridge.standbyOwnerName, !owner.isEmpty {
                takeoverTitle = "⚡️ 一键抢回控制权（\(targetLabel) · 原由 \(owner) 占用）"
            } else if !bridge.isEnabled {
                takeoverTitle = "⚡️ 一键接管副屏（\(targetLabel)）"
            } else {
                takeoverTitle = "⚡️ 强制接管 / 切回本机（\(targetLabel)）"
            }
            let takeoverItem = NSMenuItem(
                title: takeoverTitle,
                action: #selector(takeoverESP32Action),
                keyEquivalent: "e"
            )
            takeoverItem.keyEquivalentModifierMask = [.control, .option]
            takeoverItem.target = self
            espSubmenu.addItem(takeoverItem)
            espSubmenu.addItem(NSMenuItem.separator())
        }
        let espEnableItem = NSMenuItem(
            title: bridge.isEnabled ? "✓ 开启 ESP32 桌面副屏联动" : "开启 ESP32 桌面副屏联动",
            action: #selector(toggleESP32BridgeAction),
            keyEquivalent: ""
        )
        espEnableItem.target = self
        espSubmenu.addItem(espEnableItem)

        let espUSBItem = NSMenuItem(
            title: bridge.usbDirectEnabled ? "✓ 允许 USB 数据线直连兜底" : "允许 USB 数据线直连兜底",
            action: #selector(toggleESP32USBAction),
            keyEquivalent: ""
        )
        espUSBItem.target = self
        espSubmenu.addItem(espUSBItem)

        espSubmenu.addItem(NSMenuItem.separator())

        if bridge.discoveredDevices.isEmpty {
            let noneItem = NSMenuItem(title: "未发现局域网设备（自动搜索中，或下方手动填 IP）", action: nil, keyEquivalent: "")
            noneItem.isEnabled = false
            espSubmenu.addItem(noneItem)
        } else {
            let header = NSMenuItem(title: "局域网发现的副屏设备（点击绑定）：", action: nil, keyEquivalent: "")
            header.isEnabled = false
            espSubmenu.addItem(header)
            for dev in bridge.discoveredDevices {
                let isBound = !bridge.boundDeviceID.isEmpty &&
                    dev.id.caseInsensitiveCompare(bridge.boundDeviceID) == .orderedSame
                let mark = isBound ? "✓ " : "   "
                let lockMark = dev.pairRequired ? " 🔐" : ""
                let item = NSMenuItem(
                    title: "\(mark)\(dev.name)（\(dev.host) · \(dev.boardShortLabel)）\(lockMark)",
                    action: #selector(selectDiscoveredESP32Action(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = dev
                espSubmenu.addItem(item)
            }
        }

        let espRefreshItem = NSMenuItem(title: "刷新局域网设备列表", action: #selector(refreshESP32DevicesAction), keyEquivalent: "")
        espRefreshItem.target = self
        espSubmenu.addItem(espRefreshItem)

        let usbPorts = ESP32HardwareBridge.candidateUSBSerialPorts()
        let espUSBProvisionTitle = usbPorts.isEmpty
            ? "🔌 通过 USB 串口给新硬件配网 & 绑定..."
            : "🔌 通过 USB 串口配网 & 绑定（已检测到 \(usbPorts.count) 个设备）..."
        let espUSBProvisionItem = NSMenuItem(
            title: espUSBProvisionTitle,
            action: #selector(provisionESP32OverUSBAction),
            keyEquivalent: ""
        )
        espUSBProvisionItem.target = self
        espSubmenu.addItem(espUSBProvisionItem)

        espSubmenu.addItem(NSMenuItem.separator())

        let pinDisplay = bridge.pairCode.isEmpty ? "未设置" : bridge.pairCode
        let pinPrefix = bridge.pairRejected ? "⚠️ " : "🔐 "
        let espPairItem = NSMenuItem(
            title: "\(pinPrefix)绑定地址与配对码（\(bridge.consoleHostDisplay) · \(pinDisplay)）...",
            action: #selector(configureESP32PairingAction),
            keyEquivalent: ""
        )
        espPairItem.target = self
        espSubmenu.addItem(espPairItem)

        let espRenameItem = NSMenuItem(
            title: "修改板子设备名（\(bridge.effectiveDeviceLabel)）...",
            action: #selector(renameESP32DeviceAction),
            keyEquivalent: ""
        )
        espRenameItem.target = self
        espRenameItem.isEnabled = (bridge.effectiveHost != nil)
        espSubmenu.addItem(espRenameItem)

        if !bridge.savedDevices.isEmpty {
            let savedHeader = NSMenuItem(title: "⚡ 快捷切换已配对设备（免重输配对码）：", action: nil, keyEquivalent: "")
            savedHeader.isEnabled = false
            espSubmenu.addItem(savedHeader)
            for saved in bridge.savedDevices {
                let isCurrent = bridge.isEnabled && !bridge.boundDeviceID.isEmpty &&
                    saved.id.caseInsensitiveCompare(bridge.boundDeviceID) == .orderedSame
                let mark = isCurrent ? "✓ " : "   "
                let hostText = saved.host.isEmpty ? "自动发现" : saved.host
                let item = NSMenuItem(
                    title: "\(mark)\(saved.name)（\(hostText) · \(saved.boardShortLabel)）",
                    action: #selector(quickSwitchSavedESP32Action(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = saved
                espSubmenu.addItem(item)
            }
            espSubmenu.addItem(NSMenuItem.separator())
        }

        if bridge.isEnabled && (bridge.hasValidPairCode || !bridge.boundDeviceID.isEmpty || !bridge.customHost.isEmpty) {
            let releaseItem = NSMenuItem(
                title: "⏸ 暂离 / 释放副屏给其他电脑（保留配对码）",
                action: #selector(releaseESP32ForOtherComputerAction),
                keyEquivalent: ""
            )
            releaseItem.target = self
            espSubmenu.addItem(releaseItem)
        }

        if bridge.hasValidPairCode || !bridge.boundDeviceID.isEmpty || !bridge.customHost.isEmpty {
            let unbindItem = NSMenuItem(
                title: "解绑当前副屏（换设备 / 换人用）",
                action: #selector(unbindESP32Action),
                keyEquivalent: ""
            )
            unbindItem.target = self
            espSubmenu.addItem(unbindItem)
        }

        espSubmenu.addItem(NSMenuItem.separator())

        let espSyncItem = NSMenuItem(title: "立即同步状态", action: #selector(syncESP32NowAction), keyEquivalent: "")
        espSyncItem.target = self
        espSubmenu.addItem(espSyncItem)

        let espConsoleItem = NSMenuItem(
            title: "打开小电视网页控制台（\(bridge.consoleHostDisplay)）",
            action: #selector(openESP32ConsoleAction),
            keyEquivalent: ""
        )
        espConsoleItem.target = self
        espConsoleItem.isEnabled = (bridge.consoleURL != nil)
        espSubmenu.addItem(espConsoleItem)

        espMenuItem.submenu = espSubmenu
        menu.addItem(espMenuItem)

        // Showcase animation preview submenu
        let previewLabel: String
        if let override = coordinator.previewMoodOverride {
            previewLabel = "试看动画效果：\(override.displayName)中"
        } else {
            previewLabel = "试看动画效果"
        }
        let previewMenuItem = NSMenuItem(title: previewLabel, action: nil, keyEquivalent: "")
        let previewSubmenu = NSMenu()
        let realItem = NSMenuItem(
            title: coordinator.previewMoodOverride == nil ? "✓ 真实实时监控" : "恢复真实实时监控",
            action: #selector(selectPreviewMoodAction(_:)),
            keyEquivalent: ""
        )
        realItem.target = self
        realItem.representedObject = "real"
        previewSubmenu.addItem(realItem)
        previewSubmenu.addItem(.separator())

        let previewMoods: [(IslandMood, String)] = [
            (.idle, "空闲打盹"),
            (.working, "进行中干活"),
            (.attention, "等你拍板提醒"),
            (.done, "已完成庆祝")
        ]
        for (mood, title) in previewMoods {
            let entry = NSMenuItem(
                title: coordinator.previewMoodOverride == mood ? "✓ \(title)" : title,
                action: #selector(selectPreviewMoodAction(_:)),
                keyEquivalent: ""
            )
            entry.target = self
            entry.representedObject = mood.rawValue
            previewSubmenu.addItem(entry)
        }
        previewMenuItem.submenu = previewSubmenu
        menu.addItem(previewMenuItem)

        menu.addItem(.separator())

        // Dock mode controls
        let hasNotch = findNotchScreen() != nil
        let notchItem = NSMenuItem(
            title: coordinator.dockMode == .notch ? "✓ 刘海屏融合模式" : "刘海屏融合模式",
            action: #selector(selectNotchModeAction),
            keyEquivalent: ""
        )
        notchItem.target = self
        notchItem.isEnabled = hasNotch
        menu.addItem(notchItem)

        let topIslandItem = NSMenuItem(
            title: coordinator.dockMode == .topIsland ? "✓ 屏幕顶部灵动岛" : "屏幕顶部灵动岛",
            action: #selector(selectTopIslandModeAction),
            keyEquivalent: ""
        )
        topIslandItem.target = self
        menu.addItem(topIslandItem)

        let floatingItem = NSMenuItem(
            title: coordinator.dockMode == .floating ? "✓ 自由拖动悬浮岛" : "自由拖动悬浮岛",
            action: #selector(selectFloatingModeAction),
            keyEquivalent: ""
        )
        floatingItem.target = self
        menu.addItem(floatingItem)

        let hoverItem = NSMenuItem(
            title: coordinator.hoverToExpand ? "✓ 鼠标滑入自动展开" : "鼠标滑入自动展开",
            action: #selector(toggleHoverExpandAction),
            keyEquivalent: ""
        )
        hoverItem.target = self
        menu.addItem(hoverItem)

        let autoReadItem = NSMenuItem(
            title: coordinator.autoReadGreen ? "✓ 看完自动消除绿色提醒" : "看完自动消除绿色提醒",
            action: #selector(toggleAutoReadGreenAction),
            keyEquivalent: ""
        )
        autoReadItem.target = self
        menu.addItem(autoReadItem)

        if coordinator.dockMode == .floating {
            let resetItem = NSMenuItem(title: "重置悬浮位置到顶部居中", action: #selector(resetFloatingPositionAction), keyEquivalent: "")
            resetItem.target = self
            menu.addItem(resetItem)
        }

        menu.addItem(.separator())

        let greenCount = coordinator.greenCount
        let markAllItem = NSMenuItem(
            title: greenCount > 0 ? "全部已完成标为已读 (\(greenCount))" : "全部已完成标为已读",
            action: #selector(markAllGreenReadAction),
            keyEquivalent: ""
        )
        markAllItem.target = self
        markAllItem.isEnabled = greenCount > 0
        menu.addItem(markAllItem)

        let hookItem = NSMenuItem(
            title: coordinator.isClaudeHookInstalled ? "✓ 已启用 Claude Code 实时审批 Hook" : "启用 Claude Code 实时审批 Hook",
            action: #selector(toggleClaudeHookAction),
            keyEquivalent: ""
        )
        hookItem.target = self
        menu.addItem(hookItem)

        let axTrusted = CodexAccessibilityMonitor.isTrusted()
        let axItem = NSMenuItem(
            title: axTrusted ? "✓ 已开启辅助功能（精确跳转 & 云端检测）" : "开启辅助功能（精确跳转 & 云端检测）",
            action: #selector(requestAccessibilityPermissionAction),
            keyEquivalent: ""
        )
        axItem.target = self
        axItem.isEnabled = !axTrusted
        menu.addItem(axItem)

        let autoStartEnabled = isLaunchAgentInstalled()
        let autoStartItem = NSMenuItem(
            title: autoStartEnabled ? "✓ 开机自动启动" : "开启开机自动启动",
            action: #selector(toggleLaunchAgentAction),
            keyEquivalent: ""
        )
        autoStartItem.target = self
        menu.addItem(autoStartItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出智屿", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Reactive Bindings

    private func bindCoordinator() {
        coordinator.$tasks
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateStatusBarIcon()
                self.applyPanelLayout(immediate: false)
            }
            .store(in: &cancellables)

        coordinator.$previewMoodOverride
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateStatusBarIcon()
                self.applyPanelLayout(immediate: false)
            }
            .store(in: &cancellables)

        coordinator.$selectedFilter
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.coordinator.isDrawerOpen else { return }
                self.applyPanelLayout(immediate: false)
            }
            .store(in: &cancellables)

        coordinator.$isMoreMenuOpen
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.coordinator.isDrawerOpen else { return }
                self.applyPanelLayout(immediate: false)
            }
            .store(in: &cancellables)

        coordinator.$isPlatformPickerOpen
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.coordinator.isDrawerOpen else { return }
                self.applyPanelLayout(immediate: false)
            }
            .store(in: &cancellables)

        coordinator.$isUsagePopoverOpen
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.coordinator.isDrawerOpen else { return }
                self.applyPanelLayout(immediate: false)
            }
            .store(in: &cancellables)

        coordinator.$isPushSettingsOpen
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] open in
                guard let self, self.coordinator.isDrawerOpen else { return }
                self.applyPanelLayout(immediate: false)
                if open {
                    self.islandPanel.allowKeyWindow = true
                    NSApp.activate(ignoringOtherApps: true)
                    self.islandPanel.makeKeyAndOrderFront(nil)
                }
            }
            .store(in: &cancellables)

        coordinator.$theme
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateStatusBarIcon()
                self.syncPerimeterOverlay(display: true)
            }
            .store(in: &cancellables)

        coordinator.$isAccessibilityTrusted
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.coordinator.isDrawerOpen, self.coordinator.isMoreMenuOpen else { return }
                self.applyPanelLayout(immediate: false)
            }
            .store(in: &cancellables)
    }

    private func observeScreenChanges() {
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshScreenNotchMetrics()
                if self.coordinator.dockMode == .notch && !self.coordinator.hasNotchScreen {
                    self.coordinator.dockMode = .topIsland
                }
                self.applyPanelLayout(immediate: true)
            }
            .store(in: &cancellables)
    }

    private func observeWorkspaceChanges() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .merge(with: wsCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.coordinator.handleFrontmostAppChanged()
                self.coordinator.refreshNow()
                if self.islandPanel.isVisible {
                    self.islandPanel.orderFrontRegardless()
                    self.syncPerimeterOverlay(display: false)
                    self.refreshPointerHitTest()
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Dynamic Island Frame & Spring Choreography

    private func targetScreen() -> NSScreen? {
        if coordinator.isNotchActive, let notchScreen = findNotchScreen() {
            return notchScreen
        }
        return islandPanel?.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func compactPanelFrame() -> NSRect {
        let compact = IslandMetrics.compactIslandSize(for: coordinator)

        if coordinator.isNotchActive,
           let screen = findNotchScreen(),
           let auxLeft = screen.auxiliaryTopLeftArea,
           let auxRight = screen.auxiliaryTopRightArea {
            let panelW = compact.width
            let panelH = compact.height + 6
            // Lock left/right wing edges directly to auxLeft.maxX and auxRight.minX with zero rounding drift
            let x = auxLeft.maxX - IslandMetrics.notchWingWidth - IslandMetrics.topEarCompact
            let y = screen.frame.maxY - panelH
            _ = auxRight
            return NSRect(x: x, y: y, width: panelW, height: panelH)
        }

        if coordinator.dockMode == .topIsland, let screen = targetScreen() {
            let panelW = compact.width + 8
            let panelH = compact.height + 8
            let x = round(screen.frame.midX - panelW * 0.5)
            let y = screen.frame.maxY - panelH
            return NSRect(x: x, y: y, width: panelW, height: panelH)
        }

        // Free floating pill
        let pad = IslandMetrics.floatingCompactPad
        let panelW = compact.width + pad * 2
        let panelH = compact.height + pad * 2
        let topCenter = currentFloatingTopCenter()
        let x = round(topCenter.x - panelW * 0.5)
        let y = round(topCenter.y - panelH)
        let clampedOrigin = clampRectOrigin(NSPoint(x: x, y: y), size: NSSize(width: panelW, height: panelH))
        return NSRect(origin: clampedOrigin, size: NSSize(width: panelW, height: panelH))
    }

    private func expandedPanelFrame() -> NSRect {
        let expanded = IslandMetrics.expandedIslandSize(for: coordinator)
        let hPad = IslandMetrics.expandedHorizontalPad
        let bPad = IslandMetrics.expandedBottomPad
        let topPad: CGFloat = coordinator.isFusedToTop ? 0 : 8
        let panelW = expanded.width + hPad * 2
        let panelH = expanded.height + bPad + topPad

        if coordinator.isNotchActive,
           let screen = findNotchScreen(),
           let auxLeft = screen.auxiliaryTopLeftArea,
           let auxRight = screen.auxiliaryTopRightArea {
            let notchCenterX = (auxLeft.maxX + auxRight.minX) * 0.5
            let x = round(notchCenterX - panelW * 0.5)
            let y = screen.frame.maxY - panelH
            return NSRect(x: x, y: y, width: panelW, height: panelH)
        }

        if coordinator.dockMode == .topIsland, let screen = targetScreen() {
            let x = round(screen.frame.midX - panelW * 0.5)
            let y = screen.frame.maxY - panelH
            return NSRect(x: x, y: y, width: panelW, height: panelH)
        }

        // Free floating expanded card anchored to pill's top-center
        let topCenter = currentFloatingTopCenter()
        let x = round(topCenter.x - panelW * 0.5)
        let y = round(topCenter.y - panelH)
        let clampedOrigin = clampRectOrigin(NSPoint(x: x, y: y), size: NSSize(width: panelW, height: panelH))
        return NSRect(origin: clampedOrigin, size: NSSize(width: panelW, height: panelH))
    }

    private var usesPersistentStage: Bool {
        coordinator.isFusedToTop
    }

    /// Pre-sized transparent stage canvas for `.notch` and `.topIsland` modes.
    /// Eliminates main-thread WindowServer `setFrame` & `NSVisualEffectView` backing-store reallocations
    /// on hover expand/collapse so morphs run purely on CoreAnimation / ProMotion 120Hz.
    private func persistentStageFrame() -> NSRect {
        let stageW = IslandMetrics.expandedFusedWidth + IslandMetrics.expandedHorizontalPad * 2
        let stageH = IslandMetrics.maxStageHeight(for: coordinator)

        if coordinator.isNotchActive,
           let screen = findNotchScreen(),
           let auxLeft = screen.auxiliaryTopLeftArea,
           let auxRight = screen.auxiliaryTopRightArea {
            let notchCenterX = (auxLeft.maxX + auxRight.minX) * 0.5
            let x = round(notchCenterX - stageW * 0.5)
            let y = screen.frame.maxY - stageH
            return NSRect(x: x, y: y, width: stageW, height: stageH)
        }

        if let screen = targetScreen() {
            let x = round(screen.frame.midX - stageW * 0.5)
            let y = screen.frame.maxY - stageH
            return NSRect(x: x, y: y, width: stageW, height: stageH)
        }

        return NSRect(x: 400, y: 300, width: stageW, height: stageH)
    }

    /// Exact screen-space rect of the currently visible island body inside `islandPanel`.
    private func visibleIslandScreenRect() -> NSRect {
        guard islandPanel != nil else { return .zero }
        let panelFrame = islandPanel.frame
        let size = coordinator.isDrawerOpen
            ? IslandMetrics.expandedIslandSize(for: coordinator)
            : IslandMetrics.compactIslandSize(for: coordinator)
        let topPad: CGFloat = coordinator.isFusedToTop ? 0 : 8
        let x = panelFrame.midX - size.width * 0.5
        let maxY = panelFrame.maxY - topPad
        let minY = maxY - size.height
        return NSRect(x: x, y: minY, width: size.width, height: size.height)
    }

    private func compactHitRect() -> NSRect {
        let base = visibleIslandScreenRect()
        let topExtension: CGFloat = coordinator.isFusedToTop ? 10 : 3
        // Keep bottom tightly clipped (-1pt) so browser tabs sitting below the menu bar are never stolen
        return NSRect(
            x: base.minX - 3,
            y: base.minY - 1,
            width: base.width + 6,
            height: base.height + 1 + topExtension
        )
    }

    private func expandedHysteresisRect() -> NSRect {
        let base = visibleIslandScreenRect()
        return NSRect(
            x: base.minX - 14,
            y: base.minY - 14,
            width: base.width + 28,
            height: base.height + 14 + 10
        )
    }

    private func installMouseTrackingMonitors() {
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handlePointerMoved(at: NSEvent.mouseLocation)
                }
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handlePointerMoved(at: NSEvent.mouseLocation)
                }
                return event
            }
        }
    }

    private func refreshPointerHitTest() {
        guard islandPanel != nil, islandPanel.isVisible else { return }
        let point = NSEvent.mouseLocation
        updatePanelMouseCapture(at: point)
    }

    private func updatePanelMouseCapture(at point: NSPoint) {
        guard islandPanel != nil else { return }
        if !usesPersistentStage {
            if islandPanel.ignoresMouseEvents {
                islandPanel.ignoresMouseEvents = false
            }
            return
        }
        let captureRect: NSRect = coordinator.isDrawerOpen
            ? visibleIslandScreenRect().insetBy(dx: -2, dy: -2)
            : compactHitRect()
        let shouldIgnore = !captureRect.contains(point)
        if islandPanel.ignoresMouseEvents != shouldIgnore {
            islandPanel.ignoresMouseEvents = shouldIgnore
        }
    }

    /// Apple-grade velocity-aware HID pointer intent detector (0% CPU when mouse is stationary).
    /// - 0ms instant magnetic-wake visual cue on entry
    /// - 45ms near-instant open when stopping / hitting Fitts's Law top screen wall
    /// - 130ms fast-pass guard when sweeping rapidly across the menu bar (>620 pt/s), auto-accelerating if cursor brakes
    /// - 0ms interruptible mid-collapse spring reversal on re-entry
    private func handlePointerMoved(at point: NSPoint) {
        guard islandPanel != nil, islandPanel.isVisible else { return }

        // Keep dynamic click-through accurate at native mouse polling rate (120Hz–240Hz)
        updatePanelMouseCapture(at: point)

        // Update exponentially smoothed pointer velocity (pt/s)
        let now = CACurrentMediaTime()
        if let prev = lastMouseSamplePoint {
            let dt = now - lastMouseSampleTime
            if dt > 0.16 {
                smoothedMouseSpeed = 0
            } else if dt >= 0.002 {
                let dist = hypot(point.x - prev.x, point.y - prev.y)
                let instant = dist / CGFloat(dt)
                smoothedMouseSpeed = instant * 0.65 + smoothedMouseSpeed * 0.35
            }
        }
        lastMouseSamplePoint = point
        lastMouseSampleTime = now

        let activeZone = coordinator.isDrawerOpen ? expandedHysteresisRect() : compactHitRect()
        let isInside = activeZone.contains(point)
        let wasInside = isPointerInIslandZone
        isPointerInIslandZone = isInside

        if isInside {
            hoverCloseWorkItem?.cancel()
            hoverCloseWorkItem = nil

            guard coordinator.hoverToExpand, !coordinator.isDrawerOpen else { return }

            // 0ms immediate tactile anticipation cue ("magnetic wake")
            if !coordinator.isHoverAnticipating {
                coordinator.isHoverAnticipating = true
            }

            // Interruptible mid-collapse re-entry: spring straight back open immediately (0ms)
            if now - lastCollapseStartedAt < 0.35 {
                hoverOpenWorkItem?.cancel()
                hoverOpenWorkItem = nil
                pendingFastSweepUpgrade = false
                openIsland(pinned: false)
                return
            }

            let atTopWall = coordinator.isFusedToTop && point.y >= (islandPanel.frame.maxY - 2.0)

            // If cursor entered fast (130ms guard) and then braked to a stop inside the island, accelerate immediately!
            if hoverOpenWorkItem != nil && pendingFastSweepUpgrade && (atTopWall || smoothedMouseSpeed < 190) {
                pendingFastSweepUpgrade = false
                scheduleHoverOpen(delay: 0.030)
                return
            }

            if !wasInside || hoverOpenWorkItem == nil {
                if atTopWall || smoothedMouseSpeed < 260 {
                    pendingFastSweepUpgrade = false
                    scheduleHoverOpen(delay: 0.045)
                } else if smoothedMouseSpeed < 620 {
                    pendingFastSweepUpgrade = false
                    scheduleHoverOpen(delay: 0.080)
                } else {
                    pendingFastSweepUpgrade = true
                    scheduleHoverOpen(delay: 0.130)
                }
            }
        } else {
            hoverOpenWorkItem?.cancel()
            hoverOpenWorkItem = nil
            pendingFastSweepUpgrade = false

            if coordinator.isHoverAnticipating {
                coordinator.isHoverAnticipating = false
            }

            guard coordinator.isDrawerOpen,
                  !isPinnedOpen,
                  !coordinator.isMoreMenuOpen,
                  !coordinator.isPlatformPickerOpen,
                  !coordinator.isUsagePopoverOpen,
                  !coordinator.isPushSettingsOpen else { return }

            if hoverCloseWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self,
                              !self.isPointerInIslandZone,
                              self.coordinator.isDrawerOpen,
                              !self.isPinnedOpen,
                              !self.coordinator.isMoreMenuOpen,
                              !self.coordinator.isPlatformPickerOpen,
                              !self.coordinator.isUsagePopoverOpen,
                              !self.coordinator.isPushSettingsOpen else { return }
                        self.hoverCloseWorkItem = nil
                        self.closeIsland()
                    }
                }
                hoverCloseWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
            }
        }
    }

    private func scheduleHoverOpen(delay: TimeInterval) {
        hoverOpenWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.isPointerInIslandZone,
                      self.coordinator.hoverToExpand,
                      !self.coordinator.isDrawerOpen else { return }
                self.hoverOpenWorkItem = nil
                self.pendingFastSweepUpgrade = false
                self.openIsland(pinned: false)
            }
        }
        hoverOpenWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func applyPanelLayout(immediate: Bool) {
        guard islandPanel != nil else { return }
        if !immediate && isTransitioningDrawer {
            return
        }
        refreshScreenNotchMetrics()

        islandPanel.level = coordinator.isFusedToTop ? notchScreenLevel : .floating
        islandPanel.isDragEnabled = (coordinator.dockMode == .floating && !coordinator.isDrawerOpen)
        islandPanel.allowKeyWindow = coordinator.isDrawerOpen

        let targetFrame: NSRect = usesPersistentStage
            ? persistentStageFrame()
            : (coordinator.isDrawerOpen ? expandedPanelFrame() : compactPanelFrame())

        if immediate || abs(islandPanel.frame.width - targetFrame.width) > 0.5 || abs(islandPanel.frame.height - targetFrame.height) > 0.5 || abs(islandPanel.frame.minX - targetFrame.minX) > 0.5 || abs(islandPanel.frame.minY - targetFrame.minY) > 0.5 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            islandPanel.setFrame(targetFrame, display: true)
            CATransaction.commit()
        }
        syncPerimeterOverlay(display: true)
        refreshPointerHitTest()
    }

    private func handleTapExpand(filter: DrawerFilter) {
        hoverOpenWorkItem?.cancel()
        hoverOpenWorkItem = nil
        hoverCloseWorkItem?.cancel()
        hoverCloseWorkItem = nil
        pendingFastSweepUpgrade = false

        if coordinator.isDrawerOpen && isPinnedOpen && coordinator.selectedFilter == filter {
            closeIsland()
            return
        }
        coordinator.selectedFilter = filter
        openIsland(pinned: true)
    }

    private func openIsland(pinned: Bool) {
        collapseShrinkWorkItem?.cancel()
        collapseShrinkWorkItem = nil
        hoverOpenWorkItem?.cancel()
        hoverOpenWorkItem = nil
        hoverCloseWorkItem?.cancel()
        hoverCloseWorkItem = nil
        pendingFastSweepUpgrade = false

        if pinned {
            isPinnedOpen = true
        }

        if !coordinator.isDrawerOpen {
            if usesPersistentStage {
                // Zero-resize 120Hz path: canvas is already pre-sized; morph synchronously with zero frame drop!
                islandPanel.level = notchScreenLevel
                islandPanel.isDragEnabled = false
                islandPanel.allowKeyWindow = true
                islandPanel.ignoresMouseEvents = false
                islandPanel.orderFrontRegardless()
                coordinator.isHoverAnticipating = false
                coordinator.isDrawerOpen = true
                installGlobalClickMonitor()
                syncPerimeterOverlay(display: false)
                refreshPointerHitTest()
            } else {
                // Floating mode: expand window canvas synchronously without AppKit animation, commit layout, then spring
                isTransitioningDrawer = true
                let targetFrame = expandedPanelFrame()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                islandPanel.level = .floating
                islandPanel.isDragEnabled = false
                islandPanel.allowKeyWindow = true
                islandPanel.ignoresMouseEvents = false
                islandPanel.setFrame(targetFrame, display: false)
                islandPanel.contentView?.layoutSubtreeIfNeeded()
                CATransaction.commit()
                islandPanel.orderFrontRegardless()
                syncPerimeterOverlay(display: false)

                coordinator.isHoverAnticipating = false
                coordinator.isDrawerOpen = true
                isTransitioningDrawer = false
                installGlobalClickMonitor()
            }
        } else {
            isTransitioningDrawer = false
            applyPanelLayout(immediate: false)
        }
    }

    private func closeIsland() {
        hoverOpenWorkItem?.cancel()
        hoverOpenWorkItem = nil
        hoverCloseWorkItem?.cancel()
        hoverCloseWorkItem = nil
        collapseShrinkWorkItem?.cancel()
        collapseShrinkWorkItem = nil
        pendingFastSweepUpgrade = false
        isPinnedOpen = false
        coordinator.isHoverAnticipating = false

        guard coordinator.isDrawerOpen else { return }
        lastCollapseStartedAt = CACurrentMediaTime()
        coordinator.isMoreMenuOpen = false
        coordinator.isPlatformPickerOpen = false
        coordinator.isUsagePopoverOpen = false
        coordinator.isPushSettingsOpen = false
        coordinator.isDrawerOpen = false

        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }

        if usesPersistentStage {
            // Zero-resize collapse: immediately restore click-through outside compact pill while spring smoothly tucks in
            islandPanel.allowKeyWindow = false
            isTransitioningDrawer = false
            refreshPointerHitTest()
        } else {
            // Floating mode: wait for brisk 0.24s spring collapse to finish before shrinking NSPanel
            isTransitioningDrawer = true
            let shrink = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isTransitioningDrawer = false
                    guard !self.coordinator.isDrawerOpen else { return }
                    self.islandPanel.allowKeyWindow = false
                    self.islandPanel.isDragEnabled = (self.coordinator.dockMode == .floating)
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.islandPanel.setFrame(self.compactPanelFrame(), display: true)
                    CATransaction.commit()
                    self.syncPerimeterOverlay(display: true)
                }
            }
            collapseShrinkWorkItem = shrink
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: shrink)
        }
    }

    private func installGlobalClickMonitor() {
        if globalClickMonitor != nil { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.coordinator.isDrawerOpen else { return }
                // Keep drawer open while configuring push settings so user can click DingTalk/Bark/Browser to copy Webhook URLs
                if self.coordinator.isPushSettingsOpen { return }
                let mouse = NSEvent.mouseLocation
                if !self.visibleIslandScreenRect().insetBy(dx: -4, dy: -4).contains(mouse) {
                    self.closeIsland()
                }
            }
        }
    }

    // MARK: - Floating Position Persistence

    private func defaultFloatingTopCenter() -> NSPoint {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: round(visible.midX), y: visible.maxY - 6)
    }

    private func currentFloatingTopCenter() -> NSPoint {
        if let anchor = floatingAnchorTopCenter {
            return anchor
        }
        let resolved = loadSavedFloatingTopCenter() ?? defaultFloatingTopCenter()
        floatingAnchorTopCenter = resolved
        return resolved
    }

    private func saveFloatingTopCenter(_ point: NSPoint) {
        let dict: [String: Double] = ["x": point.x, "y": point.y]
        UserDefaults.standard.set(dict, forKey: positionDefaultsKey)
    }

    private func loadSavedFloatingTopCenter() -> NSPoint? {
        guard let dict = UserDefaults.standard.dictionary(forKey: positionDefaultsKey),
              let x = dict["x"] as? Double,
              let y = dict["y"] as? Double else {
            return nil
        }
        let point = NSPoint(x: x, y: y)
        let onAnyScreen = NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -60, dy: -60).contains(point) }
        return onAnyScreen ? point : nil
    }

    private func clampRectOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let screen = targetScreen() ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return origin }
        let minX = visible.minX + 6
        let maxX = max(minX, visible.maxX - size.width - 6)
        let minY = visible.minY + 6
        let maxY = max(minY, visible.maxY - size.height - 4)
        return NSPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }

    private func resetFloatingPosition() {
        let pt = defaultFloatingTopCenter()
        floatingAnchorTopCenter = pt
        saveFloatingTopCenter(pt)
        coordinator.dockMode = .floating
        saveDockMode(.floating)
        let compact = IslandMetrics.compactIslandSize(for: coordinator)
        let pad = IslandMetrics.floatingCompactPad
        let panelW = compact.width + pad * 2
        let panelH = compact.height + pad * 2
        let frame = NSRect(x: round(pt.x - panelW * 0.5), y: round(pt.y - panelH), width: panelW, height: panelH)
        if coordinator.isDrawerOpen {
            applyPanelLayout(immediate: true)
        } else {
            islandPanel.setFrame(frame, display: true)
            syncPerimeterOverlay(display: true)
        }
    }

    // MARK: - Status Bar Icon

    private lazy var menuBarTakeawayCupIcon: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()

            // 1. Upper 2-tier overhanging domed sip lid
            let lidTop = NSBezierPath(
                roundedRect: NSRect(x: 4.1, y: 13.8, width: 9.8, height: 1.9),
                xRadius: 0.9,
                yRadius: 0.9
            )
            lidTop.fill()

            let lidBase = NSBezierPath(
                roundedRect: NSRect(x: 2.7, y: 12.1, width: 12.6, height: 2.1),
                xRadius: 0.95,
                yRadius: 0.95
            )
            lidBase.fill()

            // 2. Tapered specialty takeaway paper cup body below lid seam
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 3.7, y: 11.2))
            body.line(to: NSPoint(x: 14.3, y: 11.2))
            body.line(to: NSPoint(x: 12.9, y: 2.3))
            body.curve(
                to: NSPoint(x: 11.9, y: 1.5),
                controlPoint1: NSPoint(x: 12.8, y: 1.8),
                controlPoint2: NSPoint(x: 12.4, y: 1.5)
            )
            body.line(to: NSPoint(x: 6.1, y: 1.5))
            body.curve(
                to: NSPoint(x: 5.1, y: 2.3),
                controlPoint1: NSPoint(x: 5.6, y: 1.5),
                controlPoint2: NSPoint(x: 5.2, y: 1.8)
            )
            body.close()
            body.fill()

            // 3. Crisp SF-Symbol-style sleeve grooves & center emblem cutout
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.setBlendMode(.clear)
                ctx.fill(CGRect(x: 3.0, y: 8.65, width: 12.0, height: 0.95))
                ctx.fill(CGRect(x: 3.0, y: 3.85, width: 12.0, height: 0.95))
                ctx.fillEllipse(in: CGRect(x: 7.55, y: 5.25, width: 2.9, height: 2.9))
                ctx.restoreGState()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "智屿"
        return img
    }()

    private func updateStatusBarIcon() {
        guard let button = statusItem?.button else { return }
        button.image = menuBarTakeawayCupIcon

        let alertCount = coordinator.redCount + coordinator.greenCount
        button.title = alertCount > 0 ? " \(alertCount)" : ""
    }

    // MARK: - Actions

    @objc private func selectDailyBudgetMenuAction(_ sender: NSMenuItem) {
        coordinator.setDailyTokenBudget(sender.tag)
    }

    @objc private func openPushSettingsMenuAction() {
        if !islandPanel.isVisible {
            coordinator.isIslandVisible = true
            islandPanel.orderFrontRegardless()
            syncPerimeterOverlay(display: true)
        }
        openIsland(pinned: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            self.coordinator.isMoreMenuOpen = false
            self.coordinator.isPlatformPickerOpen = false
            self.coordinator.isUsagePopoverOpen = false
            self.coordinator.isPushSettingsOpen = true
        }
    }

    @objc private func toggleIslandVisibility() {
        if islandPanel.isVisible {
            closeIsland()
            islandPanel.orderOut(nil)
            coordinator.isIslandVisible = false
            syncPerimeterOverlay(display: false)
        } else {
            coordinator.isIslandVisible = true
            applyPanelLayout(immediate: true)
            islandPanel.orderFrontRegardless()
            syncPerimeterOverlay(display: true)
        }
    }

    @objc private func toggleExpandAction() {
        if !islandPanel.isVisible {
            coordinator.isIslandVisible = true
            islandPanel.orderFrontRegardless()
            syncPerimeterOverlay(display: true)
        }
        if coordinator.isDrawerOpen {
            closeIsland()
        } else {
            openIsland(pinned: true)
        }
    }

    @objc private func enableAllPlatformsMenuAction() {
        coordinator.enableAllApps()
    }

    @objc private func disableAllPlatformsMenuAction() {
        coordinator.setDisabledApps(Set(AIApp.allCases))
    }

    @objc private func togglePlatformMenuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let app = AIApp(rawValue: raw) else { return }
        coordinator.toggleAppEnabled(app)
    }

    @objc private func selectPreviewMoodAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        if raw == "real" {
            coordinator.previewMoodOverride = nil
        } else if let mood = IslandMood(rawValue: raw) {
            coordinator.previewMoodOverride = mood
            if !islandPanel.isVisible {
                coordinator.isIslandVisible = true
                islandPanel.orderFrontRegardless()
                syncPerimeterOverlay(display: true)
            }
        }
    }

    @objc private func selectNotchModeAction() {
        guard findNotchScreen() != nil else { return }
        coordinator.dockMode = .notch
        saveDockMode(.notch)
        applyPanelLayout(immediate: true)
    }

    @objc private func selectTopIslandModeAction() {
        coordinator.dockMode = .topIsland
        saveDockMode(.topIsland)
        applyPanelLayout(immediate: true)
    }

    @objc private func selectFloatingModeAction() {
        coordinator.dockMode = .floating
        saveDockMode(.floating)
        applyPanelLayout(immediate: true)
    }

    private func cycleDockModeAction() {
        let modes: [DockMode] = coordinator.hasNotchScreen
            ? [.notch, .topIsland, .floating]
            : [.topIsland, .floating]
        let idx = modes.firstIndex(of: coordinator.dockMode) ?? 0
        let next = modes[(idx + 1) % modes.count]
        coordinator.dockMode = next
        saveDockMode(next)
        applyPanelLayout(immediate: true)
    }

    @objc private func toggleHoverExpandAction() {
        coordinator.setHoverToExpand(!coordinator.hoverToExpand)
    }

    @objc private func toggleAutoReadGreenAction() {
        coordinator.setAutoReadGreen(!coordinator.autoReadGreen)
    }

    @objc private func resetFloatingPositionAction() {
        if !islandPanel.isVisible {
            coordinator.isIslandVisible = true
            islandPanel.orderFrontRegardless()
        }
        resetFloatingPosition()
    }

    @objc private func markAllGreenReadAction() {
        coordinator.markAllGreenRead()
    }

    @objc private func toggleClaudeHookAction() {
        coordinator.toggleClaudeHook()
    }

    @objc private func requestAccessibilityPermissionAction() {
        coordinator.requestAccessibilityPermission()
    }

    @objc private func toggleLaunchAgentAction() {
        let plistURL = launchAgentURL()
        if isLaunchAgentInstalled() {
            try? FileManager.default.removeItem(at: plistURL)
        } else {
            installLaunchAgent(at: plistURL)
        }
    }

    @objc private func toggleESP32BridgeAction() {
        coordinator.hardwareBridge.isEnabled.toggle()
        if coordinator.hardwareBridge.isEnabled {
            coordinator.syncHardwareBridge(force: true)
        }
    }

    @objc private func toggleESP32USBAction() {
        coordinator.hardwareBridge.usbDirectEnabled.toggle()
        if coordinator.hardwareBridge.usbDirectEnabled {
            coordinator.syncHardwareBridge(force: true)
        }
    }

    @objc private func syncESP32NowAction() {
        coordinator.pokeCompanion()
    }

    @objc private func openESP32ConsoleAction() {
        if let url = coordinator.hardwareBridge.consoleURL {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func selectDiscoveredESP32Action(_ sender: NSMenuItem) {
        guard let dev = sender.representedObject as? ESP32DiscoveredDevice else { return }
        let bridge = coordinator.hardwareBridge
        // If we already know this board's PIN and it wasn't rejected, switch directly in 1 click!
        if !bridge.pairRejected, let saved = bridge.savedDevice(matchingID: dev.id, host: dev.host), !saved.pairCode.isEmpty {
            bridge.quickSwitchToSavedDevice(saved, resolvedHost: dev.host)
            coordinator.syncHardwareBridge(force: true)
            return
        }
        promptESP32Pairing(
            title: "绑定副屏：\(dev.name)（\(dev.boardShortLabel)）",
            subtitle: "请输入 \(dev.name)（\(dev.host)）屏幕上显示的 4 位配对码（支持数字或字母数字，如 A3F9 / 4829）。\n如未显示，轻按机身 BOOT 键即可亮出 15 秒。",
            defaultHost: dev.host,
            defaultCode: bridge.boundDeviceID.caseInsensitiveCompare(dev.id) == .orderedSame
                ? bridge.pairCode
                : "",
            deviceID: dev.id,
            deviceName: dev.name,
            showHostField: false
        )
    }

    @objc private func quickSwitchSavedESP32Action(_ sender: NSMenuItem) {
        guard let saved = sender.representedObject as? ESP32SavedDevice else { return }
        let discoveredHost = coordinator.hardwareBridge.discoveredDevices.first {
            $0.id.caseInsensitiveCompare(saved.id) == .orderedSame
        }?.host
        coordinator.hardwareBridge.quickSwitchToSavedDevice(saved, resolvedHost: discoveredHost)
        coordinator.syncHardwareBridge(force: true)
    }

    @objc private func releaseESP32ForOtherComputerAction() {
        coordinator.hardwareBridge.releaseForOtherComputer()
    }

    @objc private func takeoverESP32Action() {
        if coordinator.hardwareBridge.takeoverActiveOrRecentDevice() {
            coordinator.syncHardwareBridge(force: true)
        }
    }

    private func registerESP32TakeoverHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let handler: EventHandlerUPP = { _, eventRef, userData in
            guard let userData, let eventRef else { return noErr }
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if status == noErr && hkID.signature == OSType(0x41494E48) && hkID.id == 1 {
                let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    delegate.takeoverESP32Action()
                }
            }
            return noErr
        }
        var handlerRef: EventHandlerRef?
        if InstallEventHandler(GetApplicationEventTarget(), handler, 1, &eventType, selfPtr, &handlerRef) == noErr {
            espHotKeyHandlerRef = handlerRef
            let hkID = EventHotKeyID(signature: OSType(0x41494E48), id: 1)
            var hkRef: EventHotKeyRef?
            if RegisterEventHotKey(
                UInt32(kVK_ANSI_E),
                UInt32(controlKey | optionKey),
                hkID,
                GetApplicationEventTarget(),
                0,
                &hkRef
            ) == noErr {
                espTakeoverHotKeyRef = hkRef
            }
        }
    }

    @objc private func configureESP32PairingAction() {
        let bridge = coordinator.hardwareBridge
        promptESP32Pairing(
            title: "绑定 ESP32 桌面副屏",
            subtitle: "填写板子的局域网 IP（如 192.168.1.100）和屏幕上显示的 4 位配对码（如 A3F9 或 4829）。\n同 WiFi 下每块板子只认配对码一致的主人电脑。",
            defaultHost: bridge.customHost.isEmpty ? (bridge.effectiveHost ?? "") : bridge.customHost,
            defaultCode: bridge.pairCode,
            deviceID: bridge.boundDeviceID,
            deviceName: bridge.boundDeviceName,
            showHostField: true
        )
    }

    @objc private func unbindESP32Action() {
        coordinator.hardwareBridge.unbindDevice()
    }

    @objc private func refreshESP32DevicesAction() {
        coordinator.hardwareBridge.refreshDiscovery()
    }

    @objc private func provisionESP32OverUSBAction() {
        let bridge = coordinator.hardwareBridge
        let ports = ESP32HardwareBridge.candidateUSBSerialPorts()
        guard !ports.isEmpty else {
            NSApp.activate(ignoringOtherApps: true)
            let errAlert = NSAlert()
            errAlert.messageText = "未检测到 USB 串口设备"
            errAlert.informativeText = "请先用支持数据传输的 USB 数据线把 ESP32 桌面副屏连到这台 Mac（支持 CH340/CP210x 与 ESP32-C6/S3 原生 USB 口），然后重试。"
            errAlert.runModal()
            return
        }

        bridge.probeUSBDevice { [weak self] info, networks in
            guard self != nil else { return }
            NSApp.activate(ignoringOtherApps: true)

            let alert = NSAlert()
            if let info {
                let savedList = info.savedWifis.isEmpty ? "无" : info.savedWifis.joined(separator: "、")
                alert.messageText = "USB 串口配网：\(info.deviceName)（\(info.boardShortLabel)）"
                alert.informativeText = "串口：\(info.port)\n当前状态：\(info.netMode)（IP：\(info.ip)） · 已存 WiFi：\(savedList)\n选择或输入 2.4GHz WiFi 名称及密码（免密留空即可）："
            } else {
                alert.messageText = "通过 USB 串口给副屏配网"
                alert.informativeText = "已检测到串口 \(ports[0])，但暂未读到设备状态。仍可尝试写入 2.4GHz WiFi 名称与密码（免密留空）："
            }
            alert.addButton(withTitle: "写入 WiFi 并配网")
            alert.addButton(withTitle: "取消")

            let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 92))

            let ssidCombo = NSComboBox(frame: NSRect(x: 0, y: 64, width: 320, height: 26))
            ssidCombo.placeholderString = "选择或输入 2.4GHz WiFi 名称（SSID）"
            ssidCombo.completes = true
            for net in networks {
                ssidCombo.addItem(withObjectValue: net.ssid)
            }
            if let first = networks.first {
                ssidCombo.stringValue = first.ssid
            }
            container.addSubview(ssidCombo)

            let passInput = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 320, height: 24))
            passInput.placeholderString = "WiFi 密码（开放/免密网络留空）"
            container.addSubview(passInput)

            let autoBindCheck = NSButton(
                checkboxWithTitle: "配网后自动绑定此设备到灵动岛",
                target: nil,
                action: nil
            )
            autoBindCheck.frame = NSRect(x: 0, y: 2, width: 320, height: 22)
            autoBindCheck.state = .on
            container.addSubview(autoBindCheck)

            alert.accessoryView = container

            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let ssid = ssidCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let pass = passInput.stringValue
            let autoBind = (autoBindCheck.state == .on)
            guard !ssid.isEmpty else { return }

            bridge.provisionWifiOverUSB(
                port: info?.port ?? ports[0],
                ssid: ssid,
                password: pass,
                autoBind: autoBind
            ) { result in
                NSApp.activate(ignoringOtherApps: true)
                let resAlert = NSAlert()
                resAlert.messageText = result.connected ? "USB 配网成功" : "USB 配网结果"
                resAlert.informativeText = result.message
                resAlert.runModal()
            }
        }
    }

    @objc private func renameESP32DeviceAction() {
        let bridge = coordinator.hardwareBridge
        let alert = NSAlert()
        alert.messageText = "修改 ESP32 板子设备名"
        alert.informativeText = "建议使用英文/数字短名（如 Desk-AMOLED / Office-Pro），会同步显示在板子屏幕和局域网发现列表里。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        input.placeholderString = "例如 Desk-AMOLED"
        input.stringValue = bridge.boundDevice?.name ?? bridge.boundDeviceName
        alert.accessoryView = input

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let newName = input.stringValue
            bridge.renameActiveDevice(to: newName) { ok, errMsg in
                if !ok, let errMsg {
                    let errAlert = NSAlert()
                    errAlert.messageText = "修改设备名失败"
                    errAlert.informativeText = errMsg
                    errAlert.runModal()
                }
            }
        }
    }

    private func promptESP32Pairing(
        title: String,
        subtitle: String,
        defaultHost: String,
        defaultCode: String,
        deviceID: String,
        deviceName: String,
        showHostField: Bool
    ) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = subtitle
        alert.addButton(withTitle: "绑定并同步")
        alert.addButton(withTitle: "取消")

        let containerHeight: CGFloat = showHostField ? 62 : 28
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: containerHeight))

        var hostInput: NSTextField?
        if showHostField {
            let hf = NSTextField(frame: NSRect(x: 0, y: 34, width: 280, height: 24))
            hf.placeholderString = "局域网 IP 或域名（例如 192.168.1.100）"
            hf.stringValue = defaultHost
            container.addSubview(hf)
            hostInput = hf
        }

        let codeInput = NSTextField(frame: NSRect(x: 0, y: 2, width: 280, height: 24))
        codeInput.placeholderString = "输入屏幕上的 4 位配对码（如 A3F9 / 4829）"
        codeInput.stringValue = defaultCode
        container.addSubview(codeInput)
        alert.accessoryView = container

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let code = codeInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let host = showHostField ? hostInput?.stringValue : defaultHost
            coordinator.hardwareBridge.bindDevice(
                id: deviceID,
                name: deviceName.isEmpty ? (host ?? "ESP32") : deviceName,
                host: host,
                pairCode: code
            )
            coordinator.syncHardwareBridge(force: true)
        }
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    private func launchAgentURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist", isDirectory: false)
    }

    private func isLaunchAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL().path)
    }

    private func installLaunchAgent(at url: URL) {
        let execPath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
