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

    /// Clean, feet-anchored 120Hz crossfade sprite renderer.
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

/// Default calm 4-state artisan pour-over coffee cup, with XiaoZhi as a click-to-summon
/// & occasional in-wing Easter Egg cameo (strictly inside the notch/pill, never dropping downward).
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
    var forceEasterEgg: Bool = false

    @State private var lastPokeTime: TimeInterval = -100
    @State private var lastMoodCameoTime: TimeInterval = -100

    private static let pokeCameoDuration: Double = 4.2
    private static let moodCameoDuration: Double = 3.8
    private static let autoCameoCycle: Double = 48.0
    private static let autoCameoWindow: Double = 5.5

    var body: some View {
        let effectiveWidth = stageWidth ?? size
        Group {
            if let staticTime {
                canvasView(time: staticTime, pokeAge: forceEasterEgg ? 0.8 : 99, moodCameoAge: 99)
            } else {
                let resolvedInterval = useCustomTimelineInterval
                    ? timelineInterval
                    : (mood == .idle ? 0.0155 : nil)
                TimelineView(.animation(minimumInterval: resolvedInterval, paused: isPaused)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    let pokeAge = now - lastPokeTime
                    let moodCameoAge = now - lastMoodCameoTime
                    canvasView(time: now, pokeAge: pokeAge, moodCameoAge: moodCameoAge)
                }
            }
        }
        .frame(width: effectiveWidth, height: size)
        .onChange(of: pokeNonce) { _, _ in
            lastPokeTime = Date().timeIntervalSinceReferenceDate
        }
        .onChange(of: mood) { oldMood, newMood in
            // Brief XiaoZhi greeting cameo inside the notch wing when a task finishes or needs confirmation
            if isCompactStage && oldMood != newMood && (newMood == .attention || newMood == .done) {
                lastMoodCameoTime = Date().timeIntervalSinceReferenceDate
            }
        }
    }

    private struct CameoState {
        let alpha: Double
        let localProgress: Double
        let isClickSummoned: Bool
        let isHorizontalSprint: Bool
    }

    private func evaluateCameo(time: Double, pokeAge: Double, moodCameoAge: Double, w: CGFloat, s: CGFloat) -> CameoState {
        func smoothEnvelope(age: Double, duration: Double, fadeIn: Double = 0.24, fadeOut: Double = 0.45) -> Double {
            guard age >= 0 && age < duration else { return 0 }
            if age < fadeIn {
                let p = age / fadeIn
                return p * p * (3.0 - 2.0 * p)
            }
            if age > duration - fadeOut {
                let p = max(0, (duration - age) / fadeOut)
                return p * p * (3.0 - 2.0 * p)
            }
            return 1.0
        }

        if forceEasterEgg {
            let sprint = isCompactStage && mood == .working && w > s * 1.6
            return CameoState(alpha: 1.0, localProgress: 0.45, isClickSummoned: !isCompactStage, isHorizontalSprint: sprint)
        }

        // 1. User click-to-summon Easter Egg (highest priority!)
        let pokeAlpha = smoothEnvelope(age: pokeAge, duration: Self.pokeCameoDuration, fadeIn: 0.22, fadeOut: 0.48)
        if pokeAlpha > 0.01 {
            return CameoState(
                alpha: pokeAlpha,
                localProgress: min(1, max(0, pokeAge / Self.pokeCameoDuration)),
                isClickSummoned: true,
                isHorizontalSprint: false
            )
        }

        // 2. Status-change brief greeting cameo in compact notch bar
        if isCompactStage {
            let moodAlpha = smoothEnvelope(age: moodCameoAge, duration: Self.moodCameoDuration, fadeIn: 0.28, fadeOut: 0.50)
            if moodAlpha > 0.01 {
                return CameoState(
                    alpha: moodAlpha,
                    localProgress: min(1, max(0, moodCameoAge / Self.moodCameoDuration)),
                    isClickSummoned: false,
                    isHorizontalSprint: false
                )
            }

            // 3. Occasional automatic cameo inside the left notch wing (every 48s for 5.5s)
            let cycle = Self.autoCameoCycle
            let win = Self.autoCameoWindow
            let mod = time.truncatingRemainder(dividingBy: cycle)
            let c = mod < 0 ? mod + cycle : mod
            let start = cycle - win
            if c >= start {
                let age = c - start
                let autoAlpha = smoothEnvelope(age: age, duration: win, fadeIn: 0.42, fadeOut: 0.48)
                let cycleIdx = Int(floor(time / cycle))
                let sprint = (mood == .working) && (abs(cycleIdx) % 2 == 1) && (w > s * 1.6)
                return CameoState(
                    alpha: autoAlpha,
                    localProgress: min(1, max(0, age / win)),
                    isClickSummoned: false,
                    isHorizontalSprint: sprint
                )
            }
        }

        return CameoState(alpha: 0, localProgress: 0, isClickSummoned: false, isHorizontalSprint: false)
    }

    private func canvasView(time: Double, pokeAge: Double, moodCameoAge: Double) -> some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let w = canvasSize.width
            let cameo = evaluateCameo(time: time, pokeAge: pokeAge, moodCameoAge: moodCameoAge, w: w, s: s)

            // 1. Default 4-State Artisan Pour-Over Coffee Cup
            let coffeeAlpha = max(0, 1.0 - cameo.alpha * 1.15)
            if coffeeAlpha > 0.01 {
                ctx.drawLayer { coffeeCtx in
                    coffeeCtx.opacity = coffeeAlpha
                    let scaleDown = CGFloat(1.0 - cameo.alpha * 0.14)
                    coffeeCtx.translateBy(x: w * 0.5, y: s * 0.54)
                    coffeeCtx.scaleBy(x: scaleDown, y: scaleDown)
                    coffeeCtx.translateBy(x: -w * 0.5, y: -s * 0.54)
                    drawArtisanCoffeeCup(ctx: &coffeeCtx, cx: w * 0.5, cy: s * 0.55, s: s, t: time, mood: mood)
                }
            }

            // 2. Occasional / Click-Summoned XiaoZhi Easter Egg (100% strictly inside the notch/card box!)
            if cameo.alpha > 0.01 {
                let hopPop: CGFloat = cameo.isClickSummoned && pokeAge >= 0 && pokeAge < 0.65
                    ? CGFloat(sin((pokeAge / 0.65) * .pi)) * 0.085
                    : 0
                let entryScale = CGFloat(0.86 + 0.14 * cameo.alpha)
                ctx.drawLayer { petCtx in
                    petCtx.opacity = cameo.alpha
                    petCtx.translateBy(x: w * 0.5, y: s * 0.54)
                    petCtx.scaleBy(x: entryScale, y: entryScale)
                    petCtx.translateBy(x: -w * 0.5, y: -s * 0.54)
                    drawXiaoZhiCameo(
                        ctx: &petCtx,
                        w: w,
                        s: s,
                        t: time,
                        mood: mood,
                        cameo: cameo,
                        pokeHop: hopPop
                    )
                }
            }
        }
    }

    // MARK: - 4-State Artisan Pour-Over Coffee Cup

    private func drawArtisanCoffeeCup(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, s: CGFloat, t: Double, mood: IslandMood) {
        let u = s / 36.0 // normalized unit scale (1.0 at 36pt)

        // Subtle tactile tremor for `.attention` (brief 0.36s tap-tap every 2.2s, calm the rest of the time)
        var rattleRad: Double = 0
        var rattleX: CGFloat = 0
        var bobY: CGFloat = 0
        switch mood {
        case .idle:
            bobY = 0
        case .working:
            bobY = CGFloat(sin(t * 2.2)) * 0.55 * u
        case .attention:
            let c = t.truncatingRemainder(dividingBy: 2.2)
            let pos = c < 0 ? c + 2.2 : c
            if pos < 0.38 {
                let env = sin((pos / 0.38) * .pi)
                rattleRad = sin(pos * 44.0) * 0.065 * env
                rattleX = CGFloat(sin(pos * 44.0) * env) * 0.9 * u
            }
        case .done:
            bobY = CGFloat(sin(t * 2.6)) * 0.7 * u
        }

        // Soft diffused mood backlight behind the cup (whisper-restrained Space-Gray harmony)
        let glowColor: Color = switch mood {
        case .idle: Color.white.opacity(0.05)
        case .working: Color(red: 0.90, green: 0.66, blue: 0.36).opacity(0.20)
        case .attention: Color(red: 1.0, green: 0.36, blue: 0.38).opacity(0.24)
        case .done: Color(red: 0.24, green: 0.86, blue: 0.56).opacity(0.22)
        }
        let glowR = s * 0.44
        ctx.fill(
            Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR * 0.86, width: glowR * 2, height: glowR * 1.72)),
            with: .radialGradient(
                Gradient(colors: [glowColor, .clear]),
                center: CGPoint(x: cx, y: cy),
                startRadius: s * 0.04,
                endRadius: glowR
            )
        )

        let cupCenter = CGPoint(x: cx - 1.4 * u + rattleX, y: cy + 2.6 * u + bobY)
        let cupW: CGFloat = 16.4 * u
        let cupH: CGFloat = 13.4 * u
        let rimY = cupCenter.y - cupH * 0.5
        let baseY = cupCenter.y + cupH * 0.5

        // Grounding minimalist saucer line beneath cup
        var saucer = Path()
        saucer.move(to: CGPoint(x: cx - 10.0 * u, y: baseY + 1.8 * u))
        saucer.addLine(to: CGPoint(x: cx + 7.2 * u, y: baseY + 1.8 * u))
        ctx.stroke(
            saucer,
            with: .color(Color.white.opacity(mood == .idle ? 0.18 : 0.34)),
            style: StrokeStyle(lineWidth: max(0.8, 1.15 * u), lineCap: .round)
        )

        ctx.drawLayer { cupCtx in
            cupCtx.translateBy(x: cupCenter.x, y: baseY)
            cupCtx.rotate(by: .radians(rattleRad))
            cupCtx.translateBy(x: -cupCenter.x, y: -baseY)

            // Gently tapered artisan ceramic mug path
            var cup = Path()
            let leftTop = cupCenter.x - cupW * 0.5
            let rightTop = cupCenter.x + cupW * 0.5
            let leftBot = cupCenter.x - cupW * 0.39
            let rightBot = cupCenter.x + cupW * 0.39
            cup.move(to: CGPoint(x: leftTop, y: rimY + 1.2 * u))
            cup.addLine(to: CGPoint(x: rightTop, y: rimY + 1.2 * u))
            cup.addCurve(
                to: CGPoint(x: rightBot, y: baseY),
                control1: CGPoint(x: rightTop, y: baseY - 2.6 * u),
                control2: CGPoint(x: rightBot + 1.6 * u, y: baseY)
            )
            cup.addLine(to: CGPoint(x: leftBot, y: baseY))
            cup.addCurve(
                to: CGPoint(x: leftTop, y: rimY + 1.2 * u),
                control1: CGPoint(x: leftBot - 1.6 * u, y: baseY),
                control2: CGPoint(x: leftTop, y: baseY - 2.6 * u)
            )
            cup.closeSubpath()

            // Ceramic cup body fill & stroke tailored per mood
            switch mood {
            case .idle:
                cupCtx.fill(cup, with: .color(Color.white.opacity(0.07)))
                cupCtx.stroke(cup, with: .color(Color.white.opacity(0.46)), style: StrokeStyle(lineWidth: max(0.95, 1.35 * u), lineJoin: .round))

            case .working:
                cupCtx.fill(
                    cup,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.96, green: 0.93, blue: 0.89).opacity(0.24),
                            Color(red: 0.72, green: 0.46, blue: 0.24).opacity(0.42)
                        ]),
                        startPoint: CGPoint(x: cupCenter.x, y: rimY),
                        endPoint: CGPoint(x: cupCenter.x, y: baseY)
                    )
                )
                // Warm amber coffee band inside cup
                var brew = Path()
                let wave = CGFloat(sin(t * 3.8)) * 0.7 * u
                brew.move(to: CGPoint(x: leftTop + 1.1 * u, y: rimY + 3.6 * u + wave))
                brew.addQuadCurve(
                    to: CGPoint(x: rightTop - 1.1 * u, y: rimY + 3.6 * u - wave),
                    control: CGPoint(x: cupCenter.x, y: rimY + 4.8 * u)
                )
                brew.addLine(to: CGPoint(x: rightBot - 0.8 * u, y: baseY - 0.8 * u))
                brew.addLine(to: CGPoint(x: leftBot + 0.8 * u, y: baseY - 0.8 * u))
                brew.closeSubpath()
                cupCtx.fill(
                    brew,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.86, green: 0.58, blue: 0.30).opacity(0.88),
                            Color(red: 0.48, green: 0.27, blue: 0.14).opacity(0.92)
                        ]),
                        startPoint: CGPoint(x: cupCenter.x, y: rimY + 3 * u),
                        endPoint: CGPoint(x: cupCenter.x, y: baseY)
                    )
                )
                cupCtx.stroke(cup, with: .color(Color(red: 0.99, green: 0.96, blue: 0.92).opacity(0.90)), style: StrokeStyle(lineWidth: max(1.0, 1.45 * u), lineJoin: .round))

            case .attention:
                cupCtx.fill(
                    cup,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 1.0, green: 0.44, blue: 0.44).opacity(0.22),
                            Color(red: 0.46, green: 0.24, blue: 0.18).opacity(0.75)
                        ]),
                        startPoint: CGPoint(x: cupCenter.x, y: rimY),
                        endPoint: CGPoint(x: cupCenter.x, y: baseY)
                    )
                )
                cupCtx.stroke(cup, with: .color(Color(red: 1.0, green: 0.86, blue: 0.86).opacity(0.92)), style: StrokeStyle(lineWidth: max(1.0, 1.45 * u), lineJoin: .round))

            case .done:
                cupCtx.fill(
                    cup,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.98, green: 0.82, blue: 0.46).opacity(0.85),
                            Color(red: 0.56, green: 0.34, blue: 0.18).opacity(0.90)
                        ]),
                        startPoint: CGPoint(x: cupCenter.x, y: rimY + 1.5 * u),
                        endPoint: CGPoint(x: cupCenter.x, y: baseY)
                    )
                )
                cupCtx.stroke(cup, with: .color(Color(red: 1.0, green: 0.98, blue: 0.94).opacity(0.94)), style: StrokeStyle(lineWidth: max(1.0, 1.45 * u), lineJoin: .round))
            }

            // Crisp top rim coffee meniscus ellipse
            let rimRect = CGRect(x: leftTop + 0.6 * u, y: rimY + 0.1 * u, width: cupW - 1.2 * u, height: 2.5 * u)
            let cremaColor: Color = switch mood {
            case .idle: Color.white.opacity(0.14)
            case .working: Color(red: 0.94, green: 0.72, blue: 0.42).opacity(0.85)
            case .attention: Color(red: 1.0, green: 0.52, blue: 0.48).opacity(0.78)
            case .done: Color(red: 1.0, green: 0.86, blue: 0.50).opacity(0.95)
            }
            cupCtx.fill(Path(ellipseIn: rimRect), with: .color(cremaColor))

            // Ceramic C-handle on the right
            var handle = Path()
            handle.addArc(
                center: CGPoint(x: rightTop - 0.2 * u, y: cupCenter.y - 0.6 * u),
                radius: 3.8 * u,
                startAngle: .degrees(-72),
                endAngle: .degrees(72),
                clockwise: false
            )
            let handleOpacity = (mood == .idle) ? 0.44 : 0.88
            cupCtx.stroke(
                handle,
                with: .color(Color.white.opacity(handleOpacity)),
                style: StrokeStyle(lineWidth: max(0.95, 1.45 * u), lineCap: .round)
            )
        }

        // State-specific minimalist steam & accent cues above the rim
        switch mood {
        case .idle:
            // Resting cool coffee cup — zero steam for total serenity
            break

        case .working:
            // 3 silky rising pour-over steam curls
            for idx in 0..<3 {
                let offset = CGFloat(idx - 1) * 4.2 * u
                let phase = t * 2.5 + Double(idx) * 1.15
                let rise = CGFloat((t * 0.55 + Double(idx) * 0.33).truncatingRemainder(dividingBy: 1.0))
                let sx = cupCenter.x + offset
                let y0 = rimY - 1.8 * u - rise * 1.8 * u
                let y1 = y0 - (6.8 + CGFloat(idx == 1 ? 1.8 : 0)) * u
                var steam = Path()
                steam.move(to: CGPoint(x: sx, y: y0))
                steam.addCurve(
                    to: CGPoint(x: sx + CGFloat(sin(phase)) * 1.4 * u, y: y1),
                    control1: CGPoint(x: sx - 1.6 * u, y: y0 - 2.4 * u),
                    control2: CGPoint(x: sx + 1.6 * u, y: y0 - 4.8 * u)
                )
                let alpha = (0.38 + 0.36 * sin(phase)) * sin(Double(rise) * .pi)
                ctx.stroke(
                    steam,
                    with: .color(Color(red: 1.0, green: 0.95, blue: 0.88).opacity(max(0.18, alpha))),
                    style: StrokeStyle(lineWidth: max(0.85, 1.25 * u), lineCap: .round)
                )
            }

        case .attention:
            // Single brisk warning wisp + breathing coral-red dot perched cleanly at upper-right
            let phase = t * 3.8
            var wisp = Path()
            let sx = cupCenter.x - 1.2 * u
            wisp.move(to: CGPoint(x: sx, y: rimY - 2.0 * u))
            wisp.addCurve(
                to: CGPoint(x: sx + CGFloat(sin(phase)) * 1.3 * u, y: rimY - 8.8 * u),
                control1: CGPoint(x: sx - 1.5 * u, y: rimY - 4.4 * u),
                control2: CGPoint(x: sx + 1.5 * u, y: rimY - 6.6 * u)
            )
            ctx.stroke(
                wisp,
                with: .color(Color(red: 1.0, green: 0.72, blue: 0.70).opacity(0.68)),
                style: StrokeStyle(lineWidth: max(0.9, 1.25 * u), lineCap: .round)
            )

            let pulse = CGFloat(0.88 + 0.18 * sin(t * 5.2))
            let dotR = 2.6 * u * pulse
            let dotCenter = CGPoint(x: cupCenter.x + cupW * 0.42, y: rimY - 3.4 * u)
            ctx.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotR * 1.9, y: dotCenter.y - dotR * 1.9, width: dotR * 3.8, height: dotR * 3.8)),
                with: .color(Color(red: 1.0, green: 0.34, blue: 0.36).opacity(0.28))
            )
            ctx.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color(Color(red: 1.0, green: 0.36, blue: 0.38))
            )

        case .done:
            // Soft fragrant aroma + 2 delicate twinkling completion sparkles
            for idx in 0..<2 {
                let sx = cupCenter.x + CGFloat(idx == 0 ? -2.6 : 2.6) * u
                let phase = t * 2.2 + Double(idx) * 1.3
                var aroma = Path()
                aroma.move(to: CGPoint(x: sx, y: rimY - 1.8 * u))
                aroma.addCurve(
                    to: CGPoint(x: sx + CGFloat(sin(phase)) * 1.1 * u, y: rimY - 7.8 * u),
                    control1: CGPoint(x: sx - 1.2 * u, y: rimY - 4.0 * u),
                    control2: CGPoint(x: sx + 1.2 * u, y: rimY - 5.8 * u)
                )
                ctx.stroke(
                    aroma,
                    with: .color(Color(red: 1.0, green: 0.94, blue: 0.78).opacity(0.56)),
                    style: StrokeStyle(lineWidth: max(0.85, 1.15 * u), lineCap: .round)
                )
            }
            drawMiniStar(ctx: &ctx, center: CGPoint(x: cupCenter.x - 9.2 * u, y: rimY - 3.6 * u), radius: 2.5 * u, color: Color(red: 1.0, green: 0.88, blue: 0.50), t: t * 1.1)
            drawMiniStar(ctx: &ctx, center: CGPoint(x: cupCenter.x + 9.6 * u, y: rimY - 5.0 * u), radius: 2.3 * u, color: Color(red: 0.32, green: 0.90, blue: 0.62), t: t * 1.1 + 1.4)
        }
    }

    // MARK: - XiaoZhi Hidden Easter Egg Cameo (Strictly Inside Box!)

    private func drawXiaoZhiCameo(
        ctx: inout GraphicsContext,
        w: CGFloat,
        s: CGFloat,
        t: Double,
        mood: IslandMood,
        cameo: CameoState,
        pokeHop: CGFloat
    ) {
        guard let baseSprite = CompanionSpriteStore.xiaozhiSprites[mood] ?? CompanionSpriteStore.xiaozhiSprites[.done] else { return }
        let actions = CompanionSpriteStore.xiaozhiActions

        var sprite: NSImage = baseSprite
        var nextSprite: NSImage? = nil
        var blend: Double = 0
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = -pokeHop * s
        var scaleX: CGFloat = 1.0
        var scaleY: CGFloat = 1.0
        var tiltRad: Double = 0
        var flipX: CGFloat = 1.0

        if cameo.isHorizontalSprint, !actions.run.isEmpty {
            // Adorable in-wing horizontal sprint strictly INSIDE the left notch wing (never drops below!)
            let travelSpan = max(0, (w - s) * 0.68)
            let p = cameo.localProgress
            // Smooth glide from left -> right -> subtle pause
            let runFrac = min(1.0, p / 0.88)
            let ease = runFrac * runFrac * (3.0 - 2.0 * runFrac)
            offsetX = CGFloat(ease - 0.5) * travelSpan

            let stridePhase = t * 9.5
            let count = actions.run.count
            let idx = Int(floor(stridePhase)) % count
            let nextIdx = (idx + 1) % count
            let frac = stridePhase - floor(stridePhase)
            sprite = actions.run[idx]
            if frac > 0.62 {
                nextSprite = actions.run[nextIdx]
                blend = (frac - 0.62) / 0.38
            }
            let gait = CGFloat(pow(abs(sin(stridePhase * 0.5 * .pi)), 1.25))
            offsetY -= gait * s * 0.06
            scaleX = 1.0 + (1.0 - gait) * 0.04 - gait * 0.025
            scaleY = 1.0 - (1.0 - gait) * 0.035 + gait * 0.035
            tiltRad = 0.045
            flipX = 1.0
        } else if cameo.isClickSummoned && pokeNonce > 1 && (pokeNonce % 2 == 0) && !actions.dance.isEmpty {
            // Alternate between matching mood pose and joyful dance frames on repeated clicks!
            let idx = (abs(pokeNonce) / 2) % actions.dance.count
            sprite = actions.dance[idx]
            let bounce = CGFloat(abs(sin(t * 4.2)))
            offsetY -= bounce * s * 0.024
            scaleX = 1.0 + (1.0 - bounce) * 0.022
            scaleY = 1.0 - (1.0 - bounce) * 0.020
            tiltRad = sin(t * 2.2) * 0.035
        } else {
            // Calm, authentic matching mood pose (sleeping / laptop / lightbulb thinking / coffee peace sign)
            switch mood {
            case .idle:
                let breath = CGFloat(sin(t * 1.9))
                offsetY += breath * s * 0.012
                scaleX = 1.0 + breath * 0.016
                scaleY = 1.0 - breath * 0.015
            case .working:
                let tap = CGFloat(abs(sin(t * 5.2)))
                offsetY -= tap * s * 0.014
                tiltRad = sin(t * 2.6) * 0.020
            case .attention:
                let nod = CGFloat(abs(sin(t * 3.2)))
                offsetY -= nod * s * 0.028
                tiltRad = sin(t * 3.2) * 0.030
            case .done:
                let bounce = CGFloat(abs(sin(t * 3.8)))
                offsetY -= bounce * s * 0.022
                tiltRad = sin(t * 1.9) * 0.030
            }
        }

        let cx = w * 0.5 + offsetX
        let cy = s * 0.54 + offsetY
        let drawSide = s * (isCompactStage ? 1.06 : 1.04)

        CompanionSpriteStore.drawFluidSprite(
            ctx: &ctx,
            sprite: sprite,
            nextSprite: nextSprite,
            blend: blend,
            center: CGPoint(x: cx, y: cy),
            drawSide: drawSide,
            scaleX: scaleX,
            scaleY: scaleY,
            tiltRad: tiltRad,
            flipX: flipX
        )
    }

    private func drawMiniStar(ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color, t: Double) {
        let twinkle = CGFloat(0.65 + 0.35 * sin(t * 4.2))
        let r = radius * twinkle
        let inner = r * 0.28
        var star = Path()
        star.move(to: CGPoint(x: center.x, y: center.y - r))
        star.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y), control: CGPoint(x: center.x + inner, y: center.y - inner))
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r), control: CGPoint(x: center.x + inner, y: center.y + inner))
        star.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y), control: CGPoint(x: center.x - inner, y: center.y + inner))
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r), control: CGPoint(x: center.x - inner, y: center.y - inner))
        star.closeSubpath()
        ctx.fill(star, with: .color(color.opacity(0.90)))
    }
}
