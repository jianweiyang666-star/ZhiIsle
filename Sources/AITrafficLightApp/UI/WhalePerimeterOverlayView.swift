import AITrafficLightCore
import AppKit
import SwiftUI

enum IslandPerimeterMetrics {
    static let sideMargin: CGFloat = 26
    static let bottomMargin: CGFloat = 40
}

// MARK: - Unified Shared Excursion Clock (Synchronizes Left-Wing Box <-> Full-Island Laps)

enum IslandExcursionPhase: Equatable {
    case atHome
    case exiting(progress: Double)
    case roaming(progress: Double, localTime: Double)
    case returning(progress: Double)

    var isOutside: Bool {
        if case .atHome = self { return false }
        return true
    }
}

enum IslandExcursionClock {
    static let cycleDuration: Double = 22.0
    static let homeDuration: Double = 4.6
    static let exitDuration: Double = 0.75
    static let roamDuration: Double = 15.3
    static let returnDuration: Double = 0.75

    /// Pure deterministic phase function shared by both CompanionRendererView (left-wing box)
    /// and WhalePerimeterOverlayView (full-island click-through layer) so handoffs are frame-locked.
    ///
    /// Rule:
    /// - `.working`: plays in left wing -> hops OUT -> runs 1-2 laps around the island -> hops BACK IN.
    /// - `.attention`: ALWAYS returns immediately inside the left-wing box in alert pose!
    /// - `.idle` / `.done`: stays cozily inside the left-wing box (napping or celebrating).
    static func phase(at t: Double, mood: IslandMood) -> IslandExcursionPhase {
        guard mood == .working else { return .atHome }
        let mod = t.truncatingRemainder(dividingBy: cycleDuration)
        let c = mod < 0 ? mod + cycleDuration : mod

        if c < homeDuration {
            return .atHome
        }
        let tExitEnd = homeDuration + exitDuration
        if c < tExitEnd {
            return .exiting(progress: (c - homeDuration) / exitDuration)
        }
        let tRoamEnd = tExitEnd + roamDuration
        if c < tRoamEnd {
            let local = c - tExitEnd
            return .roaming(progress: local / roamDuration, localTime: local)
        }
        let tReturnEnd = tRoamEnd + returnDuration
        if c < tReturnEnd {
            return .returning(progress: (c - tRoamEnd) / returnDuration)
        }
        return .atHome
    }

    /// Smooth 0...1 weight for left-wing horizontal patrol so the pet glides smoothly to dead-center
    /// just before hopping out (4.1..4.6s) and lands dead-center inside the ripple ring on return (21.4..22.05s).
    static func leftWingPatrolScale(at t: Double, mood: IslandMood) -> CGFloat {
        guard mood == .working else { return 1.0 }
        let mod = t.truncatingRemainder(dividingBy: cycleDuration)
        let c = mod < 0 ? mod + cycleDuration : mod
        let preExitStart = homeDuration - 0.55 // 4.05s -> 4.60s ease to center
        if c >= preExitStart && c < homeDuration {
            let p = (c - preExitStart) / 0.55
            return CGFloat(1.0 - (p * p * (3.0 - 2.0 * p)))
        }
        if let lp = landingBounceProgress(at: t, mood: mood) {
            // Stay dead-center inside the landing ripple during initial squash, then smoothly resume patrol
            let ramp = min(1.0, max(0.0, (lp - 0.45) / 0.55))
            return CGFloat(ramp * ramp * (3.0 - 2.0 * ramp))
        }
        return 1.0
    }

    /// Returns `0.0...1.0` during the 0.65s right after the pet finishes `.returning` into the left-wing box,
    /// driving the elastic jelly-squash landing bounce & expanding ripple sparkle burst!
    static func landingBounceProgress(at t: Double, mood: IslandMood) -> Double? {
        guard mood == .working else { return nil }
        let mod = t.truncatingRemainder(dividingBy: cycleDuration)
        let c = mod < 0 ? mod + cycleDuration : mod
        let landStart = homeDuration + exitDuration + roamDuration + returnDuration // 21.40s
        let landDur = 0.65
        if c >= landStart {
            let elapsed = c - landStart
            return elapsed <= landDur ? (elapsed / landDur) : nil
        }
        let wrapRemaining = landDur - (cycleDuration - landStart)
        if wrapRemaining > 0 && c < wrapRemaining {
            return (c + (cycleDuration - landStart)) / landDur
        }
        return nil
    }

    /// Whether the left-wing compact box should hide the main character sprite and show the cozy "away" marker
    /// instead (so there is NEVER a duplicate character while out running/dancing laps across all 5 skins!).
    static func hidesLeftWingPet(at t: Double, mood: IslandMood, theme: IslandTheme) -> Bool {
        _ = theme
        return phase(at: t, mood: mood).isOutside
    }
}

/// 100% click-through transparent NSPanel hovering directly over DynamicIslandPanel
/// so all 5 skins can hop out of the left wing, run 1-2 lively laps around the entire island
/// during `.working`, and hop right back inside — without ever blocking clicks on browser tabs or menu bar icons.
final class PerimeterOverlayPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        ignoresMouseEvents = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - SwiftUI Overlay Container

struct WhalePerimeterOverlayView: View {
    @ObservedObject var coordinator: MonitorCoordinator
    var staticTime: Double? = nil

    @State private var lastPokeTime: TimeInterval = 0

    private var islandSize: CGSize {
        if coordinator.isDrawerOpen {
            return IslandMetrics.expandedIslandSize(for: coordinator)
        }
        let base = IslandMetrics.compactIslandSize(for: coordinator)
        if coordinator.isHoverAnticipating && coordinator.hoverToExpand {
            return CGSize(width: base.width + 6, height: base.height + 2)
        }
        return base
    }

    private var topEar: CGFloat {
        coordinator.isFusedToTop
            ? (coordinator.isDrawerOpen ? IslandMetrics.topEarExpanded : IslandMetrics.topEarCompact)
            : 0
    }

    private var bottomRadius: CGFloat {
        coordinator.isDrawerOpen ? 26 : (coordinator.isFusedToTop ? 11 : 18)
    }

    var body: some View {
        let size = islandSize
        let mood = coordinator.activeMood
        let fused = coordinator.isFusedToTop
        let expanded = coordinator.isDrawerOpen

        Group {
            if mood == .working && coordinator.isIslandVisible {
                AnimatableIslandExcursionCanvas(
                    islandWidth: size.width,
                    islandHeight: size.height,
                    topEar: topEar,
                    bottomRadius: bottomRadius,
                    fusedToTop: fused,
                    isExpanded: expanded,
                    theme: coordinator.theme,
                    mood: mood,
                    lastPokeTime: lastPokeTime,
                    timelineInterval: coordinator.animationTimelineInterval(for: .working),
                    staticTime: staticTime
                )
                .animation(
                    coordinator.isDrawerOpen
                        ? .spring(response: 0.24, dampingFraction: 0.82)
                        : .spring(response: 0.20, dampingFraction: 0.88),
                    value: coordinator.isDrawerOpen
                )
                .animation(.spring(response: 0.14, dampingFraction: 0.78), value: coordinator.isHoverAnticipating)
                .animation(.spring(response: 0.24, dampingFraction: 0.85), value: coordinator.selectedFilter)
                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: coordinator.effectiveTasks.count)
                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: coordinator.filteredTasks.count)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .onChange(of: coordinator.pokeNonce) { _, _ in
            lastPokeTime = Date().timeIntervalSinceReferenceDate
        }
    }
}

// MARK: - Animatable Geometry Wrapper

private struct AnimatableIslandExcursionCanvas: View, Animatable {
    var islandWidth: CGFloat
    var islandHeight: CGFloat
    var topEar: CGFloat
    var bottomRadius: CGFloat
    let fusedToTop: Bool
    let isExpanded: Bool
    let theme: IslandTheme
    let mood: IslandMood
    let lastPokeTime: TimeInterval
    let timelineInterval: TimeInterval?
    let staticTime: Double?

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(
                AnimatablePair(islandWidth, islandHeight),
                AnimatablePair(topEar, bottomRadius)
            )
        }
        set {
            islandWidth = newValue.first.first
            islandHeight = newValue.first.second
            topEar = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    var body: some View {
        Group {
            if let staticTime {
                renderCanvas(time: staticTime, pokeAge: 99)
            } else {
                // Adaptive VSync lock: 120Hz ProMotion on AC, 60Hz on battery/Low Power, 120Hz cap on 240Hz+ external displays
                TimelineView(.animation(minimumInterval: timelineInterval, paused: false)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    renderCanvas(time: now, pokeAge: now - lastPokeTime)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func renderCanvas(time: Double, pokeAge: Double) -> some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, canvasSize in
            let phase = IslandExcursionClock.phase(at: time, mood: mood)
            guard phase.isOutside else { return }

            let originX = (canvasSize.width - islandWidth) * 0.5
            let originY: CGFloat = fusedToTop ? 0 : 8
            let islandRect = CGRect(x: originX, y: originY, width: islandWidth, height: islandHeight)

            let sampler = IslandPerimeterSampler(
                rect: islandRect,
                ear: fusedToTop ? topEar : 0,
                bottomRadius: bottomRadius,
                fusedToTop: fusedToTop,
                isExpanded: isExpanded
            )
            guard sampler.totalLength > 20 else { return }

            let pokeBoost = (pokeAge >= 0 && pokeAge < 1.1) ? (1.0 - pokeAge / 1.1) : 0.0
            let leftHomePoint = computeLeftWingHomePoint(
                islandRect: islandRect,
                ear: fusedToTop ? topEar : 0,
                isExpanded: isExpanded
            )

            _ = theme
            drawXiaoZhiExcursion(
                ctx: &ctx,
                sampler: sampler,
                leftHome: leftHomePoint,
                phase: phase,
                t: time,
                isExpanded: isExpanded,
                poke: pokeBoost
            )
        }
    }

    private func computeLeftWingHomePoint(islandRect: CGRect, ear: CGFloat, isExpanded: Bool) -> CGPoint {
        if isExpanded {
            return CGPoint(x: islandRect.minX + ear + 42, y: islandRect.maxY - 6)
        }
        let xLeft = islandRect.minX + ear
        // Match exact center of left-wing CompanionRendererView in Notch (98pt wing) vs Pill
        let localX: CGFloat = islandRect.width > 220 ? 50 : 38
        return CGPoint(x: xLeft + localX, y: islandRect.minY + islandRect.height * 0.5)
    }
}

// MARK: - Exact Arc-Length Island Perimeter Sampler

private struct PerimeterSample {
    let point: CGPoint
    let tangent: CGVector
    let outwardNormal: CGVector

    var forwardAngle: Double {
        atan2(Double(tangent.dy), Double(tangent.dx))
    }

    func offset(outward: CGFloat) -> CGPoint {
        CGPoint(
            x: point.x + outwardNormal.dx * outward,
            y: point.y + outwardNormal.dy * outward
        )
    }
}

private struct IslandPerimeterSampler {
    let xLeft: CGFloat
    let xRight: CGFloat
    let yBottom: CGFloat
    let yLeftTop: CGFloat
    let yRightTop: CGFloat
    let radius: CGFloat

    let lenLeftVert: CGFloat
    let lenLeftArc: CGFloat
    let lenBottom: CGFloat
    let lenRightArc: CGFloat
    let lenRightVert: CGFloat
    let totalLength: CGFloat

    init(rect: CGRect, ear: CGFloat, bottomRadius: CGFloat, fusedToTop: Bool, isExpanded: Bool) {
        let clampedEar = fusedToTop ? min(ear, rect.width * 0.16, rect.height * 0.45) : 0
        let innerW = max(10, rect.width - clampedEar * 2)
        let r = fusedToTop
            ? min(bottomRadius, innerW * 0.48, max(2, rect.height - clampedEar))
            : min(bottomRadius, min(rect.width, rect.height) * 0.5)

        self.xLeft = rect.minX + clampedEar
        self.xRight = rect.maxX - clampedEar
        self.yBottom = rect.maxY
        self.radius = r

        let arcTopY = rect.maxY - r
        if isExpanded {
            self.yLeftTop = min(arcTopY, rect.minY + rect.height * 0.52)
            self.yRightTop = min(arcTopY, rect.minY + rect.height * 0.52)
        } else if fusedToTop {
            self.yLeftTop = min(arcTopY, rect.minY + max(8, rect.height * 0.34))
            self.yRightTop = max(rect.minY + rect.height * 0.55, arcTopY - 1.5)
        } else {
            self.yLeftTop = arcTopY
            self.yRightTop = arcTopY
        }

        self.lenLeftVert = max(0, arcTopY - yLeftTop)
        self.lenLeftArc = r * (.pi * 0.5)
        self.lenBottom = max(0, (xRight - r) - (xLeft + r))
        self.lenRightArc = r * (.pi * 0.5)
        self.lenRightVert = max(0, arcTopY - yRightTop)
        self.totalLength = lenLeftVert + lenLeftArc + lenBottom + lenRightArc + lenRightVert
    }

    func sample(at distance: CGFloat) -> PerimeterSample {
        let d = min(max(0, distance), totalLength)
        let arcTopY = yBottom - radius

        if d <= lenLeftVert && lenLeftVert > 0 {
            return PerimeterSample(
                point: CGPoint(x: xLeft, y: yLeftTop + d),
                tangent: CGVector(dx: 0, dy: 1),
                outwardNormal: CGVector(dx: -1, dy: 0)
            )
        }

        let d2 = d - lenLeftVert
        if d2 <= lenLeftArc && lenLeftArc > 0 {
            let frac = d2 / lenLeftArc
            let theta = CGFloat.pi - frac * (.pi * 0.5)
            let cx = xLeft + radius
            let cy = arcTopY
            let nx = cos(theta)
            let ny = sin(theta)
            return PerimeterSample(
                point: CGPoint(x: cx + nx * radius, y: cy + ny * radius),
                tangent: CGVector(dx: sin(theta), dy: -cos(theta)),
                outwardNormal: CGVector(dx: nx, dy: ny)
            )
        }

        let d3 = d2 - lenLeftArc
        if d3 <= lenBottom {
            return PerimeterSample(
                point: CGPoint(x: xLeft + radius + d3, y: yBottom),
                tangent: CGVector(dx: 1, dy: 0),
                outwardNormal: CGVector(dx: 0, dy: 1)
            )
        }

        let d4 = d3 - lenBottom
        if d4 <= lenRightArc && lenRightArc > 0 {
            let frac = d4 / lenRightArc
            let theta = (.pi * 0.5) * (1.0 - frac)
            let cx = xRight - radius
            let cy = arcTopY
            let nx = cos(theta)
            let ny = sin(theta)
            return PerimeterSample(
                point: CGPoint(x: cx + nx * radius, y: cy + ny * radius),
                tangent: CGVector(dx: sin(theta), dy: -cos(theta)),
                outwardNormal: CGVector(dx: nx, dy: ny)
            )
        }

        let d5 = min(lenRightVert, max(0, d4 - lenRightArc))
        return PerimeterSample(
            point: CGPoint(x: xRight, y: arcTopY - d5),
            tangent: CGVector(dx: 0, dy: -1),
            outwardNormal: CGVector(dx: 1, dy: 0)
        )
    }
}

// MARK: - Shared Helpers

private func smoothStep(_ x: Double) -> Double {
    let c = min(max(x, 0.0), 1.0)
    return c * c * (3.0 - 2.0 * c)
}

private func drawPortalSparklePuff(ctx: inout GraphicsContext, at pt: CGPoint, progress p: Double, color: Color, isReturnLanding: Bool = false) {
    let clamped = min(max(p, 0), 1)
    let alpha = sin(clamped * .pi) * 0.88
    guard alpha > 0.04 else { return }

    // Expanding/contracting soft home portal halo inside the left wing box so exit & return feel intentional
    let ringR: CGFloat = isReturnLanding
        ? (16.0 - CGFloat(clamped) * 7.0)   // converges softly onto the landing spot
        : (6.0 + CGFloat(clamped) * 11.0)   // blooms outward on departure
    ctx.stroke(
        Path(ellipseIn: CGRect(x: pt.x - ringR, y: pt.y - ringR * 0.78, width: ringR * 2, height: ringR * 1.56)),
        with: .color(color.opacity(alpha * 0.72)),
        lineWidth: 1.4
    )
    ctx.fill(
        Path(ellipseIn: CGRect(x: pt.x - ringR, y: pt.y - ringR * 0.78, width: ringR * 2, height: ringR * 1.56)),
        with: .radialGradient(
            Gradient(colors: [color.opacity(alpha * 0.24), .clear]),
            center: pt,
            startRadius: 1,
            endRadius: ringR
        )
    )

    for i in 0..<5 {
        let ang = Double(i) * (.pi * 2.0 / 5.0) + clamped * 1.5
        let dist = CGFloat(4.0 + clamped * 12.0)
        let sx = pt.x + CGFloat(cos(ang)) * dist
        let sy = pt.y + CGFloat(sin(ang)) * dist
        drawExcursionStar(ctx: &ctx, center: CGPoint(x: sx, y: sy), radius: 2.8 * CGFloat(1.0 - clamped * 0.4), color: color.opacity(alpha))
    }
}

private func drawBottomRimShimmer(ctx: inout GraphicsContext, sampler: IslandPerimeterSampler, cx: CGFloat, color: Color, halfSpan: CGFloat = 46) {
    let rimStart = max(sampler.xLeft + sampler.radius, cx - halfSpan)
    let rimEnd = min(sampler.xRight - sampler.radius, cx + halfSpan)
    guard rimEnd > rimStart else { return }
    var rim = Path()
    rim.move(to: CGPoint(x: rimStart, y: sampler.yBottom + 0.5))
    rim.addLine(to: CGPoint(x: rimEnd, y: sampler.yBottom + 0.5))
    ctx.stroke(
        rim,
        with: .linearGradient(
            Gradient(colors: [.clear, color.opacity(0.75), .clear]),
            startPoint: CGPoint(x: rimStart, y: sampler.yBottom),
            endPoint: CGPoint(x: rimEnd, y: sampler.yBottom)
        ),
        style: StrokeStyle(lineWidth: 2.3, lineCap: .round)
    )
}

private func drawHorizontalWakeRibbon(
    ctx: inout GraphicsContext,
    startX: CGFloat,
    y: CGFloat,
    facing: CGFloat,
    length: CGFloat,
    minX: CGFloat,
    maxX: CGFloat,
    primary: Color,
    secondary: Color
) {
    let endX = min(max(minX, startX - facing * length), maxX)
    guard abs(endX - startX) > 4 else { return }
    let steps = 16
    var upper: [CGPoint] = []
    var lower: [CGPoint] = []
    for i in 0...steps {
        let f = CGFloat(i) / CGFloat(steps)
        let x = startX + (endX - startX) * f
        let hw = 3.8 * pow(1.0 - f, 1.2)
        upper.append(CGPoint(x: x, y: y - hw))
        lower.append(CGPoint(x: x, y: y + hw))
    }
    var outer = Path()
    outer.move(to: upper[0])
    for pt in upper.dropFirst() { outer.addLine(to: pt) }
    for pt in lower.reversed() { outer.addLine(to: pt) }
    outer.closeSubpath()

    ctx.fill(
        outer,
        with: .linearGradient(
            Gradient(stops: [
                .init(color: primary.opacity(0.42), location: 0),
                .init(color: secondary.opacity(0.22), location: 0.55),
                .init(color: secondary.opacity(0.0), location: 1)
            ]),
            startPoint: CGPoint(x: startX, y: y),
            endPoint: CGPoint(x: endX, y: y)
        )
    )

    var core = Path()
    core.move(to: CGPoint(x: startX, y: y))
    core.addLine(to: CGPoint(x: endX, y: y))
    ctx.stroke(
        core,
        with: .linearGradient(
            Gradient(stops: [
                .init(color: Color.white.opacity(0.75), location: 0),
                .init(color: primary.opacity(0.80), location: 0.35),
                .init(color: primary.opacity(0.0), location: 1)
            ]),
            startPoint: CGPoint(x: startX, y: y),
            endPoint: CGPoint(x: endX, y: y)
        ),
        style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
    )
}

private func drawExcursionStar(ctx: inout GraphicsContext, center: CGPoint, radius r: CGFloat, color: Color) {
    var star = Path()
    star.move(to: CGPoint(x: center.x, y: center.y - r))
    star.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y), control: center)
    star.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r), control: center)
    star.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y), control: center)
    star.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r), control: center)
    star.closeSubpath()
    ctx.fill(star, with: .color(color))
}

private func drawExcursionHeart(ctx: inout GraphicsContext, center: CGPoint, size s: CGFloat, color: Color) {
    let x = center.x
    let y = center.y
    var h = Path()
    h.move(to: CGPoint(x: x, y: y + s * 0.45))
    h.addCurve(
        to: CGPoint(x: x - s * 0.55, y: y - s * 0.15),
        control1: CGPoint(x: x - s * 0.48, y: y + s * 0.20),
        control2: CGPoint(x: x - s * 0.62, y: y - s * 0.02)
    )
    h.addArc(center: CGPoint(x: x - s * 0.27, y: y - s * 0.18), radius: s * 0.28, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
    h.addArc(center: CGPoint(x: x + s * 0.27, y: y - s * 0.18), radius: s * 0.28, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
    h.addCurve(
        to: CGPoint(x: x, y: y + s * 0.45),
        control1: CGPoint(x: x + s * 0.62, y: y - s * 0.02),
        control2: CGPoint(x: x + s * 0.48, y: y + s * 0.20)
    )
    h.closeSubpath()
    ctx.fill(h, with: .color(color))
}

// MARK: - 小智 Exclusive 8-Frame Full-Body Excursion Engine (4-Frame Run + 4-Frame Dance)

private enum FullBodyExcursionAction {
    case hopPortal(progress: Double, isExit: Bool)
    case run(facing: CGFloat)
    case dance(progress: Double)
}

private func drawXiaoZhiExcursion(
    ctx: inout GraphicsContext,
    sampler: IslandPerimeterSampler,
    leftHome: CGPoint,
    phase: IslandExcursionPhase,
    t: Double,
    isExpanded: Bool,
    poke: Double
) {
    drawFullBodyMascotExcursion(
        ctx: &ctx,
        sampler: sampler,
        leftHome: leftHome,
        phase: phase,
        t: t,
        isExpanded: isExpanded,
        poke: poke,
        actions: CompanionSpriteStore.xiaozhiActions,
        fallbackSprites: CompanionSpriteStore.xiaozhiSprites,
        primary: Color(red: 0.90, green: 0.69, blue: 0.48),
        secondary: Color(red: 0.78, green: 0.84, blue: 0.94),
        sparkleAlt: Color(red: 1.0, green: 0.89, blue: 0.54)
    )
}

private func drawFullBodyMascotExcursion(
    ctx: inout GraphicsContext,
    sampler: IslandPerimeterSampler,
    leftHome: CGPoint,
    phase: IslandExcursionPhase,
    t: Double,
    isExpanded: Bool,
    poke: Double,
    actions: MascotActionSprites,
    fallbackSprites: [IslandMood: NSImage],
    primary: Color,
    secondary: Color,
    sparkleAlt: Color
) {
    let xMin = sampler.xLeft + max(10, sampler.radius * 0.65)
    let xMax = sampler.xRight - max(10, sampler.radius * 0.65)
    let span = max(40, xMax - xMin)
    let girlSize: CGFloat = isExpanded ? 36 : 33
    let groundY = sampler.yBottom + (isExpanded ? 33.0 : 31.0)
    let restY = groundY - girlSize * 0.48
    let homeFrac = min(max((leftHome.x - xMin) / span, 0.06), 0.22)
    let startPt = CGPoint(x: xMin + homeFrac * span, y: restY)

    var center = startPt
    var spriteSize = girlSize
    var action: FullBodyExcursionAction

    switch phase {
    case .atHome:
        return
    case .exiting(let p):
        let e = CGFloat(smoothStep(p))
        let arc = CGFloat(sin(p * .pi)) * 10.0
        center = CGPoint(
            x: leftHome.x + (startPt.x - leftHome.x) * e,
            y: leftHome.y + (startPt.y - leftHome.y) * e - arc
        )
        spriteSize = (isExpanded ? 30 : 28) + (girlSize - (isExpanded ? 30 : 28)) * e
        action = .hopPortal(progress: p, isExit: true)
        drawPortalSparklePuff(ctx: &ctx, at: leftHome, progress: p, color: primary)

    case .returning(let p):
        let e = CGFloat(smoothStep(p))
        let arc = CGFloat(sin(p * .pi)) * 10.5
        center = CGPoint(
            x: startPt.x + (leftHome.x - startPt.x) * e,
            y: startPt.y + (leftHome.y - startPt.y) * e - arc
        )
        spriteSize = girlSize - (girlSize - (isExpanded ? 30 : 28)) * e
        action = .hopPortal(progress: p, isExit: false)
        drawPortalSparklePuff(ctx: &ctx, at: leftHome, progress: p, color: secondary, isReturnLanding: true)

    case .roaming(let p, _):
        // 15.3s full-body adventure:
        // 1) Sprint right -> 2) Joyful star-jump & hand-waving dance on right stage ->
        // 3) Sprint left -> 4) Encore wave & star-jump dance on left-center -> 5) Quick dash back!
        let rightStage: CGFloat = 0.80
        if p < 0.21 {
            let f = smoothStep(p / 0.21)
            let x = homeFrac + CGFloat(f) * (rightStage - homeFrac)
            center = CGPoint(x: xMin + x * span, y: restY)
            action = .run(facing: 1)
        } else if p < 0.46 {
            let dp = (p - 0.21) / 0.25
            let sideStep = CGFloat(sin(dp * .pi * 4.0)) * 4.5
            center = CGPoint(x: xMin + rightStage * span + sideStep, y: restY)
            action = .dance(progress: dp)
        } else if p < 0.67 {
            let f = smoothStep((p - 0.46) / 0.21)
            let x = rightStage - CGFloat(f) * (rightStage - homeFrac)
            center = CGPoint(x: xMin + x * span, y: restY)
            action = .run(facing: -1)
        } else if p < 0.89 {
            let dp = (p - 0.67) / 0.22
            let sideStep = CGFloat(sin(dp * .pi * 3.0)) * 3.8
            center = CGPoint(x: xMin + (homeFrac + 0.10) * span + sideStep, y: restY)
            action = .dance(progress: dp)
        } else {
            let f = smoothStep((p - 0.89) / 0.11)
            let x = (homeFrac + 0.10) - CGFloat(f) * 0.10
            center = CGPoint(x: xMin + x * span, y: restY)
            action = .run(facing: -1)
        }
    }

    var sprite: NSImage?
    var nextSprite: NSImage?
    var blend: Double = 0
    var flipX: CGFloat = 1
    var scaleX: CGFloat = 1.0
    var scaleY: CGFloat = 1.0
    var tiltRad: Double = 0
    var liftY: CGFloat = CGFloat(sin(poke * .pi)) * 9.5
    var echoOffset: CGPoint = .zero
    var echoOpacity: Double = 0
    var isStarJumpBeat = false

    let fallback = fallbackSprites[.done] ?? fallbackSprites[.working]

    if poke > 0.12 {
        sprite = actions.dance.first ?? fallback
        isStarJumpBeat = true
        let s = CGFloat(sin(poke * .pi))
        scaleX = 1.0 - s * 0.05
        scaleY = 1.0 + s * 0.08
        echoOffset = CGPoint(x: 0, y: 2.4)
        echoOpacity = 0.14
    } else {
        switch action {
        case .hopPortal(let p, let isExit):
            sprite = actions.dance.first ?? fallback
            flipX = isExit ? 1 : -1
            let arc = CGFloat(sin(p * .pi))
            scaleX = 1.0 - arc * 0.05
            scaleY = 1.0 + arc * 0.08
            tiltRad = (isExit ? 1.0 : -1.0) * Double(cos(p * .pi)) * 0.14
            echoOffset = CGPoint(x: -flipX * 2.4, y: 1.4)
            echoOpacity = 0.14

        case .run(let facing):
            // 120Hz fluid running engine: 10.5 FPS 4-frame stride + 38% optical micro-crossfade
            // + continuous sine flight arc + feet-anchored squash/stretch + momentum lean + sprint echo!
            flipX = facing
            let stridePhase = t * 10.5
            let gait = CGFloat(pow(abs(sin((stridePhase * 0.5) * .pi)), 1.25))
            if !actions.run.isEmpty {
                let count = actions.run.count
                let frameIdx = Int(floor(stridePhase)) % count
                let nextIdx = (frameIdx + 1) % count
                let frac = stridePhase - floor(stridePhase)
                sprite = actions.run[frameIdx]
                if frac > 0.62 {
                    nextSprite = actions.run[nextIdx]
                    blend = (frac - 0.62) / 0.38
                }
                liftY += gait * 4.4
            } else {
                sprite = fallback
                liftY += gait * 4.0
            }
            scaleX = 1.0 + (1.0 - gait) * 0.048 - gait * 0.032
            scaleY = 1.0 - (1.0 - gait) * 0.045 + gait * 0.042
            tiltRad = Double(facing) * (0.055 + Double(sin(stridePhase * .pi)) * 0.032)
            echoOffset = CGPoint(x: -facing * 2.8, y: 0.4)
            echoOpacity = 0.14

        case .dance(let dp):
            // Expressive 120Hz hand-waving & star-jumping ("手舞足蹈 / 蹦蹦跳跳") with smooth beat crossfade & groove physics!
            flipX = 1
            if actions.dance.count >= 4 {
                let sequence = [0, 1, 3, 2, 0, 1, 2, 3]
                let stepPos = dp * Double(sequence.count)
                let beatIdx = min(sequence.count - 1, max(0, Int(floor(stepPos))))
                let nextBeatIdx = (beatIdx + 1) % sequence.count
                let beatFrac = stepPos - floor(stepPos)
                let spriteIdx = sequence[beatIdx]
                let nextSpriteIdx = sequence[nextBeatIdx]
                sprite = actions.dance[spriteIdx]
                if beatFrac > 0.76 && nextSpriteIdx != spriteIdx {
                    nextSprite = actions.dance[nextSpriteIdx]
                    blend = (beatFrac - 0.76) / 0.24
                }
                let arrivalElastic = CGFloat(exp(-beatFrac * 7.5) * sin(beatFrac * .pi * 3.0))
                if spriteIdx == 0 {
                    // Genuine joyful star-jump arc with mid-air stretch + cushioned landing squash!
                    let arc = CGFloat(sin(beatFrac * .pi))
                    liftY += arc * 9.0
                    scaleX = 1.0 - arc * 0.055 + (beatFrac > 0.80 ? CGFloat(sin((beatFrac - 0.80) / 0.20 * .pi)) * 0.075 : 0)
                    scaleY = 1.0 + arc * 0.072 - (beatFrac > 0.80 ? CGFloat(sin((beatFrac - 0.80) / 0.20 * .pi)) * 0.068 : 0)
                    tiltRad = sin(beatFrac * .pi * 2.0) * 0.055
                    echoOffset = CGPoint(x: 0, y: arc * 2.6)
                    echoOpacity = Double(arc) * 0.14
                    isStarJumpBeat = true
                } else if spriteIdx == 1 || spriteIdx == 2 {
                    let waveArc = CGFloat(sin(beatFrac * .pi))
                    liftY += waveArc * 2.8
                    scaleX = 1.0 + arrivalElastic * 0.055
                    scaleY = 1.0 - arrivalElastic * 0.050 + waveArc * 0.025
                    tiltRad = (spriteIdx == 1 ? -1.0 : 1.0) * (0.045 + sin(beatFrac * .pi) * 0.042)
                } else {
                    let bounce = CGFloat(abs(sin(beatFrac * .pi * 2.0)))
                    liftY += bounce * 2.2
                    scaleX = 1.0 + (1.0 - bounce) * 0.045
                    scaleY = 1.0 - (1.0 - bounce) * 0.042
                    tiltRad = sin(beatFrac * .pi * 2.0) * 0.070
                }
            } else {
                sprite = fallback
                let b = CGFloat(abs(sin(t * 6.0)))
                liftY += b * 3.5
                scaleX = 1.0 + (1.0 - b) * 0.04
                scaleY = 1.0 - (1.0 - b) * 0.04
            }
        }
    }

    drawBottomRimShimmer(ctx: &ctx, sampler: sampler, cx: center.x, color: primary)

    if case .roaming = phase {
        switch action {
        case .run(let facing):
            drawHorizontalWakeRibbon(
                ctx: &ctx,
                startX: center.x - facing * 10,
                y: groundY - 8,
                facing: facing,
                length: 78,
                minX: xMin,
                maxX: xMax,
                primary: primary,
                secondary: secondary
            )
            for i in 0..<4 {
                let ph = (t * 1.45 + Double(i) * 0.25).truncatingRemainder(dividingBy: 1.0)
                let sx = center.x - facing * (12 + CGFloat(ph) * 62)
                guard sx >= xMin && sx <= xMax else { continue }
                let sy = groundY - 9 + CGFloat(sin(ph * .pi * 2 + Double(i))) * 4.2
                let col = i % 2 == 0 ? primary : sparkleAlt
                drawExcursionStar(ctx: &ctx, center: CGPoint(x: sx, y: sy), radius: 2.7, color: col.opacity(sin(ph * .pi) * 0.92))
            }

        case .dance:
            // Glowing pulsing stage ring beneath her dancing feet!
            let pulse = CGFloat(0.5 + 0.5 * sin(t * 7.5))
            let ringW = spriteSize * (0.94 + pulse * 0.18)
            let ringH: CGFloat = 6.2 + pulse * 1.4
            let stageRect = CGRect(x: center.x - ringW * 0.5, y: groundY - ringH * 0.5, width: ringW, height: ringH)
            ctx.fill(
                Path(ellipseIn: stageRect),
                with: .radialGradient(
                    Gradient(colors: [primary.opacity(0.36), secondary.opacity(0.14), .clear]),
                    center: CGPoint(x: center.x, y: groundY),
                    startRadius: 1,
                    endRadius: ringW * 0.55
                )
            )
            ctx.stroke(
                Path(ellipseIn: stageRect),
                with: .linearGradient(
                    Gradient(colors: [primary.opacity(0.88), sparkleAlt.opacity(0.84), secondary.opacity(0.88)]),
                    startPoint: CGPoint(x: stageRect.minX, y: groundY),
                    endPoint: CGPoint(x: stageRect.maxX, y: groundY)
                ),
                lineWidth: 1.2
            )

        case .hopPortal:
            break
        }

        // Crisp ground shadow shrinking naturally when jumping high
        let sScale = max(0.42, 1.0 - liftY / 20.0)
        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - 9 * sScale, y: groundY - 1.8, width: 18 * sScale, height: 3.4)),
            with: .color(Color.black.opacity(0.24 * Double(sScale)))
        )
    }

    // Draw fluid 120Hz character sprite with feet-anchored squash/stretch, crossfade & subtle speed echo
    let drawY = center.y - liftY
    if let img = sprite {
        CompanionSpriteStore.drawFluidSprite(
            ctx: &ctx,
            sprite: img,
            nextSprite: nextSprite,
            blend: blend,
            center: CGPoint(x: center.x, y: drawY),
            drawSide: spriteSize,
            scaleX: scaleX,
            scaleY: scaleY,
            tiltRad: tiltRad,
            flipX: flipX,
            echoOffset: echoOffset,
            echoOpacity: echoOpacity
        )
    }

    // Joyful floating ♪ ♫ music notes & hearts during dance / star-jump beats!
    if case .dance = action {
        if isStarJumpBeat {
            drawExcursionHeart(ctx: &ctx, center: CGPoint(x: center.x, y: drawY - spriteSize * 0.56), size: 5.8, color: sparkleAlt.opacity(0.95))
        }
        let notes = ["♪", "♫", "✦", "♪"]
        for i in 0..<notes.count {
            let ph = (t * 1.25 + Double(i) * 0.25).truncatingRemainder(dividingBy: 1.0)
            let side: CGFloat = (i % 2 == 0) ? -1 : 1
            let nx = center.x + side * (11 + CGFloat(i / 2) * 5) + CGFloat(sin(ph * .pi * 2 + Double(i))) * 2.8
            let ny = drawY - spriteSize * 0.22 - CGFloat(ph) * 12.5
            let alpha = sin(ph * .pi) * 0.94
            let col = i % 2 == 0 ? primary : sparkleAlt
            if notes[i] == "✦" {
                drawExcursionStar(ctx: &ctx, center: CGPoint(x: nx, y: ny), radius: 2.7, color: Color.white.opacity(alpha))
            } else {
                let noteText = Text(notes[i])
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(col.opacity(alpha))
                ctx.draw(noteText, at: CGPoint(x: nx, y: ny))
            }
        }
    }
}
