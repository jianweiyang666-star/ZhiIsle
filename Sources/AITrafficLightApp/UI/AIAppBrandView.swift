import AITrafficLightCore
import SwiftUI

/// Single source of truth for each AI platform's official company brand colors and mini vector logo mark.
enum AIAppBrandStyle {
    /// Primary official company logo color (used for swatches, borders, and accents).
    static func primaryColor(for app: AIApp) -> Color {
        switch app {
        case .antigravity: return Color(red: 0.26, green: 0.52, blue: 0.96) // Google Blue #4285F4
        case .codex:       return Color(red: 0.06, green: 0.64, blue: 0.50) // OpenAI Emerald #10A37F
        case .claude:      return Color(red: 0.85, green: 0.47, blue: 0.34) // Anthropic Terracotta #D97757
        case .workBuddy:   return Color(red: 0.00, green: 0.64, blue: 1.00) // Tencent Tech Cyan-Blue #00A4FF
        case .cursor:      return Color(red: 0.89, green: 0.91, blue: 0.94) // Cursor Monochrome Silver-White #E2E8F0
        case .qwenWork:    return Color(red: 0.38, green: 0.36, blue: 0.93) // Alibaba Tongyi Qwen Indigo-Violet #615CED
        case .openCode:    return Color(red: 0.92, green: 0.70, blue: 0.03) // Terminal Amber-Gold #EAB308
        case .cline:       return Color(red: 0.96, green: 0.25, blue: 0.56) // Cline / Roo Rose-Magenta #F43F8E
        }
    }

    /// High-legibility text / badge foreground tint calibrated for dark frosted glass.
    static func badgeTextColor(for app: AIApp) -> Color {
        switch app {
        case .antigravity: return Color(red: 0.42, green: 0.66, blue: 1.00) // #6CA8FF
        case .codex:       return Color(red: 0.15, green: 0.86, blue: 0.62) // #26DC9F
        case .claude:      return Color(red: 0.96, green: 0.59, blue: 0.45) // #F49774
        case .workBuddy:   return Color(red: 0.28, green: 0.81, blue: 1.00) // #48CEFF
        case .cursor:      return Color(red: 0.95, green: 0.96, blue: 0.98) // #F1F5F9
        case .qwenWork:    return Color(red: 0.63, green: 0.60, blue: 1.00) // #A198FF
        case .openCode:    return Color(red: 0.99, green: 0.83, blue: 0.30) // #FCD34D
        case .cline:       return Color(red: 1.00, green: 0.48, blue: 0.72) // #FF7AB8
        }
    }

    /// Official brand gradient used for stacked usage bar segments and breakdown progress bars.
    /// Google Gemini uses the unmistakable Google 4-color spectrum (Blue -> Green -> Yellow -> Red)
    /// matching both the Gemini sparkle and Antigravity icon, keeping high boundary contrast next to OpenAI Emerald.
    static func barGradient(for app: AIApp) -> LinearGradient {
        switch app {
        case .antigravity:
            return LinearGradient(
                stops: [
                    .init(color: Color(red: 0.26, green: 0.52, blue: 0.96), location: 0.00), // #4285F4 Google Blue
                    .init(color: Color(red: 0.20, green: 0.66, blue: 0.33), location: 0.42), // #34A853 Google Green
                    .init(color: Color(red: 0.98, green: 0.74, blue: 0.02), location: 0.74), // #FBBC04 Google Yellow
                    .init(color: Color(red: 0.92, green: 0.26, blue: 0.21), location: 1.00)  // #EA4335 Google Red
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .codex:
            return LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.64, blue: 0.50), // #10A37F OpenAI Emerald
                    Color(red: 0.13, green: 0.83, blue: 0.62)  // #22D39E
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .claude:
            return LinearGradient(
                colors: [
                    Color(red: 0.85, green: 0.47, blue: 0.34), // #D97757 Anthropic Terracotta
                    Color(red: 0.95, green: 0.57, blue: 0.44)  // #F2926F
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .workBuddy:
            return LinearGradient(
                colors: [
                    Color(red: 0.00, green: 0.58, blue: 1.00), // #0095FF Tencent Tech Blue
                    Color(red: 0.20, green: 0.80, blue: 1.00)  // #34CCFF
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .cursor:
            return LinearGradient(
                colors: [
                    Color(red: 0.75, green: 0.80, blue: 0.86), // #BFCBD9
                    Color(red: 0.97, green: 0.98, blue: 0.99)  // #F8FAFC
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .qwenWork:
            return LinearGradient(
                colors: [
                    Color(red: 0.38, green: 0.36, blue: 0.93), // #615CED Qwen Indigo
                    Color(red: 0.59, green: 0.52, blue: 1.00)  // #9685FF
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .openCode:
            return LinearGradient(
                colors: [
                    Color(red: 0.92, green: 0.70, blue: 0.03), // #EAB308 Amber Gold
                    Color(red: 0.99, green: 0.88, blue: 0.28)  // #FDE047
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .cline:
            return LinearGradient(
                colors: [
                    Color(red: 0.93, green: 0.28, blue: 0.60), // #EC4899 Rose Magenta
                    Color(red: 0.98, green: 0.44, blue: 0.71)  // #FB71B5
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    /// Subtle badge background tint matching the company brand.
    static func badgeBackground(for app: AIApp) -> Color {
        switch app {
        case .cursor:
            return Color.white.opacity(0.15)
        default:
            return primaryColor(for: app).opacity(0.22)
        }
    }

    static func badgeBorder(for app: AIApp) -> Color {
        switch app {
        case .cursor:
            return Color.white.opacity(0.28)
        default:
            return badgeTextColor(for: app).opacity(0.36)
        }
    }
}

/// Crisp custom vector mini brand logo mark for each monitored AI platform.
struct AIAppLogoMark: View {
    let app: AIApp
    var size: CGFloat = 12
    var muted: Bool = false

    var body: some View {
        Canvas { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let cx = canvasSize.width * 0.5
            let cy = canvasSize.height * 0.5

            switch app {
            case .antigravity:
                // Google Gemini 4-point concave sparkle with Google 4-color gradient
                let r = s * 0.47
                var star = Path()
                star.move(to: CGPoint(x: cx, y: cy - r))
                star.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + r * 0.16, y: cy - r * 0.16))
                star.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + r * 0.16, y: cy + r * 0.16))
                star.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - r * 0.16, y: cy + r * 0.16))
                star.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - r * 0.16, y: cy - r * 0.16))
                star.closeSubpath()
                ctx.fill(
                    star,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.26, green: 0.52, blue: 0.96),
                            Color(red: 0.20, green: 0.66, blue: 0.33),
                            Color(red: 0.98, green: 0.74, blue: 0.02),
                            Color(red: 0.92, green: 0.26, blue: 0.21)
                        ]),
                        startPoint: CGPoint(x: cx - r, y: cy + r * 0.5),
                        endPoint: CGPoint(x: cx + r, y: cy - r * 0.5)
                    )
                )

            case .codex:
                // OpenAI 6-petal interlocking blossom in OpenAI signature emerald
                let scale = s / 16.0
                let strokeW = max(1.0, 1.38 * scale)
                let col = Color(red: 0.12, green: 0.82, blue: 0.60)
                ctx.drawLayer { layer in
                    layer.translateBy(x: cx, y: cy)
                    for i in 0..<6 {
                        let ang = Double(i) * (.pi / 3.0)
                        layer.drawLayer { pLayer in
                            pLayer.rotate(by: .radians(ang))
                            var loop = Path()
                            loop.move(to: CGPoint(x: -1.3 * scale, y: -1.9 * scale))
                            loop.addLine(to: CGPoint(x: 2.1 * scale, y: -1.9 * scale))
                            loop.addArc(
                                center: CGPoint(x: 2.1 * scale, y: -4.4 * scale),
                                radius: 2.55 * scale,
                                startAngle: .degrees(90),
                                endAngle: .degrees(-120),
                                clockwise: true
                            )
                            loop.addLine(to: CGPoint(x: -1.3 * scale, y: -1.9 * scale))
                            pLayer.stroke(
                                loop,
                                with: .color(col),
                                style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round)
                            )
                        }
                    }
                }

            case .claude:
                // Anthropic Claude 8-ray starburst in signature terracotta
                let col = Color(red: 0.93, green: 0.54, blue: 0.40)
                let innerR = s * 0.13
                let outerR = s * 0.46
                let strokeW = max(1.15, s * 0.135)
                for i in 0..<8 {
                    let ang = Double(i) * (.pi / 4.0) + (.pi / 8.0)
                    let rEnd = (i % 2 == 0) ? outerR : outerR * 0.84
                    var ray = Path()
                    ray.move(to: CGPoint(x: cx + CGFloat(cos(ang)) * innerR, y: cy + CGFloat(sin(ang)) * innerR))
                    ray.addLine(to: CGPoint(x: cx + CGFloat(cos(ang)) * rEnd, y: cy + CGFloat(sin(ang)) * rEnd))
                    ctx.stroke(ray, with: .color(col), style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
                }
                let coreR = s * 0.14
                ctx.fill(Path(ellipseIn: CGRect(x: cx - coreR, y: cy - coreR, width: coreR * 2, height: coreR * 2)), with: .color(col))

            case .qwenWork:
                // Alibaba Tongyi Qwen faceted indigo-purple 4-point star
                let r = s * 0.47
                let inner = r * 0.36
                var poly = Path()
                for i in 0..<8 {
                    let ang = Double(i) * (.pi / 4.0) - (.pi / 2.0)
                    let rad = (i % 2 == 0) ? r : inner
                    let pt = CGPoint(x: cx + CGFloat(cos(ang)) * rad, y: cy + CGFloat(sin(ang)) * rad)
                    if i == 0 { poly.move(to: pt) } else { poly.addLine(to: pt) }
                }
                poly.closeSubpath()
                ctx.fill(
                    poly,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.45, green: 0.41, blue: 0.98),
                            Color(red: 0.67, green: 0.58, blue: 1.00)
                        ]),
                        startPoint: CGPoint(x: cx - r, y: cy - r),
                        endPoint: CGPoint(x: cx + r, y: cy + r)
                    )
                )
                let holeR = s * 0.13
                ctx.fill(
                    Path(ellipseIn: CGRect(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2)),
                    with: .color(Color.white.opacity(0.92))
                )

            case .workBuddy:
                // Tencent WorkBuddy cat-eared rounded visor bot in Tencent tech cyan-blue
                let bgRect = CGRect(x: cx - s * 0.42, y: cy - s * 0.30, width: s * 0.84, height: s * 0.68)
                var shape = Path()
                // Left ear
                shape.move(to: CGPoint(x: cx - s * 0.36, y: cy - s * 0.22))
                shape.addLine(to: CGPoint(x: cx - s * 0.32, y: cy - s * 0.46))
                shape.addLine(to: CGPoint(x: cx - s * 0.12, y: cy - s * 0.30))
                // Right ear
                shape.move(to: CGPoint(x: cx + s * 0.36, y: cy - s * 0.22))
                shape.addLine(to: CGPoint(x: cx + s * 0.32, y: cy - s * 0.46))
                shape.addLine(to: CGPoint(x: cx + s * 0.12, y: cy - s * 0.30))
                shape.addRoundedRect(in: bgRect, cornerSize: CGSize(width: s * 0.24, height: s * 0.24))
                ctx.fill(
                    shape,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.00, green: 0.58, blue: 1.00),
                            Color(red: 0.22, green: 0.82, blue: 1.00)
                        ]),
                        startPoint: CGPoint(x: cx - s * 0.4, y: cy - s * 0.4),
                        endPoint: CGPoint(x: cx + s * 0.4, y: cy + s * 0.4)
                    )
                )
                // Two pill eyes
                let eyeW = max(1.3, s * 0.13)
                let eyeH = max(2.2, s * 0.24)
                let eyeY = cy - eyeH * 0.35
                ctx.fill(Path(roundedRect: CGRect(x: cx - s * 0.18 - eyeW * 0.5, y: eyeY, width: eyeW, height: eyeH), cornerRadius: eyeW * 0.5), with: .color(.white))
                ctx.fill(Path(roundedRect: CGRect(x: cx + s * 0.18 - eyeW * 0.5, y: eyeY, width: eyeW, height: eyeH), cornerRadius: eyeW * 0.5), with: .color(.white))

            case .cursor:
                // Cursor iconic monochrome 3D isometric cube
                let r = s * 0.46
                let dx = r * 0.866
                let dy = r * 0.5
                let top = CGPoint(x: cx, y: cy - r)
                let tr  = CGPoint(x: cx + dx, y: cy - dy)
                let br  = CGPoint(x: cx + dx, y: cy + dy)
                let bot = CGPoint(x: cx, y: cy + r)
                let bl  = CGPoint(x: cx - dx, y: cy + dy)
                let tl  = CGPoint(x: cx - dx, y: cy - dy)
                let mid = CGPoint(x: cx, y: cy)

                var topFace = Path()
                topFace.move(to: top); topFace.addLine(to: tr); topFace.addLine(to: mid); topFace.addLine(to: tl); topFace.closeSubpath()
                ctx.fill(topFace, with: .color(Color.white.opacity(0.96)))

                var rightFace = Path()
                rightFace.move(to: mid); rightFace.addLine(to: tr); rightFace.addLine(to: br); rightFace.addLine(to: bot); rightFace.closeSubpath()
                ctx.fill(rightFace, with: .color(Color(red: 0.78, green: 0.82, blue: 0.88)))

                var leftFace = Path()
                leftFace.move(to: mid); leftFace.addLine(to: tl); leftFace.addLine(to: bl); leftFace.addLine(to: bot); leftFace.closeSubpath()
                ctx.fill(leftFace, with: .color(Color(red: 0.46, green: 0.51, blue: 0.60)))

            case .openCode:
                // OpenCode sleek terminal frame with >_ glyph in amber gold
                let col = Color(red: 0.98, green: 0.80, blue: 0.22)
                let frameRect = CGRect(x: cx - s * 0.43, y: cy - s * 0.37, width: s * 0.86, height: s * 0.74)
                let framePath = Path(roundedRect: frameRect, cornerRadius: s * 0.18)
                ctx.fill(framePath, with: .color(col.opacity(0.20)))
                ctx.stroke(framePath, with: .color(col), style: StrokeStyle(lineWidth: max(1.0, s * 0.10)))

                var prompt = Path()
                prompt.move(to: CGPoint(x: cx - s * 0.22, y: cy - s * 0.14))
                prompt.addLine(to: CGPoint(x: cx - s * 0.04, y: cy))
                prompt.addLine(to: CGPoint(x: cx - s * 0.22, y: cy + s * 0.14))
                prompt.move(to: CGPoint(x: cx + s * 0.03, y: cy + s * 0.14))
                prompt.addLine(to: CGPoint(x: cx + s * 0.24, y: cy + s * 0.14))
                ctx.stroke(prompt, with: .color(col), style: StrokeStyle(lineWidth: max(1.1, s * 0.115), lineCap: .round, lineJoin: .round))

            case .cline:
                // Cline / Roo Code rounded bot head in rose-magenta
                let col = Color(red: 0.97, green: 0.35, blue: 0.63)
                var ant = Path()
                ant.move(to: CGPoint(x: cx, y: cy - s * 0.26))
                ant.addLine(to: CGPoint(x: cx, y: cy - s * 0.44))
                ctx.stroke(ant, with: .color(col), style: StrokeStyle(lineWidth: max(1.0, s * 0.10), lineCap: .round))

                let headRect = CGRect(x: cx - s * 0.42, y: cy - s * 0.26, width: s * 0.84, height: s * 0.64)
                ctx.fill(Path(roundedRect: headRect, cornerRadius: s * 0.22), with: .color(col))

                let eyeR = max(1.0, s * 0.105)
                let eyeY = cy + s * 0.04
                ctx.fill(Path(ellipseIn: CGRect(x: cx - s * 0.17 - eyeR, y: eyeY - eyeR, width: eyeR * 2, height: eyeR * 2)), with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(x: cx + s * 0.17 - eyeR, y: eyeY - eyeR, width: eyeR * 2, height: eyeR * 2)), with: .color(.white))
            }
        }
        .frame(width: size, height: size)
        .opacity(muted ? 0.34 : 1.0)
        .accessibilityHidden(true)
    }
}
