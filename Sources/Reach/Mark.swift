import AppKit

/// Reach's mark, for the menu bar: a pointer on a long line back to a dot. Your
/// pointer, over on another Mac. scripts/icon.swift draws the same shape for the app
/// icon; change one and the other should follow.
enum Mark {
    /// Hollow while waiting, solid while someone is in control.
    static func image(solid: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // Drawn in a unit square, y up.
            context.scaleBy(x: rect.width, y: rect.height)
            context.setLineJoin(.round)

            // The pointer's tail, carried on until it bends back to the dot.
            context.setLineWidth(0.085)
            context.move(to: CGPoint(x: 0.659, y: 0.592))
            context.addLine(to: CGPoint(x: 0.728, y: 0.43))
            context.addCurve(to: CGPoint(x: 0.2, y: 0.2), control1: CGPoint(x: 0.83, y: 0.19), control2: CGPoint(x: 0.52, y: 0.09))
            context.strokePath()
            context.fillEllipse(in: CGRect(x: 0.09, y: 0.09, width: 0.22, height: 0.22))

            // The head of the classic arrow, tip first, in a 13 × 17 box with y down.
            let outline: [(CGFloat, CGFloat)] = [(0, 0), (0, 17), (4.6, 13), (7.2, 12), (13, 12)]
            let tip = CGPoint(x: 0.5, y: 0.95), scale: CGFloat = 0.028
            context.addLines(between: outline.map { CGPoint(x: tip.x + $0.0 * scale, y: tip.y - $0.1 * scale) })
            context.closePath()
            context.setLineWidth(solid ? 0.04 : 0.075)
            context.drawPath(using: solid ? .fillStroke : .stroke)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Reach"
        return image
    }
}
