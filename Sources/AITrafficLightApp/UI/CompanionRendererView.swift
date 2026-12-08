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

    static func prewarmAll() {
        _ = xiaozhiSprites
        _ = xiaozhiActions
    }

    static func prewarmAvatars() {
        prewarmAll()
    }

    /// Clean, feet-anchored 120Hz crossfade sprite renderer (no ghosting trail noise).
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
        _ = echoOffset
        _ = echoOpacity
        let clampedBlend = min(max(blend, 0), 1)
        let shouldBlend = (nextSprite != nil && nextSprite !== sprite && clampedBlend > 0.01)
        let pivotY = drawSide * 0.42
        let drawRect = CGRect(x: -drawSide * 0.5, y: -drawSide * 0.5 - pivotY, width: drawSide, height: drawSide)

        let smoothB = clampedBlend * clampedBlend * (3.0 - 2.0 * clampedBlend)
        ctx.drawLayer { layerCtx in
            if shouldBlend {
                layerCtx.opacity = 1.0 - smoothB * 0.42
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
                lastBoxArrivalTime = Date().timeIntervalSinceReferenceDate
            }
        }
    }

    private func canvasView(time: Double, pokeAge: Double, arrivalAge: Double) -> some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let w = canvasSize.width
            let pokeBoost = (pokeAge >= 0 && pokeAge < 0.85) ? (1.0 - pokeAge / 0.85) : 0.0

            let isAwayOnExcursion = allowExcursionHandoff
                && IslandExcursionClock.hidesLeftWingPet(at: time, mood: mood, theme: theme)

            let clockLanding = allowExcursionHandoff
                ? IslandExcursionClock.landingBounceProgress(at: time, mood: mood)
                : nil
            let moodArrivalDur = 0.45
            let moodLanding: Double? = (allowExcursionHandoff && arrivalAge >= 0 && arrivalAge < moodArrivalDur)
                ? (arrivalAge / moodArrivalDur)
                : nil
            let landingP = moodLanding ?? clockLanding

            if isAwayOnExcursion {
                drawMinimalAwayCoffeeIcon(ctx: &ctx, w: w, s: s, t: time)
            } else if let lp = landingP {
                // Restrained, tactile micro-settle squash without loud rings or starbursts
                let damp = exp(-lp * 5.0)
                let settle = sin(lp * .pi * 2.0) * damp
                let scaleX = 1.0 + CGFloat(settle * 0.12)
                let scaleY = 1.0 - CGFloat(settle * 0.11)
                let dropY = CGFloat((1.0 - min(1.0, lp * 4.5)) * -2.2)

                ctx.drawLayer { landLayer in
                    landLayer.translateBy(x: w * 0.5, y: s * 0.56 + dropY)
                    landLayer.scaleBy(x: scaleX, y: scaleY)
                    landLayer.translateBy(x: -w * 0.5, y: -s * 0.56)
                    drawXiaoZhi(ctx: &landLayer, w: w, s: s, t: time, mood: mood, poke: pokeBoost)
                }
            } else {
                drawXiaoZhi(ctx: &ctx, w: w, s: s, t: time, mood: mood, poke: pokeBoost)
            }
        }
    }

    // MARK: - Minimalist Monochrome Coffee Cup Marker While XiaoZhi Roams

    private func drawMinimalAwayCoffeeIcon(ctx: inout GraphicsContext, w: CGFloat, s: CGFloat, t: Double) {
        let cx = w * 0.5
        let cy = s * 0.56 + CGFloat(sin(t * 2.0)) * 0.6
        let ink = Color.white.opacity(0.76)

        // Clean minimalist ceramic cup silhouette
        let mugRect = CGRect(x: cx - 5.4, y: cy - 1.0, width: 9.8, height: 7.4)
        let mugPath = Path(roundedRect: mugRect, cornerRadius: 2.4)
        ctx.stroke(mugPath, with: .color(ink), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))

        // Subtle handle
        var handle = Path()
        handle.addArc(center: CGPoint(x: cx + 4.4, y: cy + 2.5), radius: 2.2, startAngle: .degrees(-72), endAngle: .degrees(72), clockwise: false)
        ctx.stroke(handle, with: .color(ink), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

        // 2 delicate breathing steam lines
        for idx in 0..<2 {
            let sx = cx - 2.0 + CGFloat(idx) * 3.4
            let phase = t * 2.4 + Double(idx) * 1.1
            var steam = Path()
            steam.move(to: CGPoint(x: sx, y: cy - 2.4))
            steam.addCurve(
                to: CGPoint(x: sx + CGFloat(sin(phase)) * 0.9, y: cy - 6.8),
                control1: CGPoint(x: sx - 1.0, y: cy - 3.8),
                control2: CGPoint(x: sx + 1.0, y: cy - 5.4)
            )
            let sa = 0.36 + 0.28 * sin(phase)
            ctx.stroke(steam, with: .color(Color.white.opacity(sa)), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))
        }
    }

    // MARK: - Minimalist 120Hz XiaoZhi Motion Engine

    private struct PetMotion {
        let offsetX: CGFloat
        let offsetY: CGFloat
        let scaleX: CGFloat
        let scaleY: CGFloat
        let tiltRad: Double
    }

    private struct BlendedSpritePick {
        let sprite: NSImage
        let nextSprite: NSImage?
        let blend: Double
        let liftRatio: CGFloat
        let popPulse: Double
    }

    private func selectMinimalFrame(
        base: NSImage,
        actions: MascotActionSprites,
        mood: IslandMood,
        t: Double,
        poke: Double
    ) -> BlendedSpritePick {
        if poke > 0.12, !actions.dance.isEmpty {
            let idx = abs(pokeNonce) % actions.dance.count
            let hop = CGFloat(sin(poke * .pi)) * 0.085
            return BlendedSpritePick(sprite: actions.dance[idx], nextSprite: nil, blend: 0, liftRatio: hop, popPulse: poke)
        }

        // Clean, serene state representation: keep each of the 4 states instantly recognizable without hyperactive cycling.
        // Only during `.done` do we mix in a gentle brief celebratory cheer frame; `.working` smoothly cues departure right before roaming.
        switch mood {
        case .idle, .attention:
            return BlendedSpritePick(sprite: base, nextSprite: nil, blend: 0, liftRatio: 0, popPulse: 0)

        case .working:
            if allowExcursionHandoff, actions.dance.count >= 1 {
                let mod = t.truncatingRemainder(dividingBy: IslandExcursionClock.cycleDuration)
                let c = mod < 0 ? mod + IslandExcursionClock.cycleDuration : mod
                if c >= 4.15 && c < IslandExcursionClock.homeDuration {
                    let hopFrac = (c - 4.15) / max(0.05, IslandExcursionClock.homeDuration - 4.15)
                    return BlendedSpritePick(sprite: actions.dance[0], nextSprite: nil, blend: 0, liftRatio: CGFloat(sin(hopFrac * .pi)) * 0.055, popPulse: 0)
                }
                let preBlend = (c >= 3.95 && c < 4.15) ? (c - 3.95) / 0.20 : 0
                return BlendedSpritePick(sprite: base, nextSprite: preBlend > 0 ? actions.dance[0] : nil, blend: preBlend, liftRatio: 0, popPulse: 0)
            }
            return BlendedSpritePick(sprite: base, nextSprite: nil, blend: 0, liftRatio: 0, popPulse: 0)

        case .done:
            guard actions.dance.count >= 2 else {
                return BlendedSpritePick(sprite: base, nextSprite: nil, blend: 0, liftRatio: 0, popPulse: 0)
            }
            let cycle = 4.6
            let raw = t.truncatingRemainder(dividingBy: cycle)
            let pos = raw < 0 ? raw + cycle : raw
            // Mostly shows the iconic coffee-and-peace-sign `done` hero pose with a brief gentle cheer
            if pos < 3.4 {
                let blend = pos > 3.22 ? (pos - 3.22) / 0.18 : 0
                return BlendedSpritePick(sprite: base, nextSprite: blend > 0 ? actions.dance[1] : nil, blend: blend, liftRatio: 0, popPulse: 0)
            } else {
                let local = (pos - 3.4) / 1.2
                let blend = pos > 4.42 ? (pos - 4.42) / 0.18 : 0
                return BlendedSpritePick(sprite: actions.dance[1], nextSprite: blend > 0 ? base : nil, blend: blend, liftRatio: CGFloat(sin(local * .pi)) * 0.035, popPulse: 0)
            }
        }
    }

    private func computeMinimalMotion(t: Double, s: CGFloat, mood: IslandMood, extraLiftRatio: CGFloat, popPulse: Double = 0) -> PetMotion {
        let popElastic = CGFloat(sin(popPulse * .pi)) * 0.04
        switch mood {
        case .idle:
            let breath = CGFloat(sin(t * 1.8))
            return PetMotion(
                offsetX: 0,
                offsetY: breath * s * 0.012 - extraLiftRatio * s,
                scaleX: (1.0 + breath * 0.016) * (1.0 + popElastic),
                scaleY: (1.0 - breath * 0.015) * (1.0 - popElastic * 0.8),
                tiltRad: sin(t * 0.9) * 0.016
            )
        case .working:
            let tap = CGFloat(abs(sin(t * 5.2)))
            return PetMotion(
                offsetX: CGFloat(sin(t * 2.4)) * s * 0.008,
                offsetY: -tap * s * 0.014 - extraLiftRatio * s,
                scaleX: (1.0 + (1.0 - tap) * 0.014) * (1.0 + popElastic),
                scaleY: (1.0 - (1.0 - tap) * 0.012) * (1.0 - popElastic * 0.8),
                tiltRad: sin(t * 2.6) * 0.020
            )
        case .attention:
            // Crisp, dignified gentle double-nod so attention is clear without frantic hopping
            let cycle = t.truncatingRemainder(dividingBy: 1.8)
            let c = cycle < 0 ? cycle + 1.8 : cycle
            var hop: CGFloat = 0
            var tilt: Double = 0
            if c < 0.34 {
                let p = c / 0.34
                hop = CGFloat(sin(p * .pi)) * 0.65
                tilt = 0.04 * cos(p * .pi)
            } else if c < 0.66 {
                let p = (c - 0.34) / 0.32
                hop = CGFloat(sin(p * .pi)) * 0.45
                tilt = -0.03 * cos(p * .pi)
            }
            return PetMotion(
                offsetX: 0,
                offsetY: -hop * s * 0.065 - extraLiftRatio * s,
                scaleX: 1.0 - hop * 0.025,
                scaleY: 1.0 + hop * 0.032,
                tiltRad: tilt
            )
        case .done:
            let bounce = CGFloat(abs(sin(t * 3.6)))
            return PetMotion(
                offsetX: CGFloat(sin(t * 1.8)) * s * 0.010,
                offsetY: -bounce * s * 0.018 - extraLiftRatio * s,
                scaleX: (1.0 + (1.0 - bounce) * 0.018) * (1.0 + popElastic),
                scaleY: (1.0 - (1.0 - bounce) * 0.016) * (1.0 - popElastic * 0.8),
                tiltRad: sin(t * 1.8) * 0.028
            )
        }
    }

    private func drawXiaoZhi(ctx: inout GraphicsContext, w: CGFloat, s: CGFloat, t: Double, mood: IslandMood, poke: Double) {
        guard let baseSprite = CompanionSpriteStore.xiaozhiSprites[mood] ?? CompanionSpriteStore.xiaozhiSprites[.done] else { return }
        let pick = selectMinimalFrame(
            base: baseSprite,
            actions: CompanionSpriteStore.xiaozhiActions,
            mood: mood,
            t: t,
            poke: poke
        )
        let m = computeMinimalMotion(t: t, s: s, mood: mood, extraLiftRatio: pick.liftRatio, popPulse: pick.popPulse)
        let cx = w * 0.5 + m.offsetX
        let cy = s * 0.54 + m.offsetY

        // Whisper-soft ambient cushion behind XiaoZhi (no hard rings, no neon spin, no clutter)
        let glowR = s * 0.48
        ctx.fill(
            Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR * 0.90, width: glowR * 2, height: glowR * 1.80)),
            with: .radialGradient(
                Gradient(colors: [mood.ambientGlow, .clear]),
                center: CGPoint(x: cx, y: cy),
                startRadius: s * 0.04,
                endRadius: glowR
            )
        )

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
            flipX: 1.0
        )
    }
}
