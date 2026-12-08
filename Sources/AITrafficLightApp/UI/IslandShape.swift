import SwiftUI

/// Authentic macOS Dynamic Island shape:
/// - When `fusedToTop` is true (Notch / Top-fused island), top corners flare outward with smooth concave
///   fillets so the black obsidian surface melts seamlessly into the top screen edge / physical notch,
///   while the bottom corners use generous continuous rounding.
/// - When `fusedToTop` is false (Free floating pill), renders a sleek continuous rounded pill / card.
struct NotchIslandShape: Shape {
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var fusedToTop: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topEarRadius, bottomCornerRadius) }
        set {
            topEarRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        if !fusedToTop {
            let r = min(bottomCornerRadius, min(rect.width, rect.height) * 0.5)
            return Path(roundedRect: rect, cornerRadius: r, style: .continuous)
        }

        let ear = min(topEarRadius, rect.width * 0.16, rect.height * 0.45)
        let br = min(bottomCornerRadius, (rect.width - ear * 2) * 0.48, max(0, rect.height - ear))

        var p = Path()
        // Top-left outward concave ear starting at top-left edge
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
            control: CGPoint(x: rect.minX + ear, y: rect.minY)
        )
        // Left vertical edge down to bottom-left corner
        p.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - br))
        // Bottom-left rounded corner
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + ear, y: rect.maxY)
        )
        // Bottom horizontal edge
        p.addLine(to: CGPoint(x: rect.maxX - ear - br, y: rect.maxY))
        // Bottom-right rounded corner
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - ear, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - ear, y: rect.maxY)
        )
        // Right vertical edge up to top-right concave ear
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        // Top-right outward concave ear
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - ear, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}
