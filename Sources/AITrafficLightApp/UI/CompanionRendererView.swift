import AppKit
import SwiftUI

struct MascotActionSprites {
    let run: [NSImage]
    let dance: [NSImage]
}

enum CompanionSpriteStore {
    static let xiaozhiSprites: [IslandMood: NSImage] = loadSet(prefix: "xiaozhi")
    static let xiaozhiActions: MascotActionSprites = loadActionSet(prefix: "xiaozhi")

    static func avatarImage(for theme: IslandTheme = .xiaozhi) -> NSImage? {
        _ = theme
        return xiaozhiSprites[.done] ?? xiaozhiSprites[.working]
    }

    /// Pre-loads all 12 XiaoZhi sprites on a background queue after launch so neither
    /// hover expansion nor the very first working excursion ever stalls the main thread.
    static func prewarmAll() {
        _ = xiaozhiSprites
        _ = xiaozhiActions
    }

    static func prewarmAvatars() {
        prewarmAll()
    }

    /// Opacity-preserving smooth crossfade + feet-anchored transform + optional subtle velocity echo.
    /// Keeps combined alpha >= 0.90 during blend so limbs flow like 120Hz Live2D without ghosting dips.
    static func drawFluidSprite(
        ctx: inout GraphicsContext,
        sprite: NSImage,
        nextSprite: NSImage? = nil,
        blend: Double = 0,
        center: CGPoint,
        drawSide: CGFloat,
        scaleX: CGFloat = 1,
        scaleY: CGFloat = 1,
        tiltRad: Double = 0,
        flipX: CGFloat = 1,
        nextFlipX: CGFloat? = nil,
        echoOffset: CGPoint = .zero,
        echoOpacity: Double = 0
    ) {
        let clampedBlend = min(max(blend, 0), 1)
        let shouldBlend = (nextSprite != nil && nextSprite !== sprite && clampedBlend > 0.01)
        let pivotY = drawSide * 0.42
        let drawRect = CGRect(x: -drawSide * 0.5, y: -drawSide * 0.5 - pivotY, width: drawSide, height: drawSide)

        if echoOpacity > 0.01 {
            ctx.drawLayer { echoCtx in
                echoCtx.opacity = echoOpacity
                echoCtx.translateBy(x: center.x + echoOffset.x, y: center.y + echoOffset.y + pivotY)
                echoCtx.rotate(by: Angle(radians: tiltRad * 0.85))
                echoCtx.scaleBy(x: scaleX * flipX * 0.96, y: scaleY * 0.96)
                let resolvedEcho = echoCtx.resolve(Image(nsImage: sprite))
                echoCtx.draw(resolvedEcho, in: drawRect)
            }
        }

        let smoothB = clampedBlend * clampedBlend * (3.0 - 2.0 * clampedBlend)
        ctx.drawLayer { layerCtx in
            if shouldBlend {
                layerCtx.opacity = 1.0 - smoothB * 0.44
            }
            layerCtx.translateBy(x: center.x, y: center.y + pivotY)
            layerCtx.rotate(by: Angle(radians: tiltRad))
            layerCtx.scaleBy(x: scaleX * flipX, y: scaleY)
            let resolved = layerCtx.resolve(Image(nsImage: sprite))
            layerCtx.draw(resolved, in: drawRect)
        }

        if shouldBlend, let target = nextSprite {
            let targetFlip = nextFlipX ?? flipX
            ctx.drawLayer { nextCtx in
                nextCtx.opacity = smoothB
                nextCtx.translateBy(x: center.x, y: center.y + pivotY)
                nextCtx.rotate(by: Angle(radians: tiltRad))
                nextCtx.scaleBy(x: scaleX * targetFlip, y: scaleY)
                let resolvedNext = nextCtx.resolve(Image(nsImage: target))
                nextCtx.draw(resolvedNext, in: drawRect)
            }
        }
    }

    private static func loadActionSet(prefix: String) -> MascotActionSprites {
        let run = (1...4).compactMap { loadImage(named: "\(prefix)_run_\($0)") }
        let dance = (1...4).compactMap { loadImage(named: "\(prefix)_dance_\($0)") }
        return MascotActionSprites(run: run, dance: dance)
    }

    private static func loadSet(prefix: String) -> [IslandMood: NSImage] {
        var map: [IslandMood: NSImage] = [:]
        let names: [(IslandMood, String)] = [
            (.idle, "\(prefix)_idle"),
            (.working, "\(prefix)_working"),
            (.attention, "\(prefix)_attention"),
            (.done, "\(prefix)_done")
        ]
        for (mood, name) in names {
            if let img = loadImage(named: name) {
                map[mood] = img
            }
        }
        return map
    }

    private static func loadImage(named name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        if let resourceURL = Bundle.main.resourceURL {
            let nested = resourceURL
                .appendingPathComponent("XiaoZhiNotchIsland_XiaoZhiNotchIsland.bundle", isDirectory: true)
                .appendingPathComponent("\(name).png")
            if let img = NSImage(contentsOf: nested) {
                return img
            }
        }
        if let url = Bundle.module.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return nil
    }
}

struct CompanionRendererView: View {
    let theme: IslandTheme
    let mood: IslandMood
    let size: CGFloat
    var stageWidth: CGFloat? = nil
    var isCompactStage: Bool = false
    var allowExcursionHandoff: Bool = false
    var pokeNonce: Int = 0
    var isPaused: Bool = false
    var timelineInterval: TimeInterval? = nil
    var useCustomTimelineInterval: Bool = false
    var staticTime: Double? = nil

    @State private var lastPokeTime: TimeInterval = 0
    @State private var lastBoxArrivalTime: TimeInterval = -100
    @State private var wasUrgentRecall: Bool = false

    var body: some View {
        let effectiveWidth = stageWidth ?? size
        Group {
            if let staticTime {
                canvasView(time: staticTime, pokeAge: 99, arrivalAge: 99)
            } else {
                let resolvedInterval = useCustomTimelineInterval
                    ? timelineInterval
                    : (mood == .idle ? 0.0155 : nil)
                TimelineView(.animation(minimumInterval: resolvedInterval, paused: isPaused)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    let pokeAge = now - lastPokeTime
                    let arrivalAge = now - lastBoxArrivalTime
                    canvasView(time: now, pokeAge: pokeAge, arrivalAge: arrivalAge)
                }
            }
        }
        .frame(width: effectiveWidth, height: size)
        .onChange(of: pokeNonce) { _, _ in
            lastPokeTime = Date().timeIntervalSinceReferenceDate
        }
        .onChange(of: mood) { oldMood, newMood in
            if allowExcursionHandoff && (newMood == .attention || (oldMood == .working && newMood != .working)) {
                wasUrgentRecall = (newMood == .attention)
                lastBoxArrivalTime = Date().timeIntervalSinceReferenceDate
            }
        }
    }

    private func canvasView(time: Double, pokeAge: Double, arrivalAge: Double) -> some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let w = canvasSize.width
            let patrolSpan = max(0, (w - s) * 0.44)
            let pokeBoost = (pokeAge >= 0 && pokeAge < 0.95) ? (1.0 - pokeAge / 0.95) : 0.0

            let isAwayOnExcursion = allowExcursionHandoff
                && IslandExcursionClock.hidesLeftWingPet(at: time, mood: mood, theme: theme)

            let clockLanding = allowExcursionHandoff
                ? IslandExcursionClock.landingBounceProgress(at: time, mood: mood)
                : nil
            let moodArrivalDur = 0.68
            let moodLanding: Double? = (allowExcursionHandoff && arrivalAge >= 0 && arrivalAge < moodArrivalDur)
                ? (arrivalAge / moodArrivalDur)
                : nil
            let landingP = moodLanding ?? clockLanding
            let isUrgentLanding = (moodLanding != nil && wasUrgentRecall)

            let patrolScale: CGFloat = allowExcursionHandoff
                ? IslandExcursionClock.leftWingPatrolScale(at: time, mood: mood)
                : 1.0
            let effectivePatrolSpan = (moodLanding != nil) ? 0 : (patrolSpan * patrolScale)

            if isAwayOnExcursion {
                drawLeftWingAwayHome(ctx: &ctx, w: w, s: s, t: time)
            } else if let lp = landingP {
                let damp = exp(-lp * 4.2)
                let jelly = sin(lp * .pi * 2.5) * damp
                let scaleX = 1.0 + CGFloat(jelly * 0.24)
                let scaleY = 1.0 - CGFloat(jelly * 0.22)
                let dropY = CGFloat((1.0 - min(1.0, lp * 4.0)) * -3.5) + CGFloat(max(0, jelly) * 2.0)

                drawBoxArrivalBackdrop(ctx: &ctx, cx: w * 0.5, cy: s * 0.54, s: s, progress: lp, isUrgent: isUrgentLanding)

                ctx.drawLayer { landLayer in
                    landLayer.translateBy(x: w * 0.5, y: s * 0.56 + dropY)
                    landLayer.scaleBy(x: scaleX, y: scaleY)
                    landLayer.translateBy(x: -w * 0.5, y: -s * 0.56)
                    drawXiaoZhi(ctx: &landLayer, w: w, s: s, patrolSpan: effectivePatrolSpan, t: time, mood: mood, poke: pokeBoost)
                }

                drawBoxArrivalParticles(ctx: &ctx, cx: w * 0.5, cy: s * 0.50, s: s, progress: lp, isUrgent: isUrgentLanding)
            } else {
                drawXiaoZhi(ctx: &ctx, w: w, s: s, patrolSpan: effectivePatrolSpan, t: time, mood: mood, poke: pokeBoost)
            }

            if pokeBoost > 0.02 {
                drawPokeParticles(ctx: &ctx, cx: w * 0.5, s: s, progress: 1.0 - pokeBoost)
            }
        }
    }

    private func arrivalColors(isUrgent: Bool) -> (Color, Color) {
        if isUrgent {
            return (Color(red: 1.0, green: 0.34, blue: 0.42), Color(red: 1.0, green: 0.80, blue: 0.34))
        }
        return (Color(red: 0.90, green: 0.69, blue: 0.48), Color(red: 0.80, green: 0.86, blue: 0.94))
    }

    private func drawBoxArrivalBackdrop(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, s: CGFloat, progress p: Double, isUrgent: Bool) {
        let (c1, c2) = arrivalColors(isUrgent: isUrgent)
        let fade = pow(1.0 - p, 1.25)

        let bloomR = s * (0.36 + CGFloat(p) * 0.44)
        ctx.fill(
            Path(ellipseIn: CGRect(x: cx - bloomR * 1.25, y: cy - bloomR * 0.82, width: bloomR * 2.5, height: bloomR * 1.64)),
            with: .radialGradient(
                Gradient(colors: [c1.opacity(fade * 0.46), c2.opacity(fade * 0.18), .clear]),
                center: CGPoint(x: cx, y: cy),
                startRadius: 1,
                endRadius: bloomR * 1.25
            )
        )

        for ring in 0..<2 {
            let rp = min(1.0, max(0.0, p * 1.25 - Double(ring) * 0.18))
            guard rp > 0 else { continue }
            let r = s * (0.20 + CGFloat(rp) * 0.52)
            let ringFade = (1.0 - rp) * (ring == 0 ? 0.86 : 0.58)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: cx - r * 1.18, y: cy - r * 0.72, width: r * 2.36, height: r * 1.44)),
                with: .color((ring == 0 ? c1 : c2).opacity(ringFade)),
                lineWidth: ring == 0 ? 1.5 : 1.0
            )
        }
    }

    private func drawBoxArrivalParticles(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, s: CGFloat, progress p: Double, isUrgent: Bool) {
        let (c1, c2) = arrivalColors(isUrgent: isUrgent)
        let fade = sin(min(1.0, p) * .pi)
        guard fade > 0.04 else { return }

        for i in 0..<6 {
            let ang = Double(i) * (.pi * 2.0 / 6.0) - .pi * 0.35 + p * 0.35
            let dist = s * (0.26 + CGFloat(p) * 0.48)
            let px = cx + CGFloat(cos(ang)) * dist * 1.25
            let py = cy + CGFloat(sin(ang)) * dist * 0.75 - CGFloat(p) * 2.5
            let col = (i % 2 == 0 ? c1 : c2).opacity(fade * 0.94)
            let sr: CGFloat = 2.8 * CGFloat(1.0 - p * 0.35)
            var star = Path()
            star.move(to: CGPoint(x: px, y: py - sr))
            star.addQuadCurve(to: CGPoint(x: px + sr, y: py), control: CGPoint(x: px, y: py))
            star.addQuadCurve(to: CGPoint(x: px, y: py + sr), control: CGPoint(x: px, y: py))
            star.addQuadCurve(to: CGPoint(x: px - sr, y: py), control: CGPoint(x: px, y: py))
            star.addQuadCurve(to: CGPoint(x: px, y: py - sr), control: CGPoint(x: px, y: py))
            star.closeSubpath()
            ctx.fill(star, with: .color(col))
        }
    }

    // MARK: - Left-Wing Steaming Coffee Cup Home Marker While XiaoZhi Roams

    private func drawLeftWingAwayHome(ctx: inout GraphicsContext, w: CGFloat, s: CGFloat, t: Double) {
        let cx = w * 0.5
        let cy = s * 0.56 + CGFloat(sin(t * 2.4)) * 0.9
        let glowR: CGFloat = 13.0
        ctx.fill(
            Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR * 0.8, width: glowR * 2, height: glowR * 1.6)),
            with: .radialGradient(
                Gradient(colors: [Color(red: 0.86, green: 0.62, blue: 0.40).opacity(0.38), Color(red: 0.78, green: 0.85, blue: 0.95).opacity(0.18), .clear]),
                center: CGPoint(x: cx, y: cy),
                startRadius: 1,
                endRadius: glowR
            )
        )
        let mugRect = CGRect(x: cx - 5.8, y: cy - 1.2, width: 10.6, height: 8.2)
        let mugPath = Path(roundedRect: mugRect, cornerRadius: 2.6)
        ctx.fill(mugPath, with: .color(Color(red: 0.98, green: 0.96, blue: 0.93)))
        ctx.stroke(mugPath, with: .color(Color(red: 0.30, green: 0.20, blue: 0.14).opacity(0.85)), lineWidth: 0.95)
        ctx.fill(
            Path(ellipseIn: CGRect(x: cx - 4.4, y: cy - 0.6, width: 7.8, height: 2.2)),
            with: .color(Color(red: 0.28, green: 0.16, blue: 0.10))
        )
        var handle = Path()
        handle.addArc(center: CGPoint(x: cx + 4.8, y: cy + 2.8), radius: 2.5, startAngle: .degrees(-75), endAngle: .degrees(75), clockwise: false)
        ctx.stroke(handle, with: .color(Color(red: 0.96, green: 0.94, blue: 0.90)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        for idx in 0..<2 {
            let sx = cx - 2.2 + CGFloat(idx) * 3.8
            let phase = t * 3.0 + Double(idx) * 1.2
            var steam = Path()
            steam.move(to: CGPoint(x: sx, y: cy - 2.2))
            steam.addCurve(
                to: CGPoint(x: sx + CGFloat(sin(phase)) * 1.1, y: cy - 7.8),
                control1: CGPoint(x: sx - 1.3, y: cy - 4.0),
                control2: CGPoint(x: sx + 1.3, y: cy - 6.0)
            )
            let sa = 0.52 + 0.36 * sin(phase)
            ctx.stroke(steam, with: .color(Color(red: 1.0, green: 0.94, blue: 0.84).opacity(sa)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
        }
        drawSparkleStar(ctx: &ctx, center: CGPoint(x: cx + 7.8, y: cy - 5.2), radius: 2.4, color: Color(red: 0.86, green: 0.91, blue: 1.0).opacity(0.90), t: t * 1.5)
    }

    // MARK: - XiaoZhi Exclusive 12-Sprite Motion Engine

    private struct PetMotion {
        let offsetX: CGFloat
        let offsetY: CGFloat
        let scaleX: CGFloat
        let scaleY: CGFloat
        let tiltRad: Double
        let facing: CGFloat
    }

    private struct BlendedSpritePick {
        let sprite: NSImage
        let nextSprite: NSImage?
        let blend: Double
        let liftRatio: CGFloat
        let popPulse: Double
    }

    private func selectFullBodyMascotFrame(
        base: NSImage,
        actions: MascotActionSprites,
        mood: IslandMood,
        t: Double,
        poke: Double
    ) -> BlendedSpritePick {
        if poke > 0.12, !actions.dance.isEmpty {
            let idx = abs(pokeNonce) % actions.dance.count
            let hop = CGFloat(sin(poke * .pi)) * 0.11
            return BlendedSpritePick(sprite: actions.dance[idx], nextSprite: nil, blend: 0, liftRatio: hop, popPulse: poke)
        }

        let fadeWin = 0.18
        func phasedPick(segments: [(end: Double, sprite: NSImage, lift: (Double, Double) -> CGFloat)], cycle: Double) -> BlendedSpritePick {
            let raw = t.truncatingRemainder(dividingBy: cycle)
            let pos = raw < 0 ? raw + cycle : raw
            var prevEnd: Double = 0
            for idx in 0..<segments.count {
                let seg = segments[idx]
                if pos < seg.end || idx == segments.count - 1 {
                    let nextSeg = segments[(idx + 1) % segments.count]
                    let dur = max(0.05, seg.end - prevEnd)
                    let localFrac = min(1, max(0, (pos - prevEnd) / dur))
                    let timeLeft = seg.end - pos
                    let timeIn = pos - prevEnd
                    let blend = (timeLeft < fadeWin && seg.sprite !== nextSeg.sprite)
                        ? (1.0 - max(0, timeLeft / fadeWin))
                        : 0
                    let pop = (timeIn < 0.20) ? (1.0 - timeIn / 0.20) : 0
                    return BlendedSpritePick(
                        sprite: seg.sprite,
                        nextSprite: nextSeg.sprite,
                        blend: blend,
                        liftRatio: seg.lift(localFrac, t),
                        popPulse: pop
                    )
                }
                prevEnd = seg.end
            }
            return BlendedSpritePick(sprite: base, nextSprite: nil, blend: 0, liftRatio: 0, popPulse: 0)
        }

        switch mood {
        case .idle, .attention:
            return BlendedSpritePick(sprite: base, nextSprite: nil, blend: 0, liftRatio: 0, popPulse: 0)

        case .working:
            guard actions.dance.count >= 4 else {
                return BlendedSpritePick(sprite: base, nextSprite: nil, blend: 0, liftRatio: 0, popPulse: 0)
            }
            if allowExcursionHandoff {
                let mod = t.truncatingRemainder(dividingBy: IslandExcursionClock.cycleDuration)
                let c = mod < 0 ? mod + IslandExcursionClock.cycleDuration : mod
                if c >= 3.55 && c < IslandExcursionClock.homeDuration {
                    if c < 4.15 {
                        let timeLeft = 4.15 - c
                        let blend = timeLeft < fadeWin ? (1.0 - max(0, timeLeft / fadeWin)) : 0
                        return BlendedSpritePick(sprite: actions.dance[3], nextSprite: actions.dance[0], blend: blend, liftRatio: 0.025, popPulse: c < 3.75 ? (1.0 - (c - 3.55) / 0.20) : 0)
                    } else {
                        let hopFrac = (c - 4.15) / max(0.05, IslandExcursionClock.homeDuration - 4.15)
                        return BlendedSpritePick(sprite: actions.dance[0], nextSprite: nil, blend: 0, liftRatio: CGFloat(sin(hopFrac * .pi)) * 0.075, popPulse: c < 4.35 ? (1.0 - (c - 4.15) / 0.20) : 0)
                    }
                }
                let preBlend = (c >= 3.37 && c < 3.55) ? (c - 3.37) / 0.18 : 0
                return BlendedSpritePick(sprite: base, nextSprite: preBlend > 0 ? actions.dance[3] : nil, blend: preBlend, liftRatio: 0, popPulse: 0)
            } else {
                return phasedPick(segments: [
                    (2.6, base, { _, _ in 0 }),
                    (3.4, actions.dance[3], { f, _ in CGFloat(sin(f * .pi)) * 0.032 }),
                    (4.1, actions.dance[1], { f, _ in CGFloat(sin(f * .pi)) * 0.040 }),
                    (4.8, actions.dance[2], { f, _ in CGFloat(sin(f * .pi)) * 0.040 }),
                    (5.6, actions.dance[0], { f, _ in CGFloat(sin(f * .pi)) * 0.095 })
                ], cycle: 5.6)
            }

        case .done:
            guard actions.dance.count >= 4 else {
                return BlendedSpritePick(sprite: base, nextSprite: nil, blend: 0, liftRatio: 0, popPulse: 0)
            }
            return phasedPick(segments: [
                (0.75, actions.dance[0], { f, _ in CGFloat(sin(f * .pi)) * 0.115 }),
                (1.40, actions.dance[1], { f, _ in CGFloat(sin(f * .pi)) * 0.032 }),
                (2.05, actions.dance[2], { f, _ in CGFloat(sin(f * .pi)) * 0.032 }),
                (2.70, actions.dance[3], { _, now in CGFloat(abs(sin(now * 7.4))) * 0.038 }),
                (4.50, base, { _, _ in 0 })
            ], cycle: 4.5)
        }
    }

    private func computeCrispMascotMotion(t: Double, s: CGFloat, mood: IslandMood, extraLiftRatio: CGFloat, popPulse: Double = 0) -> PetMotion {
        let popElastic = CGFloat(sin(popPulse * .pi)) * 0.052
        switch mood {
        case .idle:
            let breath = CGFloat(sin(t * 2.1))
            let sway = sin(t * 1.15) * 0.028
            return PetMotion(
                offsetX: CGFloat(sin(t * 0.85)) * s * 0.012,
                offsetY: breath * s * 0.016 - extraLiftRatio * s,
                scaleX: (1.0 + breath * 0.022) * (1.0 + popElastic),
                scaleY: (1.0 - breath * 0.020) * (1.0 - popElastic * 0.85),
                tiltRad: sway,
                facing: 1.0
            )
        case .working:
            let groove = sin(t * 6.8)
            let tap = CGFloat(abs(groove))
            let tapSquash = CGFloat(1.0 - tap) * 0.026
            let airStretch = extraLiftRatio * 0.55
            return PetMotion(
                offsetX: CGFloat(sin(t * 3.4)) * s * 0.014,
                offsetY: -tap * s * 0.026 - extraLiftRatio * s,
                scaleX: (1.0 + tapSquash - airStretch * 0.5) * (1.0 + popElastic),
                scaleY: (1.0 - tapSquash + airStretch * 0.65) * (1.0 - popElastic * 0.85),
                tiltRad: sin(t * 3.4) * 0.042,
                facing: 1.0
            )
        case .attention:
            let cycle = t.truncatingRemainder(dividingBy: 1.32)
            let c = cycle < 0 ? cycle + 1.32 : cycle
            var hop: CGFloat = 0
            var sx: CGFloat = 1.0
            var sy: CGFloat = 1.0
            var tilt: Double = sin(t * 8.5) * 0.045
            if c < 0.12 {
                let k = CGFloat(sin((c / 0.12) * .pi * 0.5))
                sx = 1.0 + k * 0.075
                sy = 1.0 - k * 0.075
            } else if c < 0.44 {
                let p = (c - 0.12) / 0.32
                hop = CGFloat(sin(p * .pi))
                sx = 1.0 - hop * 0.055
                sy = 1.0 + hop * 0.068
                tilt = 0.065 * cos(p * .pi)
            } else if c < 0.72 {
                let p = (c - 0.44) / 0.28
                hop = CGFloat(sin(p * .pi)) * 0.76
                sx = 1.0 - hop * 0.042
                sy = 1.0 + hop * 0.052
                tilt = -0.055 * cos(p * .pi)
            } else if c < 0.90 {
                let lp = (c - 0.72) / 0.18
                let damp = CGFloat(sin(lp * .pi)) * (1.0 - CGFloat(lp) * 0.5)
                sx = 1.0 + damp * 0.065
                sy = 1.0 - damp * 0.060
                tilt = 0
            } else {
                tilt = sin(t * 4.5) * 0.025
            }
            return PetMotion(
                offsetX: 0,
                offsetY: -hop * s * 0.095 - extraLiftRatio * s,
                scaleX: sx,
                scaleY: sy,
                tiltRad: tilt,
                facing: 1.0
            )
        case .done:
            let groove = sin(t * 4.6)
            let bounce = CGFloat(abs(groove))
            let airStretch = min(0.075, extraLiftRatio * 0.65)
            return PetMotion(
                offsetX: CGFloat(sin(t * 2.3)) * s * 0.018,
                offsetY: -bounce * s * 0.024 - extraLiftRatio * s,
                scaleX: (1.0 + (1.0 - bounce) * 0.028 - airStretch * 0.55) * (1.0 + popElastic),
                scaleY: (1.0 - (1.0 - bounce) * 0.026 + airStretch * 0.70) * (1.0 - popElastic * 0.85),
                tiltRad: sin(t * 2.3) * 0.055,
                facing: 1.0
            )
        }
    }

    private func drawXiaoZhi(ctx: inout GraphicsContext, w: CGFloat, s: CGFloat, patrolSpan: CGFloat, t: Double, mood: IslandMood, poke: Double) {
        _ = patrolSpan
        guard let baseSprite = CompanionSpriteStore.xiaozhiSprites[mood] ?? CompanionSpriteStore.xiaozhiSprites[.done] else { return }
        let pick = selectFullBodyMascotFrame(
            base: baseSprite,
            actions: CompanionSpriteStore.xiaozhiActions,
            mood: mood,
            t: t,
            poke: poke
        )
        let m = computeCrispMascotMotion(t: t, s: s, mood: mood, extraLiftRatio: pick.liftRatio, popPulse: pick.popPulse)
        let cx = w * 0.5 + m.offsetX
        let cy = s * 0.54 + m.offsetY

        let roastAmber = Color(red: 0.88, green: 0.65, blue: 0.44)
        let silverFrost = Color(red: 0.80, green: 0.86, blue: 0.95)
        let bulbGold = Color(red: 1.0, green: 0.88, blue: 0.46)
        let coralAlert = Color(red: 1.0, green: 0.34, blue: 0.40)

        switch mood {
        case .idle:
            let breath = 0.22 + 0.07 * sin(t * 2.0)
            let glowR = s * 0.50
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR * 0.92, width: glowR * 2, height: glowR * 1.84)),
                with: .radialGradient(
                    Gradient(colors: [roastAmber.opacity(breath), silverFrost.opacity(breath * 0.48), .clear]),
                    center: CGPoint(x: cx, y: cy),
                    startRadius: s * 0.04,
                    endRadius: glowR
                )
            )

        case .working:
            let glowR = s * 0.52
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR * 0.92, width: glowR * 2, height: glowR * 1.84)),
                with: .radialGradient(
                    Gradient(colors: [roastAmber.opacity(0.32), silverFrost.opacity(0.20), .clear]),
                    center: CGPoint(x: cx, y: cy),
                    startRadius: s * 0.05,
                    endRadius: glowR
                )
            )
            let focusR = s * (0.34 + CGFloat(sin(t * 4.8)) * 0.03)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: cx - focusR, y: cy - focusR * 0.88, width: focusR * 2, height: focusR * 1.76)),
                with: .color(silverFrost.opacity(0.30)),
                lineWidth: max(0.85, s * 0.024)
            )

        case .attention:
            let glowR = s * 0.52
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR * 0.92, width: glowR * 2, height: glowR * 1.84)),
                with: .radialGradient(
                    Gradient(colors: [coralAlert.opacity(0.32), bulbGold.opacity(0.24), .clear]),
                    center: CGPoint(x: cx, y: cy),
                    startRadius: s * 0.05,
                    endRadius: glowR
                )
            )
            let rp1 = CGFloat(t.truncatingRemainder(dividingBy: 1.0))
            let rp2 = CGFloat((t + 0.5).truncatingRemainder(dividingBy: 1.0))
            let r1 = s * (0.26 + rp1 * 0.30)
            let r2 = s * (0.26 + rp2 * 0.30)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: cx - r1, y: cy - r1, width: r1 * 2, height: r1 * 2)),
                with: .color(coralAlert.opacity(Double(1.0 - rp1) * 0.78)),
                lineWidth: max(1.0, s * 0.032)
            )
            ctx.stroke(
                Path(ellipseIn: CGRect(x: cx - r2, y: cy - r2, width: r2 * 2, height: r2 * 2)),
                with: .color(bulbGold.opacity(Double(1.0 - rp2) * 0.68)),
                lineWidth: max(0.9, s * 0.026)
            )

        case .done:
            let glowR = s * 0.54
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR * 0.92, width: glowR * 2, height: glowR * 1.84)),
                with: .radialGradient(
                    Gradient(colors: [roastAmber.opacity(0.30), bulbGold.opacity(0.24), .clear]),
                    center: CGPoint(x: cx, y: cy),
                    startRadius: s * 0.05,
                    endRadius: glowR
                )
            )
            let auroraR = s * 0.41
            let auroraRect = CGRect(x: cx - auroraR, y: cy - auroraR, width: auroraR * 2, height: auroraR * 2)
            ctx.stroke(
                Path(ellipseIn: auroraRect),
                with: .conicGradient(
                    Gradient(colors: [roastAmber, bulbGold, silverFrost, roastAmber]),
                    center: CGPoint(x: cx, y: cy),
                    angle: Angle(radians: t * 2.6)
                ),
                style: StrokeStyle(lineWidth: max(1.2, s * 0.042), lineCap: .round)
            )
        }

        let drawSide = s * (isCompactStage ? 1.06 : 1.04)
        CompanionSpriteStore.drawFluidSprite(
            ctx: &ctx,
            sprite: pick.sprite,
            nextSprite: pick.nextSprite,
            blend: pick.blend,
            center: CGPoint(x: cx, y: cy),
            drawSide: drawSide,
            scaleX: m.scaleX,
            scaleY: m.scaleY,
            tiltRad: m.tiltRad,
            flipX: m.facing
        )

        switch mood {
        case .idle:
            drawSparkleStar(ctx: &ctx, center: CGPoint(x: cx - s * 0.34, y: cy - s * 0.28), radius: s * 0.056, color: silverFrost.opacity(0.75), t: t * 0.9)

        case .working:
            for i in 0..<2 {
                let p = CGFloat((t * 0.60 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1.0))
                let sx = cx + m.facing * s * (i == 0 ? 0.24 : 0.30) + CGFloat(sin(t * 2.8 + Double(i) * 1.7)) * s * 0.025
                let sy = cy - s * (0.04 + p * 0.26)
                let r = s * (0.032 + p * 0.024)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: sx - r, y: sy - r, width: r * 2, height: r * 2)),
                    with: .color(Color(red: 1.0, green: 0.95, blue: 0.86).opacity(Double(sin(Double(p) * .pi)) * 0.38))
                )
            }
            drawSparkleStar(ctx: &ctx, center: CGPoint(x: cx - m.facing * s * 0.32, y: cy - s * 0.30), radius: s * 0.062, color: silverFrost, t: t * 1.5)

        case .attention:
            drawAlertBadge(ctx: &ctx, center: CGPoint(x: cx - s * 0.35, y: cy - s * 0.32), radius: s * 0.125, t: t)
            drawSparkleStar(ctx: &ctx, center: CGPoint(x: cx + s * 0.36, y: cy - s * 0.36), radius: s * 0.068, color: bulbGold, t: t * 2.2)

        case .done:
            for i in 0..<2 {
                let p = CGFloat((t * 0.92 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1.0))
                let dx = cx + (i == 0 ? s * 0.28 : -s * 0.30) + CGFloat(sin(t * 4.5 + Double(i) * 2.0)) * s * 0.03
                let dy = cy - s * 0.16 - p * s * 0.28
                let dr = s * (0.044 + (1.0 - p) * 0.022)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: dx - dr, y: dy - dr, width: dr * 2, height: dr * 2)),
                    with: .color((i == 0 ? bulbGold : silverFrost).opacity(Double(sin(Double(p) * .pi)) * 0.92))
                )
            }
            drawSparkleStar(ctx: &ctx, center: CGPoint(x: cx - s * 0.36, y: cy - s * 0.28), radius: s * 0.082, color: bulbGold, t: t)
            drawSparkleStar(ctx: &ctx, center: CGPoint(x: cx + s * 0.37, y: cy - s * 0.30), radius: s * 0.080, color: silverFrost, t: t + 0.9)
        }
    }

    // MARK: - Shared Micro Effects

    private func drawAlertBadge(ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, t: Double) {
        let pulse = 1.0 + CGFloat(sin(t * 7.0)) * 0.10
        let r = radius * pulse
        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
            with: .color(Color(red: 1.0, green: 0.28, blue: 0.32))
        )
        ctx.stroke(
            Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
            with: .color(Color.white.opacity(0.85)),
            lineWidth: max(0.8, r * 0.18)
        )
        let bw = max(1.2, r * 0.34)
        ctx.fill(
            Path(roundedRect: CGRect(x: center.x - bw * 0.5, y: center.y - r * 0.55, width: bw, height: r * 0.72), cornerRadius: bw * 0.5),
            with: .color(.white)
        )
        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - bw * 0.55, y: center.y + r * 0.28, width: bw * 1.1, height: bw * 1.1)),
            with: .color(.white)
        )
    }

    private func drawSparkleStar(ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color, t: Double) {
        let twinkle = CGFloat(0.68 + 0.32 * sin(t * 5.2))
        let r = radius * twinkle
        let inner = r * 0.28
        var star = Path()
        star.move(to: CGPoint(x: center.x, y: center.y - r))
        star.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y), control: CGPoint(x: center.x + inner, y: center.y - inner))
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r), control: CGPoint(x: center.x + inner, y: center.y + inner))
        star.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y), control: CGPoint(x: center.x - inner, y: center.y + inner))
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r), control: CGPoint(x: center.x - inner, y: center.y - inner))
        star.closeSubpath()
        ctx.fill(star, with: .color(color))
    }

    private func drawPokeParticles(ctx: inout GraphicsContext, cx: CGFloat, s: CGFloat, progress: Double) {
        let alpha = max(0, 1.0 - progress)
        let color = Color(red: 0.90, green: 0.69, blue: 0.48)
        for i in 0..<3 {
            let angle = -Double.pi * 0.75 + Double(i) * 0.45
            let dist = CGFloat(progress) * s * 0.36
            let px = cx + CGFloat(cos(angle)) * dist
            let py = s * 0.35 + CGFloat(sin(angle)) * dist - CGFloat(progress) * s * 0.08
            let r = s * 0.055 * CGFloat(1.0 - progress * 0.4)
            drawSparkleStar(ctx: &ctx, center: CGPoint(x: px, y: py), radius: r * 1.4, color: color.opacity(alpha), t: progress * 4.0)
        }
    }
}
