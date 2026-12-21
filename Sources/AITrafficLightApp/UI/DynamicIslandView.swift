import AITrafficLightCore
import SwiftUI

enum IslandMetrics {
    static let expandedFusedWidth: CGFloat = 420
    static let expandedFloatingWidth: CGFloat = 396
    static let topEarCompact: CGFloat = 6
    static let topEarExpanded: CGFloat = 14
    static let expandedHorizontalPad: CGFloat = 18
    static let expandedBottomPad: CGFloat = 24
    static let floatingCompactPad: CGFloat = 10
    static let notchWingWidth: CGFloat = 98

    @MainActor
    static func compactIslandSize(for coordinator: MonitorCoordinator) -> CGSize {
        if coordinator.isNotchActive {
            let wing = notchWingWidth
            let width = coordinator.notchPhysicalWidth + wing * 2 + topEarCompact * 2
            let height = max(28, coordinator.notchHeight)
            return CGSize(width: width, height: height)
        } else if coordinator.dockMode == .topIsland {
            return CGSize(width: 196, height: 34)
        } else {
            return CGSize(width: 184, height: 36)
        }
    }

    static let taskRowHeight: CGFloat = 46
    static let taskRowSpacing: CGFloat = 5
    static let taskListVerticalPad: CGFloat = 10
    static let taskListMaxScrollHeight: CGFloat = 162

    @MainActor
    static func expandedListHeight(for count: Int) -> CGFloat {
        if count <= 0 {
            return 54
        }
        let exact = CGFloat(count) * taskRowHeight
            + CGFloat(max(0, count - 1)) * taskRowSpacing
            + taskListVerticalPad * 2
        return min(taskListMaxScrollHeight, exact)
    }

    @MainActor
    static func minPopoverHeight(for coordinator: MonitorCoordinator) -> CGFloat {
        if coordinator.isPushSettingsOpen {
            return 318
        }
        if coordinator.isUsagePopoverOpen {
            return max(226, 154 + CGFloat(min(6, max(1, coordinator.usageSnapshot.byApp.count))) * 19)
        }
        if coordinator.isMoreMenuOpen {
            let floatingBonus: CGFloat = coordinator.dockMode == .floating ? 27 : 0
            let axBonus: CGFloat = coordinator.isAccessibilityTrusted ? 0 : 27
            return 221 + floatingBonus + axBonus
        }
        if coordinator.isPlatformPickerOpen {
            return 196
        }
        return 0
    }

    @MainActor
    static func expandedIslandSize(for coordinator: MonitorCoordinator) -> CGSize {
        let width = coordinator.isFusedToTop ? expandedFusedWidth : expandedFloatingWidth
        let notchClearance: CGFloat = coordinator.isNotchActive ? max(28, coordinator.notchHeight - 2) : 26
        let baseListHeight = expandedListHeight(for: coordinator.filteredTasks.count)
        let listHeight = max(baseListHeight, minPopoverHeight(for: coordinator))
        // Minimalist chrome: hero (50 + top 8/6 + bottom 12) + hairline (0.5) + bottom cushion (8)
        let baseChrome: CGFloat = coordinator.isNotchActive ? 80 : 78
        let errorBannerHeight: CGFloat = (coordinator.claudeHookErrorMessage?.isEmpty == false) ? 32 : 0
        let height = notchClearance + baseChrome + listHeight + errorBannerHeight
        return CGSize(width: width, height: height)
    }

    @MainActor
    static func maxStageHeight(for coordinator: MonitorCoordinator) -> CGFloat {
        let notchClearance: CGFloat = coordinator.isNotchActive ? max(38, coordinator.notchHeight) : 28
        let baseChrome: CGFloat = 92
        let maxListOrPopover: CGFloat = 330
        let errorBannerHeight: CGFloat = 36
        let topPad: CGFloat = coordinator.isFusedToTop ? 0 : 8
        return notchClearance + baseChrome + maxListOrPopover + errorBannerHeight + expandedBottomPad + topPad + 10
    }
}

struct DynamicIslandView: View {
    @ObservedObject var coordinator: MonitorCoordinator
    let onTapExpand: (DrawerFilter) -> Void
    let onHoverChanged: (Bool) -> Void
    let onCycleDockMode: () -> Void
    let onResetPosition: () -> Void
    let onClose: () -> Void
    var staticTime: Double? = nil
    var forceEasterEgg: Bool = false

    @State private var draftDisabledApps: Set<AIApp> = []
    @State private var draftPushConfig: RemotePushConfig = RemotePushConfig()
    @State private var isHeroCoffeeHovered: Bool = false
    @State private var isTokenPillHovered: Bool = false
    @State private var heroRippleScale: CGFloat = 0.84
    @State private var heroRippleOpacity: Double = 0.0

    private var islandSize: CGSize {
        if coordinator.isDrawerOpen {
            return IslandMetrics.expandedIslandSize(for: coordinator)
        }
        let base = IslandMetrics.compactIslandSize(for: coordinator)
        if coordinator.isHoverAnticipating && coordinator.hoverToExpand {
            // 0ms Apple Dynamic Island "magnetic wake" liquid stretch on cursor touch
            return CGSize(width: base.width + 6, height: base.height + 2)
        }
        return base
    }

    private var islandShape: NotchIslandShape {
        NotchIslandShape(
            topEarRadius: coordinator.isDrawerOpen ? IslandMetrics.topEarExpanded : IslandMetrics.topEarCompact,
            bottomCornerRadius: coordinator.isDrawerOpen ? 26 : (coordinator.isFusedToTop ? 11 : 18),
            fusedToTop: coordinator.isFusedToTop
        )
    }

    var body: some View {
        let size = islandSize
        let mood = coordinator.activeMood
        let fused = coordinator.isFusedToTop
        let expanded = coordinator.isDrawerOpen
        let anticipating = !expanded && coordinator.isHoverAnticipating && coordinator.hoverToExpand

        ZStack(alignment: .top) {
            // Apple Space-Gray Minimalist Frosted Glass
            appleFrostedGlassSurface(mood: mood, fused: fused, expanded: expanded)
                .clipShape(islandShape)
                .overlay(
                    islandShape
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(fused ? (expanded ? 0.12 : 0.08) : (expanded ? 0.22 : 0.24)),
                                    Color.white.opacity(expanded ? 0.07 : 0.08),
                                    mood == .idle
                                        ? Color.white.opacity(expanded ? 0.10 : 0.10)
                                        : mood.accentColor.opacity(expanded ? 0.22 : (anticipating ? 0.42 : 0.24))
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: expanded ? 0.75 : 0.7
                        )
                        .clipShape(islandShape)
                )

            // Foreground content
            if expanded {
                expandedContent
                    .transition(
                        .asymmetric(
                            insertion: .modifier(
                                active: LiquidBlurModifier(blur: 4.0, scale: 0.965, opacity: 0.0),
                                identity: LiquidBlurModifier(blur: 0.0, scale: 1.0, opacity: 1.0)
                            ),
                            removal: .modifier(
                                active: LiquidBlurModifier(blur: 2.5, scale: 0.98, opacity: 0.0),
                                identity: LiquidBlurModifier(blur: 0.0, scale: 1.0, opacity: 1.0)
                            )
                        )
                    )
                    .overlay(alignment: .topTrailing) {
                        if coordinator.isMoreMenuOpen {
                            ZStack(alignment: .topTrailing) {
                                Color.black.opacity(0.28)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                                            coordinator.isMoreMenuOpen = false
                                        }
                                    }

                                moreMenuPopover
                                    .padding(.trailing, coordinator.isFusedToTop ? (IslandMetrics.topEarExpanded + 14) : 16)
                                    .padding(.top, coordinator.isNotchActive ? (max(28, coordinator.notchHeight - 2) + 46) : 72)
                                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if coordinator.isPlatformPickerOpen {
                            ZStack(alignment: .bottomTrailing) {
                                Color.black.opacity(0.32)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                            coordinator.isPlatformPickerOpen = false
                                        }
                                    }

                                platformPickerPopover
                                    .padding(.trailing, coordinator.isFusedToTop ? (IslandMetrics.topEarExpanded + 14) : 16)
                                    .padding(.bottom, 14)
                                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if coordinator.isUsagePopoverOpen {
                            ZStack(alignment: .bottom) {
                                Color.black.opacity(0.32)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                            coordinator.isUsagePopoverOpen = false
                                        }
                                    }

                                usagePopover
                                    .padding(.horizontal, coordinator.isFusedToTop ? (IslandMetrics.topEarExpanded + 14) : 16)
                                    .padding(.bottom, 14)
                                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottom)))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if coordinator.isPushSettingsOpen {
                            ZStack(alignment: .bottom) {
                                Color.black.opacity(0.36)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                            coordinator.isPushSettingsOpen = false
                                        }
                                    }

                                pushSettingsPopover
                                    .padding(.horizontal, coordinator.isFusedToTop ? (IslandMetrics.topEarExpanded + 12) : 14)
                                    .padding(.bottom, 12)
                                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottom)))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
            } else {
                compactContent
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipShape(islandShape)
        .shadow(
            color: Color.black.opacity(expanded ? 0.42 : (fused ? 0.14 : 0.30)),
            radius: expanded ? 18 : (fused ? 4 : 11),
            x: 0,
            y: expanded ? 10 : (fused ? 1.5 : 5)
        )
        .contentShape(islandShape)
        .padding(.top, fused ? 0 : 8)
        .animation(
            coordinator.isDrawerOpen
                ? .spring(response: 0.27, dampingFraction: 0.84)
                : .spring(response: 0.21, dampingFraction: 0.90),
            value: coordinator.isDrawerOpen
        )
        .animation(.easeInOut(duration: 0.36), value: mood)
        .animation(.spring(response: 0.14, dampingFraction: 0.80), value: coordinator.isHoverAnticipating)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: coordinator.selectedFilter)
        .animation(.spring(response: 0.25, dampingFraction: 0.86), value: coordinator.effectiveTasks.count)
        .animation(.spring(response: 0.25, dampingFraction: 0.86), value: coordinator.filteredTasks.count)
        .animation(.spring(response: 0.20, dampingFraction: 0.88), value: coordinator.isMoreMenuOpen)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: coordinator.isPlatformPickerOpen)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: coordinator.isUsagePopoverOpen)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: coordinator.isPushSettingsOpen)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .onChange(of: coordinator.isDrawerOpen) { _, open in
            if !open {
                coordinator.isMoreMenuOpen = false
                coordinator.isPlatformPickerOpen = false
                coordinator.isUsagePopoverOpen = false
                coordinator.isPushSettingsOpen = false
            }
        }
        .onAppear {
            draftDisabledApps = coordinator.disabledApps
            draftPushConfig = coordinator.pushConfig
        }
        .onChange(of: coordinator.isPushSettingsOpen) { _, open in
            if open {
                draftPushConfig = coordinator.pushConfig
                coordinator.clearPushTestStatus()
            }
        }
    }

    // MARK: - Apple Frosted Glass Backdrop Stack

    @ViewBuilder
    private func appleFrostedGlassSurface(mood: IslandMood, fused: Bool, expanded: Bool) -> some View {
        let isCompactHardwareNotch = coordinator.isNotchActive && !expanded
        let liveGlass = (staticTime == nil)
        ZStack {
            // Layer 1: Native macOS vibrancy blur
            if liveGlass {
                VisualEffectView(
                    material: .hudWindow,
                    blendingMode: .behindWindow,
                    emphasized: true
                )
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
            }

            // Layer 2: Restrained neutral Apple Space-Gray translucent veil (no purple/blue wash)
            LinearGradient(
                colors: isCompactHardwareNotch
                    ? [
                        Color(white: 0.04).opacity(liveGlass ? 0.76 : 0.90),
                        Color(white: 0.08).opacity(liveGlass ? 0.64 : 0.80)
                    ]
                    : [
                        Color(white: 0.13).opacity(liveGlass ? (expanded ? 0.56 : 0.52) : (expanded ? 0.72 : 0.68)),
                        Color(white: 0.07).opacity(liveGlass ? (expanded ? 0.70 : 0.62) : (expanded ? 0.84 : 0.78))
                    ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Layer 3: Subtle hardware-notch seamless top blend
            if coordinator.isNotchActive && expanded {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.55), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: max(32, coordinator.notchHeight + 4))
                    Spacer(minLength: 0)
                }
            }

            // Layer 4: Whisper-soft overhead glass specular sheen (no colored neon flood)
            LinearGradient(
                colors: [
                    Color.white.opacity(isCompactHardwareNotch ? 0.04 : (expanded ? 0.07 : 0.09)),
                    Color.clear
                ],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.30)
            )
        }
    }

    // MARK: - Compact Island Content

    @ViewBuilder
    private var compactContent: some View {
        if coordinator.isNotchActive {
            notchCompactBar
        } else {
            pillCompactBar
        }
    }

    private func compactStatusLabel(for mood: IslandMood) -> String {
        switch mood {
        case .idle: return "静置"
        case .working: return "冲泡"
        case .attention: return "停冲"
        case .done: return "满杯"
        }
    }

    private func compactStatusColor(for mood: IslandMood) -> Color {
        switch mood {
        case .idle: return Color.white.opacity(0.46)
        case .working: return Color(red: 0.98, green: 0.80, blue: 0.42).opacity(0.92)
        case .attention: return Color(red: 1.0, green: 0.50, blue: 0.50).opacity(0.96)
        case .done: return Color(red: 0.34, green: 0.92, blue: 0.64).opacity(0.94)
        }
    }

    private var notchCompactBar: some View {
        let wing = IslandMetrics.notchWingWidth
        let mood = coordinator.activeMood
        let barHeight = max(28, coordinator.notchHeight)

        return HStack(spacing: 0) {
            // Left wing (98pt): 1:1 mirror of right traffic-light capsule (11pt leading + 83pt capsule + 4pt trailing = 98pt)
            Button {
                onTapExpand(.all)
            } label: {
                HStack(spacing: 5) {
                    CompanionRendererView(
                        theme: coordinator.theme,
                        mood: mood,
                        size: 22,
                        stageWidth: 22,
                        isCompactStage: true,
                        allowExcursionHandoff: false,
                        pokeNonce: coordinator.pokeNonce,
                        sharedLastPokeTime: coordinator.lastPokeTimestamp,
                        sharedLastMoodCameoTime: coordinator.lastMoodCameoTimestamp,
                        sharedLastDoneEnteredTime: coordinator.lastDoneEnteredTimestamp,
                        isPaused: !coordinator.isIslandVisible,
                        timelineInterval: coordinator.animationTimelineInterval(for: mood, isCompact: true),
                        useCustomTimelineInterval: true,
                        staticTime: staticTime,
                        forceEasterEgg: forceEasterEgg
                    )

                    Text(compactStatusLabel(for: mood))
                        .font(.system(size: 11.2, weight: .semibold, design: .rounded))
                        .foregroundStyle(compactStatusColor(for: mood))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.22), value: mood)
                }
                .frame(width: 83, height: 24)
                .background(Color.white.opacity(0.075), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                )
                .padding(.leading, 11)
                .padding(.trailing, 4)
                .frame(width: wing, height: barHeight, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Hardware camera notch dead zone
            Color.clear
                .frame(width: coordinator.notchPhysicalWidth, height: barHeight)
                .contentShape(Rectangle())
                .onTapGesture {
                    onTapExpand(.all)
                }

            // Right wing (98pt): pixel-for-pixel match with upstream AITrafficLight b8acee0
            // (4pt leading from notch right edge + 83pt recessed capsule housing + 11pt trailing = 98pt)
            UpstreamTrafficLightsRow(
                coordinator: coordinator,
                compact: true,
                staticTime: staticTime,
                onTapLight: onTapExpand
            )
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Color.white.opacity(0.075), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
            )
            .padding(.leading, 4)
            .padding(.trailing, 11)
            .frame(width: wing, height: barHeight, alignment: .leading)
        }
        .padding(.horizontal, IslandMetrics.topEarCompact)
    }

    private var pillCompactBar: some View {
        let mood = coordinator.activeMood
        let isTopIsland = (coordinator.dockMode == .topIsland)
        let height: CGFloat = isTopIsland ? 34 : 36

        return HStack(spacing: 8) {
            Button {
                onTapExpand(.all)
            } label: {
                HStack(spacing: 4.5) {
                    CompanionRendererView(
                        theme: coordinator.theme,
                        mood: mood,
                        size: 22,
                        stageWidth: 22,
                        isCompactStage: true,
                        allowExcursionHandoff: false,
                        pokeNonce: coordinator.pokeNonce,
                        sharedLastPokeTime: coordinator.lastPokeTimestamp,
                        sharedLastMoodCameoTime: coordinator.lastMoodCameoTimestamp,
                        sharedLastDoneEnteredTime: coordinator.lastDoneEnteredTimestamp,
                        isPaused: !coordinator.isIslandVisible,
                        timelineInterval: coordinator.animationTimelineInterval(for: mood, isCompact: true),
                        useCustomTimelineInterval: true,
                        staticTime: staticTime,
                        forceEasterEgg: forceEasterEgg
                    )

                    Text(compactStatusLabel(for: mood))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(compactStatusColor(for: mood))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.22), value: mood)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Color.white.opacity(0.075), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 2)

            if isTopIsland {
                UpstreamTrafficLightsRow(
                    coordinator: coordinator,
                    compact: true,
                    staticTime: staticTime,
                    onTapLight: onTapExpand
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Color.white.opacity(0.075), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                )
            } else {
                UpstreamTrafficLightsRow(
                    coordinator: coordinator,
                    compact: false,
                    staticTime: staticTime,
                    onTapLight: onTapExpand
                )
            }
        }
        .padding(.horizontal, coordinator.isFusedToTop ? (IslandMetrics.topEarCompact + 10) : 10)
        .frame(height: height)
        .contentShape(Rectangle())
        .onTapGesture {
            onTapExpand(.all)
        }
    }

    // MARK: - Expanded Dynamic Island Content

    private var expandedContent: some View {
        let sideInset: CGFloat = coordinator.isFusedToTop ? (IslandMetrics.topEarExpanded + 16) : 18

        return VStack(spacing: 0) {
            notchTopFlankBar
                .padding(.horizontal, sideInset)
                .padding(.top, coordinator.isNotchActive ? 0 : 2)
                .frame(height: coordinator.isNotchActive ? max(28, coordinator.notchHeight - 2) : 26)

            heroCompanionHeader
                .padding(.horizontal, sideInset)
                .padding(.top, coordinator.isNotchActive ? 8 : 6)
                .padding(.bottom, 12)

            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(height: 0.5)
                .padding(.horizontal, sideInset)

            taskListArea(sideInset: sideInset)

            if let hookError = coordinator.claudeHookErrorMessage, !hookError.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.orange)
                    Text(hookError)
                        .font(.system(size: 10.2))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, sideInset)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.12))
            }

            Spacer().frame(height: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var notchTopFlankBar: some View {
        HStack {
            HStack(spacing: 5) {
                Circle()
                    .fill(coordinator.activeMood.accentColor)
                    .frame(width: 5.5, height: 5.5)
                Text("智屿")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.76))
                Text("ZhiIsle")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.36))
            }

            Spacer()

            if coordinator.previewMoodOverride != nil && staticTime == nil {
                Button {
                    coordinator.previewMoodOverride = nil
                } label: {
                    Text("退出试看")
                        .font(.system(size: 9.8, weight: .medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                flankTokenPill
            }
        }
    }

    private var flankTokenPill: some View {
        let totalTokens = coordinator.usageSnapshot.todayTotalTokens
        let totalText = UsageSnapshot.formatTokens(totalTokens)
        let isOpen = coordinator.isUsagePopoverOpen
        let isExceeded = coordinator.isBudgetExceeded
        let isWarning = coordinator.isBudgetWarning

        let iconColor: Color = {
            if isExceeded { return IslandMood.attention.accentColor }
            if isWarning { return Color.orange }
            if isOpen { return Color(red: 0.45, green: 0.86, blue: 1.0) }
            return Color(red: 0.94, green: 0.78, blue: 0.52).opacity(isTokenPillHovered ? 0.95 : 0.72)
        }()

        let fillColor: Color = {
            if isExceeded { return IslandMood.attention.accentColor.opacity(isTokenPillHovered ? 0.24 : 0.16) }
            if isWarning { return Color.orange.opacity(isTokenPillHovered ? 0.22 : 0.14) }
            if isOpen { return Color.white.opacity(0.14) }
            return Color.white.opacity(isTokenPillHovered ? 0.105 : 0.05)
        }()

        let borderColor: Color = {
            if isExceeded { return IslandMood.attention.accentColor.opacity(0.44) }
            if isWarning { return Color.orange.opacity(0.40) }
            if isOpen { return Color.white.opacity(0.22) }
            return Color.white.opacity(isTokenPillHovered ? 0.17 : 0.08)
        }()

        return Button {
            let willOpen = !coordinator.isUsagePopoverOpen
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                coordinator.isMoreMenuOpen = false
                coordinator.isPlatformPickerOpen = false
                coordinator.isPushSettingsOpen = false
                coordinator.isUsagePopoverOpen = willOpen
            }
            if willOpen {
                coordinator.refreshNow(forceUsage: true)
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "bolt.fill")
                    .font(.system(size: 8.2, weight: .bold))
                    .foregroundStyle(iconColor)

                Text("今日")
                    .font(.system(size: 9.2, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(isTokenPillHovered || isOpen ? 0.58 : 0.40))

                Text(totalText)
                    .font(.system(size: 10.2, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(
                        isExceeded
                            ? IslandMood.attention.accentColor
                            : (isWarning ? Color.orange : Color.white.opacity(isTokenPillHovered || isOpen ? 0.94 : 0.74))
                    )
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(fillColor, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 0.55)
            )
            .animation(.easeOut(duration: 0.15), value: isTokenPillHovered)
            .animation(.easeOut(duration: 0.18), value: isOpen)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.94))
        .onHover { isTokenPillHovered = $0 }
        .help("今日 Token 用量：\(totalText)（点击查看各平台明细与预算）")
    }

    private var heroCompanionHeader: some View {
        let mood = coordinator.activeMood
        return HStack(spacing: 12) {
            Button {
                coordinator.pokeCompanion()
                heroRippleScale = 0.84
                heroRippleOpacity = 0.45
                withAnimation(.easeOut(duration: 0.48)) {
                    heroRippleScale = 1.18
                    heroRippleOpacity = 0.0
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(isHeroCoffeeHovered ? 0.085 : 0.055))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    Color.white.opacity(isHeroCoffeeHovered ? 0.22 : 0.10),
                                    lineWidth: isHeroCoffeeHovered ? 0.7 : 0.55
                                )
                        )

                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(coordinator.theme.chipAccent.opacity(heroRippleOpacity), lineWidth: 1.1)
                        .scaleEffect(heroRippleScale)
                        .allowsHitTesting(false)

                    CompanionRendererView(
                        theme: coordinator.theme,
                        mood: mood,
                        size: 44,
                        pokeNonce: coordinator.pokeNonce,
                        sharedLastPokeTime: coordinator.lastPokeTimestamp,
                        sharedLastMoodCameoTime: coordinator.lastMoodCameoTimestamp,
                        sharedLastDoneEnteredTime: coordinator.lastDoneEnteredTimestamp,
                        isPaused: !coordinator.isIslandVisible,
                        timelineInterval: coordinator.animationTimelineInterval(for: mood, isCompact: false),
                        useCustomTimelineInterval: true,
                        staticTime: staticTime,
                        forceEasterEgg: forceEasterEgg
                    )
                }
                .frame(width: 50, height: 50)
                .animation(.easeOut(duration: 0.15), value: isHeroCoffeeHovered)
            }
            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.91))
            .onHover { isHeroCoffeeHovered = $0 }
            .help("点一下咖啡，召唤小智彩蛋")

            VStack(alignment: .leading, spacing: 3.5) {
                Text(
                    coordinator.theme.headline(
                        mood: mood,
                        red: coordinator.redCount,
                        yellow: coordinator.yellowCount,
                        green: coordinator.greenCount
                    )
                )
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)

                HStack(spacing: 6) {
                    if let pokeText = coordinator.pokeToastText {
                        Text(pokeText)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(coordinator.theme.chipAccent)
                            .lineLimit(1)
                            .transition(.opacity.combined(with: .offset(y: 2)))
                    } else {
                        Text(
                            coordinator.theme.subtitle(
                                mood: mood,
                                red: coordinator.redCount,
                                yellow: coordinator.yellowCount,
                                green: coordinator.greenCount
                            )
                        )
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                        .transition(.opacity)
                    }

                    if coordinator.selectedFilter != .all {
                        Button {
                            coordinator.selectedFilter = .all
                        } label: {
                            Text("查看全部")
                                .font(.system(size: 9.8, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.09), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .animation(.easeInOut(duration: 0.20), value: coordinator.pokeToastText)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if coordinator.greenCount > 0 {
                    Button {
                        coordinator.markAllGreenRead()
                    } label: {
                        Text("全部已读")
                            .font(.system(size: 10.2, weight: .medium, design: .rounded))
                            .foregroundStyle(IslandMood.done.accentColor.opacity(0.92))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.07), in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                        coordinator.isPlatformPickerOpen = false
                        coordinator.isUsagePopoverOpen = false
                        coordinator.isPushSettingsOpen = false
                        coordinator.isMoreMenuOpen.toggle()
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(coordinator.isMoreMenuOpen ? 0.92 : 0.56))
                        .frame(width: 24, height: 24)
                        .background(
                            Color.white.opacity(coordinator.isMoreMenuOpen ? 0.14 : 0.06),
                            in: Circle()
                        )
                }
                .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
                .help("更多设置（平台 / 用量 / 推送 / 停靠 / 权限）")

                Button(action: onClose) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.56))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.06), in: Circle())
                }
                .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
                .help("收起 (Esc)")
            }
        }
    }

    private var moreMenuPopover: some View {
        let totalText = UsageSnapshot.formatTokens(coordinator.usageSnapshot.todayTotalTokens)
        let pushOn = coordinator.pushConfig.enabled && coordinator.pushConfig.hasAnyEnabledTarget

        return VStack(alignment: .leading, spacing: 2) {
            moreMenuNavRow(icon: "square.grid.2x2", title: "监控平台", detail: coordinator.platformSummaryLabel) {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    coordinator.isMoreMenuOpen = false
                    draftDisabledApps = coordinator.disabledApps
                    coordinator.isPlatformPickerOpen = true
                }
            }

            moreMenuNavRow(icon: "bolt", title: "今日 Token", detail: totalText) {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    coordinator.isMoreMenuOpen = false
                    coordinator.isUsagePopoverOpen = true
                }
                coordinator.refreshNow(forceUsage: true)
            }

            moreMenuNavRow(icon: pushOn ? "bell.badge" : "bell", title: "手机 / 手表推送", detail: pushOn ? "已开启" : "未开启") {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    coordinator.isMoreMenuOpen = false
                    draftPushConfig = coordinator.pushConfig
                    coordinator.clearPushTestStatus()
                    coordinator.isPushSettingsOpen = true
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
                .padding(.vertical, 3)

            moreMenuActionRow(icon: dockIconName, title: "显示位置", detail: coordinator.dockMode.label) {
                onCycleDockMode()
            }

            if coordinator.dockMode == .floating {
                moreMenuActionRow(icon: "arrow.up.to.line", title: "重置悬浮居中", detail: nil) {
                    onResetPosition()
                }
            }

            moreMenuActionRow(
                icon: "terminal",
                title: "Claude Hook",
                detail: coordinator.isClaudeHookInstalled ? "已开" : "未开",
                detailTint: coordinator.isClaudeHookInstalled ? IslandMood.done.accentColor : Color.orange
            ) {
                coordinator.toggleClaudeHook()
            }

            if !coordinator.isAccessibilityTrusted {
                moreMenuActionRow(icon: "hand.raised", title: "开启辅助功能权限", detail: "去授权", detailTint: Color.orange) {
                    coordinator.requestAccessibilityPermission()
                }
            }

            moreMenuActionRow(
                icon: coordinator.hoverToExpand ? "cursorarrow.motionlines" : "cursorarrow",
                title: "滑入自动展开",
                detail: coordinator.hoverToExpand ? "已开" : "已关"
            ) {
                coordinator.setHoverToExpand(!coordinator.hoverToExpand)
            }

            moreMenuActionRow(icon: "arrow.clockwise", title: "立即刷新", detail: nil) {
                coordinator.refreshNow(forceUsage: true)
                withAnimation(.spring(response: 0.18, dampingFraction: 0.88)) {
                    coordinator.isMoreMenuOpen = false
                }
            }
        }
        .padding(7)
        .frame(width: 232)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color(white: 0.10).opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.65)
        )
        .shadow(color: Color.black.opacity(0.46), radius: 14, x: 0, y: 8)
    }

    private func moreMenuNavRow(icon: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        MoreMenuRowView(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.60))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11.2, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                Spacer(minLength: 4)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.48))
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.32))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private func moreMenuActionRow(
        icon: String,
        title: String,
        detail: String?,
        detailTint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        MoreMenuRowView(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.60))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11.2, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                Spacer(minLength: 4)
                if let detail {
                    Text(detail)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(detailTint ?? .white.opacity(0.50))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 5.5) {
            ForEach(DrawerFilter.allCases) { filter in
                IslandFilterPill(
                    title: filter.label,
                    count: countFor(filter),
                    tint: colorFor(filter),
                    isSelected: coordinator.selectedFilter == filter
                ) {
                    coordinator.selectedFilter = filter
                }
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    coordinator.isUsagePopoverOpen = false
                    coordinator.isPushSettingsOpen = false
                    if !coordinator.isPlatformPickerOpen {
                        draftDisabledApps = coordinator.disabledApps
                    }
                    coordinator.isPlatformPickerOpen.toggle()
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 9.2, weight: .semibold))
                        .foregroundStyle(coordinator.isAllAppsEnabled ? .white.opacity(0.74) : coordinator.theme.chipAccent)
                    Text("平台：\(coordinator.platformSummaryLabel)")
                        .font(.system(size: 10.2, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                    Image(systemName: coordinator.isPlatformPickerOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.2, weight: .bold))
                        .foregroundStyle(.white.opacity(0.62))
                }
                .foregroundStyle(.white.opacity(coordinator.isAllAppsEnabled ? 0.86 : 0.98))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(
                            coordinator.isPlatformPickerOpen || !coordinator.isAllAppsEnabled
                                ? coordinator.theme.chipAccent.opacity(0.24)
                                : Color.white.opacity(0.10)
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            coordinator.isPlatformPickerOpen || !coordinator.isAllAppsEnabled
                                ? coordinator.theme.chipAccent.opacity(0.54)
                                : Color.white.opacity(0.16),
                            lineWidth: 0.7
                        )
                )
            }
            .buttonStyle(.plain)
            .help("勾选要监控的 AI Agent 平台（默认全量，取消勾选后停止该平台监控与亮灯）")
        }
    }

    private var platformPickerPopover: some View {
        VStack(alignment: .leading, spacing: 5.5) {
            platformPickerHeader
            Rectangle()
                .fill(Color.white.opacity(0.13))
                .frame(height: 0.75)
            platformPickerGrid
            Rectangle()
                .fill(Color.white.opacity(0.13))
                .frame(height: 0.75)
            platformPickerFooter
        }
        .padding(9)
        .frame(width: 318)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.85)
        )
        .shadow(color: Color.black.opacity(0.58), radius: 16, x: 0, y: 8)
    }

    private var platformPickerHeader: some View {
        let allApps = AIApp.allCases
        let isDraftAll = draftDisabledApps.isEmpty
        let isDraftNone = (draftDisabledApps.count >= allApps.count)

        return HStack(spacing: 5) {
            Text("监控的 Agent 平台")
                .font(.system(size: 10.6, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                draftDisabledApps.removeAll()
            } label: {
                Text("全选")
                    .font(.system(size: 9.6, weight: .semibold, design: .rounded))
                    .foregroundStyle(isDraftAll ? IslandMood.done.accentColor : .white.opacity(0.76))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(isDraftAll ? IslandMood.done.accentColor.opacity(0.20) : Color.white.opacity(0.10))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(isDraftAll ? IslandMood.done.accentColor.opacity(0.45) : Color.white.opacity(0.14), lineWidth: 0.6)
                    )
            }
            .buttonStyle(.plain)

            Button {
                draftDisabledApps = Set(allApps)
            } label: {
                Text("全不选")
                    .font(.system(size: 9.6, weight: .semibold, design: .rounded))
                    .foregroundStyle(isDraftNone ? Color.orange : .white.opacity(0.76))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(isDraftNone ? Color.orange.opacity(0.20) : Color.white.opacity(0.10))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(isDraftNone ? Color.orange.opacity(0.45) : Color.white.opacity(0.14), lineWidth: 0.6)
                    )
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                    coordinator.isPlatformPickerOpen = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.2, weight: .bold))
                    .foregroundStyle(.white.opacity(0.70))
                    .frame(width: 18, height: 18)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .help("关闭并返回（不保存未确认改动）")
        }
        .padding(.horizontal, 2)
    }

    private var platformPickerGrid: some View {
        let columns = [
            GridItem(.flexible(minimum: 120), spacing: 5),
            GridItem(.flexible(minimum: 120), spacing: 5)
        ]
        return LazyVGrid(columns: columns, spacing: 4.5) {
            ForEach(AIApp.allCases, id: \.self) { app in
                platformPickerRow(for: app)
            }
        }
    }

    private func platformPickerRow(for app: AIApp) -> some View {
        let enabled = !draftDisabledApps.contains(app)
        let tint = tintColor(for: app)
        return Button {
            if draftDisabledApps.contains(app) {
                draftDisabledApps.remove(app)
            } else {
                draftDisabledApps.insert(app)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: enabled ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(enabled ? tint : .white.opacity(0.36))
                Text(app.selectorTitle)
                    .font(.system(size: 10.6, weight: enabled ? .medium : .regular))
                    .foregroundStyle(.white.opacity(enabled ? 0.94 : 0.48))
                    .lineLimit(1)
                Spacer(minLength: 2)
                AIAppLogoMark(app: app, size: 11.5, muted: !enabled)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(enabled ? Color.white.opacity(0.07) : Color.white.opacity(0.02))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(enabled ? tint.opacity(0.28) : Color.white.opacity(0.06), lineWidth: 0.6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var platformPickerFooter: some View {
        let total = AIApp.allCases.count
        let draftEnabledCount = max(0, total - draftDisabledApps.count)
        let isDraftAll = draftDisabledApps.isEmpty
        let isDraftNone = (draftEnabledCount == 0)
        let hasChanges = (draftDisabledApps != coordinator.disabledApps)
        let summaryText = isDraftAll
            ? "全量监控 (\(total)/\(total))"
            : (isDraftNone ? "未选任何平台" : "已选 \(draftEnabledCount)/\(total)")

        return HStack(spacing: 6) {
            Text(summaryText)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(isDraftNone ? Color.orange.opacity(0.92) : .white.opacity(0.62))

            Spacer(minLength: 4)

            Button {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                    coordinator.isPlatformPickerOpen = false
                }
            } label: {
                Text("取消")
                    .font(.system(size: 10.4, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.78))
                    .padding(.horizontal, 9.5)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.65))
            }
            .buttonStyle(.plain)

            Button {
                coordinator.setDisabledApps(draftDisabledApps)
                withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                    coordinator.isPlatformPickerOpen = false
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.2, weight: .bold))
                    Text(hasChanges ? "确认应用" : "完成")
                        .font(.system(size: 10.4, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(Color(red: 0.05, green: 0.14, blue: 0.10))
                .padding(.horizontal, 10.5)
                .padding(.vertical, 4)
                .background(Capsule().fill(IslandMood.done.accentColor))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
    }

    private func tintColor(for app: AIApp) -> Color {
        AIAppBrandStyle.primaryColor(for: app)
    }

    @ViewBuilder
    private func taskListArea(sideInset: CGFloat) -> some View {
        let items = coordinator.filteredTasks
        let baseHeight = IslandMetrics.expandedListHeight(for: items.count)
        let viewportHeight = max(baseHeight, IslandMetrics.minPopoverHeight(for: coordinator))
        let isScrollable = items.count >= 3

        if items.isEmpty {
            Text(emptyStateText)
                .font(.system(size: 11.2))
                .foregroundStyle(.white.opacity(0.42))
                .frame(maxWidth: .infinity)
                .frame(height: viewportHeight)
        } else if staticTime != nil {
            VStack(spacing: IslandMetrics.taskRowSpacing) {
                ForEach(items) { task in
                    IslandTaskRow(
                        task: task,
                        contextUsage: coordinator.contextUsage(for: task),
                        justJumped: coordinator.jumpedTaskKey == task.uniqueKey,
                        onJump: {
                            coordinator.jump(to: task)
                            onClose()
                        },
                        onMarkRead: {
                            coordinator.markRead(task)
                        }
                    )
                }
            }
            .padding(.horizontal, sideInset)
            .padding(.top, IslandMetrics.taskListVerticalPad)
            .padding(.bottom, isScrollable ? 14 : IslandMetrics.taskListVerticalPad)
            .frame(maxWidth: .infinity, alignment: .top)
            .frame(height: viewportHeight, alignment: .top)
            .clipped()
            .mask {
                if isScrollable {
                    scrollFadeMask
                } else {
                    Rectangle()
                }
            }
        } else {
            ScrollView(.vertical) {
                VStack(spacing: IslandMetrics.taskRowSpacing) {
                    ForEach(items) { task in
                        IslandTaskRow(
                            task: task,
                            contextUsage: coordinator.contextUsage(for: task),
                            justJumped: coordinator.jumpedTaskKey == task.uniqueKey,
                            onJump: {
                                coordinator.jump(to: task)
                                onClose()
                            },
                            onMarkRead: {
                                coordinator.markRead(task)
                            }
                        )
                    }
                }
                .padding(.horizontal, sideInset)
                .padding(.top, IslandMetrics.taskListVerticalPad)
                .padding(.bottom, isScrollable ? 14 : IslandMetrics.taskListVerticalPad)
            }
            .scrollIndicators(isScrollable ? .automatic : .never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity)
            .frame(height: viewportHeight)
            .mask {
                if isScrollable {
                    scrollFadeMask
                } else {
                    Rectangle()
                }
            }
        }
    }

    private var scrollFadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 7)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            Button {
                coordinator.toggleClaudeHook()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(coordinator.isClaudeHookInstalled ? IslandMood.done.accentColor : Color.orange)
                        .frame(width: 5.5, height: 5.5)
                    Text(coordinator.isClaudeHookInstalled ? "Claude Hook 已开" : "开 Claude Hook")
                        .font(.system(size: 10.2, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                        .foregroundStyle(.white.opacity(0.86))
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.11), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65))
            }
            .buttonStyle(.plain)
            .help("启用后 Claude Code 请求审批会即时提醒")

            Button {
                if !coordinator.isAccessibilityTrusted {
                    coordinator.requestAccessibilityPermission()
                }
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(coordinator.isAccessibilityTrusted ? IslandMood.done.accentColor : Color.orange)
                        .frame(width: 5.5, height: 5.5)
                    Text(coordinator.isAccessibilityTrusted ? "辅助已开" : "开辅助权限")
                        .font(.system(size: 10.2, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                        .foregroundStyle(.white.opacity(0.86))
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.11), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65))
            }
            .buttonStyle(.plain)
            .help("授予辅助功能权限后，支持 Antigravity 精确跳转具体对话与 Codex 云端对话检测（每次重新打包更新后需在系统设置中先点「-」删除再点「+」重新添加）")

            Spacer(minLength: 2)

            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    coordinator.isPlatformPickerOpen = false
                    coordinator.isUsagePopoverOpen = false
                    if !coordinator.isPushSettingsOpen {
                        draftPushConfig = coordinator.pushConfig
                        coordinator.clearPushTestStatus()
                    }
                    coordinator.isPushSettingsOpen.toggle()
                }
            } label: {
                let active = coordinator.pushConfig.enabled && coordinator.pushConfig.hasAnyEnabledTarget
                Image(systemName: active ? "bell.badge.fill" : "bell")
                    .font(.system(size: 11))
                    .foregroundStyle(active ? IslandMood.done.accentColor : .white.opacity(0.70))
                    .padding(4.5)
                    .background((active ? IslandMood.done.accentColor.opacity(0.20) : Color.white.opacity(0.11)), in: Circle())
                    .overlay(Circle().strokeBorder((active ? IslandMood.done.accentColor.opacity(0.55) : Color.white.opacity(0.18)), lineWidth: 0.65))
            }
            .buttonStyle(.plain)
            .help("手机 / 手表推送联动（Bark / 钉钉 / 飞书 / 企微 / ntfy / Webhook）")

            Button(action: onCycleDockMode) {
                HStack(spacing: 3) {
                    Image(systemName: dockIconName)
                        .font(.system(size: 10))
                    Text(coordinator.dockMode.label)
                        .font(.system(size: 10.2, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                }
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.11), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65))
            }
            .buttonStyle(.plain)
            .help("切换显示位置：刘海岛 / 顶置岛 / 悬浮岛")

            Button {
                coordinator.setHoverToExpand(!coordinator.hoverToExpand)
            } label: {
                Image(systemName: coordinator.hoverToExpand ? "cursorarrow.motionlines" : "cursorarrow")
                    .font(.system(size: 11.5))
                    .foregroundStyle(coordinator.hoverToExpand ? coordinator.theme.chipAccent : .white.opacity(0.55))
                    .padding(4.5)
                    .background(Color.white.opacity(0.11), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65))
            }
            .buttonStyle(.plain)
            .help(coordinator.hoverToExpand ? "已开启鼠标滑入自动展开（点击关闭）" : "已关闭鼠标滑入展开（点击开启）")

            if coordinator.dockMode == .floating {
                Button(action: onResetPosition) {
                    Image(systemName: "arrow.up.to.line")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(4.5)
                        .background(Color.white.opacity(0.11), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65))
                }
                .buttonStyle(.plain)
                .help("重置悬浮位置到顶部居中")
            }

            Button {
                coordinator.refreshNow(forceUsage: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(4.5)
                    .background(Color.white.opacity(0.11), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.65))
            }
            .buttonStyle(.plain)
            .help("立即刷新状态")
        }
    }

    // MARK: - Local Usage Strip & Detail Popover

    private var usageSummaryStrip: some View {
        let snap = coordinator.usageSnapshot
        let totalText = UsageSnapshot.formatTokens(snap.todayTotalTokens)
        let accent: Color = coordinator.isBudgetExceeded
            ? IslandMood.attention.accentColor
            : (coordinator.isBudgetWarning ? Color.orange : Color(red: 0.45, green: 0.86, blue: 1.0))

        return Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                coordinator.isPlatformPickerOpen = false
                coordinator.isPushSettingsOpen = false
                coordinator.isUsagePopoverOpen.toggle()
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: coordinator.isBudgetWarning ? "exclamationmark.triangle.fill" : "bolt.fill")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(accent)

                Text("今日 \(totalText)")
                    .font(.system(size: 10.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: true, vertical: true)

                usageMiniBar

                usageMiniLegend

                Spacer(minLength: 4)

                usageRightStatusBadge

                Image(systemName: coordinator.isUsagePopoverOpen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(
                        coordinator.isBudgetExceeded
                            ? IslandMood.attention.accentColor.opacity(0.18)
                            : (coordinator.isBudgetWarning ? Color.orange.opacity(0.16) : Color.white.opacity(0.06))
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        coordinator.isBudgetWarning ? accent.opacity(0.45) : Color.white.opacity(0.10),
                        lineWidth: 0.65
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(usageSummaryHelpText)
    }

    private var usageSummaryHelpText: String {
        let snap = coordinator.usageSnapshot
        guard !snap.byApp.isEmpty, snap.todayTotalTokens > 0 else {
            return "点击查看今日各平台本地 Token 用量与每日预算提醒设置"
        }
        let total = Double(max(1, snap.todayTotalTokens))
        let parts = snap.byApp.prefix(5).map { item -> String in
            let pct = Int(round(Double(item.todayTokens) / total * 100.0))
            return "\(item.app.shortTag) \(UsageSnapshot.formatTokens(item.todayTokens)) (\(pct)%)"
        }
        return "今日各平台用量：\(parts.joined(separator: " · "))（点击查看详情与预算设置）"
    }

    private var usageMiniBar: some View {
        let snap = coordinator.usageSnapshot
        let shownApps = Array(snap.byApp.prefix(4))
        let displayedSum = max(1, shownApps.reduce(0) { $0 + $1.todayTokens })
        return GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.13))
                if let ratio = coordinator.budgetUsageRatio, ratio >= 1.0 {
                    Capsule()
                        .fill(IslandMood.attention.accentColor)
                        .frame(width: w)
                } else if snap.todayTotalTokens > 0 && !shownApps.isEmpty {
                    let targetW: CGFloat = {
                        if let ratio = coordinator.budgetUsageRatio {
                            return max(6, w * min(max(ratio, 0), 1))
                        }
                        return w
                    }()
                    let gap: CGFloat = shownApps.count > 1 ? 1.5 : 0
                    let availW = max(4, targetW - gap * CGFloat(max(0, shownApps.count - 1)))
                    HStack(spacing: gap) {
                        ForEach(shownApps) { item in
                            let frac = Double(item.todayTokens) / Double(displayedSum)
                            Rectangle()
                                .fill(AIAppBrandStyle.barGradient(for: item.app))
                                .frame(width: max(3, availW * frac))
                        }
                    }
                    .frame(width: targetW, alignment: .leading)
                    .clipShape(Capsule())
                }
            }
        }
        .frame(width: 72, height: 6)
    }

    @ViewBuilder
    private var usageMiniLegend: some View {
        let snap = coordinator.usageSnapshot
        if snap.todayTotalTokens > 0 && !snap.byApp.isEmpty {
            let total = Double(max(1, snap.todayTotalTokens))
            let topTwo = Array(snap.byApp.prefix(2))
            HStack(spacing: 5.5) {
                ForEach(topTwo) { item in
                    let pct = max(1, Int(round(Double(item.todayTokens) / total * 100.0)))
                    HStack(spacing: 2.5) {
                        AIAppLogoMark(app: item.app, size: 9.5)
                        Text("\(pct)%")
                            .font(.system(size: 9.2, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(AIAppBrandStyle.badgeTextColor(for: item.app).opacity(0.95))
                    }
                    .fixedSize(horizontal: true, vertical: true)
                }
                if snap.byApp.count > 2 {
                    Text("+\(snap.byApp.count - 2)")
                        .font(.system(size: 8.8, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.46))
                        .fixedSize(horizontal: true, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var usageRightStatusBadge: some View {
        let snap = coordinator.usageSnapshot
        if let ratio = coordinator.budgetUsageRatio {
            let pct = Int(round(ratio * 100.0))
            let col: Color = ratio >= 1.0 ? IslandMood.attention.accentColor : (ratio >= 0.8 ? Color.orange : .white.opacity(0.72))
            Text("预算 \(pct)%")
                .font(.system(size: 9.8, weight: .semibold, design: .rounded))
                .foregroundStyle(col)
                .fixedSize(horizontal: true, vertical: true)
        } else if let rl = snap.codexRateLimits, let p = rl.primaryUsedPercent {
            HStack(spacing: 3) {
                AIAppLogoMark(app: .codex, size: 9.5)
                Text("5h \(p)%")
                    .font(.system(size: 9.8, weight: .medium, design: .rounded))
                    .foregroundStyle(p >= 80 ? Color.orange : AIAppBrandStyle.badgeTextColor(for: .codex).opacity(0.92))
            }
            .fixedSize(horizontal: true, vertical: true)
        } else if snap.highContextTaskCount > 0 {
            Text("\(snap.highContextTaskCount) 个高上下文")
                .font(.system(size: 9.8, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.orange.opacity(0.95))
                .fixedSize(horizontal: true, vertical: true)
        } else if let top = snap.byApp.first {
            HStack(spacing: 3) {
                AIAppLogoMark(app: top.app, size: 9.5)
                Text("\(top.app.shortTag) 最多")
                    .font(.system(size: 9.8, weight: .medium, design: .rounded))
                    .foregroundStyle(AIAppBrandStyle.badgeTextColor(for: top.app).opacity(0.88))
            }
            .fixedSize(horizontal: true, vertical: true)
        } else {
            Text("纯本地统计")
                .font(.system(size: 9.8, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.50))
                .fixedSize(horizontal: true, vertical: true)
        }
    }

    private var usagePopover: some View {
        VStack(alignment: .leading, spacing: 7) {
            usagePopoverHeader
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.65)
            usagePopoverTotals
            usagePopoverBreakdown
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.65)
            usagePopoverBudgetRow
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.98))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.62), radius: 18, x: 0, y: 10)
    }

    private var usagePopoverHeader: some View {
        HStack {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color(red: 0.45, green: 0.86, blue: 1.0))
                Text("今日本地用量统计")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.90))
            }
            Spacer()
            Button {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                    coordinator.isUsagePopoverOpen = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 18, height: 18)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
        }
    }

    private var usagePopoverTotals: some View {
        let snap = coordinator.usageSnapshot
        let costStr = snap.todayEstimatedCostUSD >= 0.01
            ? String(format: "约 $%.2f", snap.todayEstimatedCostUSD)
            : "纯本地估算"
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(UsageSnapshot.formatTokens(snap.todayTotalTokens))
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("tokens")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.58))
                Spacer()
                Text(costStr)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.45, green: 0.90, blue: 0.72))
            }
            Text("输入 \(UsageSnapshot.formatTokens(snap.todayInputTokens)) · 输出 \(UsageSnapshot.formatTokens(snap.todayOutputTokens)) · 缓存 \(UsageSnapshot.formatTokens(snap.todayCacheTokens))")
                .font(.system(size: 9.8, design: .rounded))
                .foregroundStyle(.white.opacity(0.56))
        }
    }

    @ViewBuilder
    private var usagePopoverBreakdown: some View {
        let snap = coordinator.usageSnapshot
        if snap.byApp.isEmpty {
            Text("今天还没有读取到已开启平台的本地 Token 记录")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.52))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 6)
        } else {
            VStack(spacing: 5.5) {
                ForEach(snap.byApp.prefix(6)) { item in
                    usagePlatformRow(item: item, total: max(1, snap.todayTotalTokens))
                }
            }
        }
    }

    private func usagePlatformRow(item: PlatformUsageSummary, total: Int) -> some View {
        let frac = min(max(Double(item.todayTokens) / Double(total), 0.04), 1.0)
        let pct = Int(round(Double(item.todayTokens) / Double(total) * 100.0))
        return HStack(spacing: 6) {
            AIAppLogoMark(app: item.app, size: 12.5)
            Text(item.app.shortTag)
                .font(.system(size: 10.2, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.90))
                .frame(width: 58, alignment: .leading)
                .lineLimit(1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.11))
                    Capsule()
                        .fill(AIAppBrandStyle.barGradient(for: item.app))
                        .frame(width: max(5, geo.size.width * frac))
                }
            }
            .frame(height: 5.5)
            Text("\(UsageSnapshot.formatTokens(item.todayTokens)) (\(pct)%)")
                .font(.system(size: 9.8, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.74))
                .frame(width: 82, alignment: .trailing)
        }
    }

    private var usagePopoverBudgetRow: some View {
        let presets: [(Int, String)] = [
            (0, "关"),
            (5_000_000, "5M"),
            (10_000_000, "10M"),
            (20_000_000, "20M"),
            (50_000_000, "50M")
        ]
        return HStack(spacing: 4) {
            Text("日预算提醒")
                .font(.system(size: 9.8, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
            Spacer(minLength: 4)
            ForEach(presets, id: \.0) { limit, label in
                let selected = coordinator.dailyTokenBudget == limit
                Button {
                    coordinator.setDailyTokenBudget(limit)
                } label: {
                    Text(label)
                        .font(.system(size: 9.6, weight: selected ? .bold : .medium, design: .rounded))
                        .foregroundStyle(selected ? Color(red: 0.05, green: 0.14, blue: 0.10) : .white.opacity(0.76))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(selected ? IslandMood.done.accentColor : Color.white.opacity(0.10))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Mobile & Watch Remote Push Popover

    private var pushSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            pushSettingsHeader
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.65)
            pushChannelGrid
            pushEndpointInputs
            pushChannelToggleRow
            pushTriggerToggles
            pushTimeFilterRows
            pushHintAndStatus
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: 0.65)
            pushSettingsFooter
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.07, green: 0.09, blue: 0.14).opacity(0.99))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.65), radius: 18, x: 0, y: 10)
    }

    private var pushSettingsHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "applewatch.radiowaves.left.and.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 0.45, green: 0.86, blue: 1.0))
            Text("手机 / 手表推送联动")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))

            Spacer()

            Button {
                draftPushConfig.enabled.toggle()
            } label: {
                Text(draftPushConfig.enabled ? "已开启" : "未开启")
                    .font(.system(size: 9.8, weight: .semibold, design: .rounded))
                    .foregroundStyle(draftPushConfig.enabled ? Color(red: 0.05, green: 0.14, blue: 0.10) : .white.opacity(0.72))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(draftPushConfig.enabled ? IslandMood.done.accentColor : Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                    coordinator.isPushSettingsOpen = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 18, height: 18)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
        }
    }

    private var pushChannelGrid: some View {
        let cols = [
            GridItem(.flexible(), spacing: 4.5),
            GridItem(.flexible(), spacing: 4.5),
            GridItem(.flexible(), spacing: 4.5),
            GridItem(.flexible(), spacing: 4.5)
        ]
        return LazyVGrid(columns: cols, spacing: 4.5) {
            ForEach(PushChannel.allCases) { ch in
                let selected = draftPushConfig.channel == ch
                let ready = draftPushConfig.isChannelReady(ch)
                Button {
                    draftPushConfig.selectChannel(ch)
                    coordinator.clearPushTestStatus()
                } label: {
                    HStack(spacing: 3) {
                        if ready {
                            Circle()
                                .fill(IslandMood.done.accentColor)
                                .frame(width: 5, height: 5)
                                .shadow(color: IslandMood.done.accentColor.opacity(0.75), radius: 3)
                        }
                        Text(ch.displayName)
                            .font(.system(size: 9.0, weight: selected ? .semibold : .medium, design: .rounded))
                            .foregroundStyle(selected ? .white : .white.opacity(ready ? 0.88 : 0.68))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(selected ? Color(red: 0.28, green: 0.56, blue: 1.0).opacity(0.32) : Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                selected
                                    ? Color(red: 0.45, green: 0.76, blue: 1.0).opacity(0.75)
                                    : (ready ? IslandMood.done.accentColor.opacity(0.42) : Color.white.opacity(0.10)),
                                lineWidth: 0.75
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var pushEndpointInputs: some View {
        let currentChannel = draftPushConfig.channel
        let urlBinding = Binding<String>(
            get: { draftPushConfig.entry(for: currentChannel).endpointURL },
            set: { newValue in
                var e = draftPushConfig.entry(for: currentChannel)
                let wasEmpty = e.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                e.endpointURL = newValue
                if wasEmpty && !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    e.enabled = true
                }
                draftPushConfig.setEntry(e, for: currentChannel)
            }
        )
        let secretBinding = Binding<String>(
            get: { draftPushConfig.entry(for: currentChannel).secret },
            set: { newValue in
                var e = draftPushConfig.entry(for: currentChannel)
                e.secret = newValue
                draftPushConfig.setEntry(e, for: currentChannel)
            }
        )

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                TextField(currentChannel.urlPlaceholder, text: urlBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.4, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.65))

                Button {
                    if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                        var e = draftPushConfig.entry(for: currentChannel)
                        e.endpointURL = clip
                        e.enabled = true
                        draftPushConfig.setEntry(e, for: currentChannel)
                    }
                } label: {
                    Text("粘贴")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5.5)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("从剪贴板一键粘贴推送地址")
            }

            if currentChannel.supportsSecret {
                TextField("选填：加签密钥（如钉钉 SEC... 或飞书签名密钥）", text: secretBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6))
            }
        }
    }

    private var pushChannelToggleRow: some View {
        let currentChannel = draftPushConfig.channel
        let currentEntry = draftPushConfig.entry(for: currentChannel)
        let hasURL = !currentEntry.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isEffectivelyOn = currentEntry.enabled && hasURL
        let activeNames = draftPushConfig.activeTargets.map { $0.channel.shortName }
        return HStack(spacing: 6) {
            Button {
                var e = draftPushConfig.entry(for: currentChannel)
                e.enabled.toggle()
                draftPushConfig.setEntry(e, for: currentChannel)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: currentEntry.enabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(isEffectivelyOn ? IslandMood.done.accentColor : (currentEntry.enabled ? Color(red: 1.0, green: 0.72, blue: 0.42) : .white.opacity(0.45)))
                    Text(
                        currentEntry.enabled
                            ? (hasURL ? "已开启 \(currentChannel.shortName) 推送" : "待填 \(currentChannel.shortName) 地址")
                            : "已关闭 \(currentChannel.shortName) 推送"
                    )
                    .font(.system(size: 9.8, weight: .semibold, design: .rounded))
                    .foregroundStyle(isEffectivelyOn ? .white.opacity(0.95) : .white.opacity(0.58))
                    .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule().fill(isEffectivelyOn ? IslandMood.done.accentColor.opacity(0.18) : Color.white.opacity(0.06))
                )
                .overlay(
                    Capsule().strokeBorder(isEffectivelyOn ? IslandMood.done.accentColor.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 0.65)
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            Text(
                activeNames.isEmpty
                    ? "暂无开启渠道"
                    : (activeNames.count > 1 ? "同时推：\(activeNames.joined(separator: " + "))" : "当前开启：\(activeNames[0])")
            )
            .font(.system(size: 9.4, weight: .medium, design: .rounded))
            .foregroundStyle(activeNames.isEmpty ? Color(red: 1.0, green: 0.72, blue: 0.42) : IslandMood.done.accentColor.opacity(0.92))
            .lineLimit(1)
        }
    }

    private var pushTriggerToggles: some View {
        HStack(spacing: 6) {
            pushCheckChip(label: "🔴 审批提醒", checked: draftPushConfig.notifyRed) {
                draftPushConfig.notifyRed.toggle()
            }
            pushCheckChip(label: "🟢 完成提醒", checked: draftPushConfig.notifyGreen) {
                draftPushConfig.notifyGreen.toggle()
            }
            pushCheckChip(label: "离开 1 分钟才推", checked: draftPushConfig.onlyWhenIdle) {
                draftPushConfig.onlyWhenIdle.toggle()
            }
            Spacer(minLength: 0)
        }
    }

    private var pushTimeFilterRows: some View {
        VStack(alignment: .leading, spacing: 4.5) {
            pushPresetRow(
                label: "未处理延迟推",
                presets: [(0, "立即"), (60, "1分"), (300, "5分"), (600, "10分")],
                selected: draftPushConfig.pendingDelaySeconds
            ) { val in
                draftPushConfig.pendingDelaySeconds = val
            }

            pushPresetRow(
                label: "完成仅推长任务",
                presets: [(0, "不限"), (60, ">1分"), (300, ">5分"), (600, ">10分")],
                selected: draftPushConfig.minDurationForGreenSeconds
            ) { val in
                draftPushConfig.minDurationForGreenSeconds = val
            }
        }
    }

    private func pushPresetRow(
        label: String,
        presets: [(Int, String)],
        selected: Int,
        onSelect: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 9.6, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)

            Spacer(minLength: 4)

            ForEach(presets, id: \.0) { item in
                let isSelected = selected == item.0
                Button {
                    onSelect(item.0)
                } label: {
                    Text(item.1)
                        .font(.system(size: 9.2, weight: isSelected ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.62))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(isSelected ? Color(red: 0.28, green: 0.56, blue: 1.0).opacity(0.40) : Color.white.opacity(0.06))
                        )
                        .overlay(
                            Capsule().strokeBorder(isSelected ? Color(red: 0.48, green: 0.78, blue: 1.0).opacity(0.70) : Color.white.opacity(0.10), lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func pushCheckChip(label: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 10))
                    .foregroundStyle(checked ? IslandMood.done.accentColor : .white.opacity(0.45))
                Text(label)
                    .font(.system(size: 9.6, weight: .medium))
                    .foregroundStyle(.white.opacity(checked ? 0.90 : 0.56))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3.5)
            .background(Color.white.opacity(checked ? 0.09 : 0.04), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var pushHintAndStatus: some View {
        Group {
            if let status = coordinator.pushTestStatusText, !status.isEmpty {
                Text(status)
                    .font(.system(size: 9.8, weight: .medium))
                    .foregroundStyle(coordinator.pushTestIsError ? IslandMood.attention.accentColor : IslandMood.done.accentColor)
                    .lineLimit(2)
            } else {
                Text(draftPushConfig.channel.channelHint)
                    .font(.system(size: 9.4))
                    .foregroundStyle(.white.opacity(0.52))
                    .lineLimit(2)
            }
        }
    }

    private var pushSettingsFooter: some View {
        HStack(spacing: 6) {
            Button {
                coordinator.sendTestPush(using: draftPushConfig)
            } label: {
                Text(coordinator.isSendingTestPush ? "发送中..." : (draftPushConfig.channel.isLiveActivityChannel ? "同步测试" : "发送测试"))
                    .font(.system(size: 10.2, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.56, green: 0.84, blue: 1.0))
                    .padding(.horizontal, 9.5)
                    .padding(.vertical, 4)
                    .background(Color(red: 0.25, green: 0.55, blue: 1.0).opacity(0.20), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color(red: 0.45, green: 0.76, blue: 1.0).opacity(0.50), lineWidth: 0.65))
            }
            .buttonStyle(.plain)
            .disabled(coordinator.isSendingTestPush)

            if draftPushConfig.channel.isLiveActivityChannel {
                Button {
                    coordinator.dismissLiveIslandTest(using: draftPushConfig)
                } label: {
                    Text("收起手机岛")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.09), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isSendingTestPush)
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                    coordinator.isPushSettingsOpen = false
                }
            } label: {
                Text("取消")
                    .font(.system(size: 10.2, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.76))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                var toSave = draftPushConfig
                if toSave.hasAnyEnabledTarget && !coordinator.pushConfig.hasAnyEnabledTarget {
                    toSave.enabled = true
                }
                coordinator.updatePushConfig(toSave)
                withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                    coordinator.isPushSettingsOpen = false
                }
            } label: {
                Text("✓ 保存生效")
                    .font(.system(size: 10.2, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.05, green: 0.14, blue: 0.10))
                    .padding(.horizontal, 10.5)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(IslandMood.done.accentColor))
            }
            .buttonStyle(.plain)
        }
    }

    private var dockIconName: String {
        switch coordinator.dockMode {
        case .notch: return "macbook"
        case .topIsland: return "dock.rectangle"
        case .floating: return "rectangle.on.rectangle"
        }
    }

    private func countFor(_ filter: DrawerFilter) -> Int {
        switch filter {
        case .all: return coordinator.effectiveTasks.count
        case .red: return coordinator.redCount
        case .green: return coordinator.greenCount
        case .yellow: return coordinator.yellowCount
        }
    }

    private func colorFor(_ filter: DrawerFilter) -> Color? {
        switch filter {
        case .all: return nil
        case .red: return IslandMood.attention.accentColor
        case .green: return IslandMood.done.accentColor
        case .yellow: return IslandMood.working.accentColor
        }
    }

    private var emptyStateText: String {
        if coordinator.enabledApps.isEmpty {
            return "当前未勾选任何 Agent 平台，请点右上角「··· → 监控平台」重新勾选"
        }
        switch coordinator.selectedFilter {
        case .all: return "当前没有进行中或未读的对话"
        case .red: return "没有等待审批或输入的对话"
        case .green: return "没有已完成未读的对话"
        case .yellow: return "没有正在运行的对话"
        }
    }
}

// MARK: - Upstream-Aligned Right-Side Traffic Lights

private struct UpstreamTrafficLightsRow: View {
    @ObservedObject var coordinator: MonitorCoordinator
    let compact: Bool
    let staticTime: Double?
    let onTapLight: (DrawerFilter) -> Void

    @State private var redPulse = false
    @State private var yellowBreathe = false
    @State private var greenPulse = false

    var body: some View {
        let isPreview = (staticTime != nil)
        HStack(spacing: compact ? 7 : 8) {
            UpstreamLightPillButton(
                color: Color(red: 1.0, green: 0.27, blue: 0.23),
                numberColor: .white,
                count: coordinator.redCount,
                isActive: coordinator.redCount > 0,
                isAnimating: (isPreview || redPulse) && coordinator.redCount > 0,
                isSelected: coordinator.isDrawerOpen && coordinator.selectedFilter == .red,
                compact: compact,
                helpText: "待处理（待审批 / 待选择 / 待输入）"
            ) {
                onTapLight(.red)
            }

            UpstreamLightPillButton(
                color: Color(red: 1.0, green: 0.84, blue: 0.04),
                numberColor: Color.black.opacity(0.88),
                count: coordinator.yellowCount,
                isActive: coordinator.yellowCount > 0,
                isAnimating: (isPreview || yellowBreathe) && coordinator.yellowCount > 0,
                isSelected: coordinator.isDrawerOpen && coordinator.selectedFilter == .yellow,
                compact: compact,
                helpText: "进行中"
            ) {
                onTapLight(.yellow)
            }

            UpstreamLightPillButton(
                color: Color(red: 0.19, green: 0.82, blue: 0.35),
                numberColor: Color.black.opacity(0.88),
                count: coordinator.greenCount,
                isActive: coordinator.greenCount > 0,
                isAnimating: (isPreview || greenPulse) && coordinator.greenCount > 0,
                isSelected: coordinator.isDrawerOpen && coordinator.selectedFilter == .green,
                compact: compact,
                helpText: "已完成 · 未读"
            ) {
                onTapLight(.green)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .onAppear {
            syncLightPulses()
        }
        .onChange(of: coordinator.redCount > 0) { _, _ in syncLightPulses() }
        .onChange(of: coordinator.yellowCount > 0) { _, _ in syncLightPulses() }
        .onChange(of: coordinator.greenCount > 0) { _, _ in syncLightPulses() }
    }

    private func syncLightPulses() {
        guard staticTime == nil else { return }
        if coordinator.redCount > 0 {
            if !redPulse {
                withAnimation(.easeInOut(duration: 0.76).repeatForever(autoreverses: true)) {
                    redPulse = true
                }
            }
        } else if redPulse {
            withAnimation(.easeOut(duration: 0.18)) { redPulse = false }
        }

        if coordinator.yellowCount > 0 {
            if !yellowBreathe {
                withAnimation(.easeInOut(duration: 1.40).repeatForever(autoreverses: true)) {
                    yellowBreathe = true
                }
            }
        } else if yellowBreathe {
            withAnimation(.easeOut(duration: 0.18)) { yellowBreathe = false }
        }

        if coordinator.greenCount > 0 {
            if !greenPulse {
                withAnimation(.easeInOut(duration: 0.88).repeatForever(autoreverses: true)) {
                    greenPulse = true
                }
            }
        } else if greenPulse {
            withAnimation(.easeOut(duration: 0.18)) { greenPulse = false }
        }
    }
}

private struct UpstreamLightPillButton: View {
    let color: Color
    let numberColor: Color
    let count: Int
    let isActive: Bool
    let isAnimating: Bool
    let isSelected: Bool
    let compact: Bool
    let helpText: String
    let action: () -> Void

    @State private var isHovered = false
    @State private var bumpScale: CGFloat = 1.0

    var body: some View {
        let dotSize: CGFloat = compact ? 17 : 19
        let glowSize: CGFloat = compact ? 22 : 24

        Button(action: action) {
            ZStack {
                if isActive {
                    Circle()
                        .fill(color)
                        .frame(width: glowSize, height: glowSize)
                        .blur(radius: 2.0)
                        .opacity(isAnimating ? 0.36 : 0.14)
                        .scaleEffect(isAnimating ? 1.06 : 0.94)
                }

                Circle()
                    .fill(isActive ? color : color.opacity(0.20))
                    .frame(width: dotSize, height: dotSize)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected
                                    ? Color.white.opacity(0.78)
                                    : Color.white.opacity(isActive ? 0.30 : 0.10),
                                lineWidth: isSelected ? 1.2 : 0.65
                            )
                    )
                    .overlay {
                        if count > 0 {
                            Text(count > 99 ? "99+" : "\(count)")
                                .font(.system(size: compact ? 10.5 : 11.5, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .foregroundStyle(numberColor)
                                .padding(.horizontal, 1.5)
                                .animation(.spring(response: 0.24, dampingFraction: 0.80), value: count)
                        }
                    }
                    .scaleEffect((isAnimating ? 1.04 : 1.0) * bumpScale)
            }
            .frame(width: dotSize + 2, height: dotSize + 2)
            .background(
                Circle()
                    .fill(
                        isSelected
                            ? Color.white.opacity(0.18)
                            : (isHovered ? Color.white.opacity(0.10) : Color.clear)
                    )
            )
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .animation(.easeInOut(duration: 0.22), value: isActive)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.88))
        .help(helpText)
        .onHover { hovering in
            isHovered = hovering
        }
        .onChange(of: count) { oldVal, newVal in
            guard newVal > oldVal else { return }
            withAnimation(.spring(response: 0.18, dampingFraction: 0.56)) {
                bumpScale = 1.16
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) {
                    bumpScale = 1.0
                }
            }
        }
    }
}

private struct IslandFilterPill: View {
    let title: String
    let count: Int
    let tint: Color?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let tint {
                    Circle()
                        .fill(tint)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(count > 0 ? "\(title) \(count)" : title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
                    .foregroundStyle(.white.opacity(isSelected ? 0.98 : 0.76))
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4.5)
            .background(
                Capsule()
                    .fill(
                        isSelected
                            ? LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.16)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: [Color.white.opacity(0.10), Color.white.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(isSelected ? 0.32 : 0.14), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct IslandTaskRow: View {
    let task: TaskItem
    let contextUsage: ConversationContextUsage?
    let justJumped: Bool
    let onJump: () -> Void
    let onMarkRead: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onJump) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 6.5, height: 6.5)

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(task.title)
                                .font(.system(size: 12.2, weight: .medium))
                                .foregroundStyle(.white.opacity(0.93))
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            HStack(spacing: 3.5) {
                                AIAppLogoMark(app: task.app, size: 9.5)
                                Text(task.app.shortTag)
                                    .font(.system(size: 9.8, weight: .medium, design: .rounded))
                                    .foregroundStyle(appTint.opacity(0.92))
                            }
                        }

                        HStack(spacing: 5) {
                            Text(justJumped ? "已打开对应应用" : task.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(justJumped ? IslandMood.done.accentColor : .white.opacity(0.48))
                                .lineLimit(1)

                            if let project = task.projectName, !project.isEmpty {
                                Text("· \(project)")
                                    .font(.system(size: 10.2))
                                    .foregroundStyle(.white.opacity(0.36))
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            if let ctx = contextUsage, ctx.percent >= 80 {
                                Text("\(ctx.percent)%")
                                    .font(.system(size: 9.4, weight: .medium, design: .rounded))
                                    .foregroundStyle((ctx.percent >= 90 ? IslandMood.attention.accentColor : Color.orange).opacity(0.90))
                            }

                            Text(relativeTimeString(from: task.updatedAt))
                                .font(.system(size: 10, design: .rounded))
                                .foregroundStyle(.white.opacity(0.36))
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if task.state == .green {
                Button(action: onMarkRead) {
                    Text("已读")
                        .font(.system(size: 10.4, weight: .medium, design: .rounded))
                        .foregroundStyle(IslandMood.done.accentColor.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("标记为已读")
            } else if task.state == .red {
                Button(action: onMarkRead) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.46))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("暂时忽略")
            } else {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isHovered ? 0.78 : 0.30))
                    .offset(x: isHovered ? 1.4 : 0, y: isHovered ? -1.4 : 0)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(height: IslandMetrics.taskRowHeight)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.088 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(isHovered ? 0.14 : 0.06), lineWidth: 0.5)
        )
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var stateColor: Color {
        switch task.state {
        case .red: return IslandMood.attention.accentColor
        case .green: return IslandMood.done.accentColor
        case .yellow: return IslandMood.working.accentColor
        }
    }

    private var appTint: Color {
        AIAppBrandStyle.badgeTextColor(for: task.app)
    }

    private func relativeTimeString(from date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 45 { return "刚刚" }
        if seconds < 3600 { return "\(seconds / 60)分钟前" }
        if seconds < 86_400 { return "\(seconds / 3600)小时前" }
        return "\(seconds / 86_400)天前"
    }
}

// MARK: - Unified Minimalist Motion Primitives

private struct LiquidBlurModifier: ViewModifier {
    let blur: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .scaleEffect(scale, anchor: .top)
            .opacity(opacity)
    }
}

private struct TactileScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

private struct MoreMenuRowView<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(isHovered ? 0.085 : 0.0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }
}
