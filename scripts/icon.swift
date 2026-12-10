// Draws Reach's app icon and writes Resources/AppIcon.icns.
//   swift scripts/icon.swift
// Also refreshes docs/icon.png, the copy the README shows.
// The mark is a pointer on a long line back to a dot: your pointer, over on another Mac.
// Sources/Reach/Mark.swift draws the same mark for the menu bar.
import AppKit

/// The mark in a unit square, y up.
enum Mark {
    static let dot = (center: CGPoint(x: 0.19, y: 0.21), radius: CGFloat(0.09))
    static let lineWidth: CGFloat = 0.075

    /// The pointer's tail, carried on in the same direction and width until it bends
    /// back to the dot.
    static var line: CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0.659, y: 0.592))
        path.addLine(to: CGPoint(x: 0.728, y: 0.43))
        path.addCurve(to: CGPoint(x: 0.19, y: 0.21), control1: CGPoint(x: 0.83, y: 0.2), control2: CGPoint(x: 0.52, y: 0.1))
        return path
    }

    static var pointer: CGPath {
        // The head of the classic arrow, tip first, in a 13 × 17 box with y down.
        let outline: [(CGFloat, CGFloat)] = [(0, 0), (0, 17), (4.6, 13), (7.2, 12), (13, 12)]
        let tip = CGPoint(x: 0.5, y: 0.93), scale: CGFloat = 0.027
        let path = CGMutablePath()
        path.addLines(between: outline.map { CGPoint(x: tip.x + $0.0 * scale, y: tip.y - $0.1 * scale) })
        path.closeSubpath()
        return path
    }

    static func draw(in context: CGContext, box: CGRect, color: CGColor) {
        context.saveGState()
        context.translateBy(x: box.minX, y: box.minY)
        context.scaleBy(x: box.width, y: box.height)
        context.setFillColor(color)
        context.setStrokeColor(color)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.fillEllipse(in: CGRect(x: dot.center.x - dot.radius, y: dot.center.y - dot.radius,
                                       width: dot.radius * 2, height: dot.radius * 2))
        context.setLineWidth(lineWidth)
        context.addPath(line)
        context.strokePath()
        // Stroked as well as filled, which rounds the arrow's corners.
        context.setLineWidth(0.03)
        context.addPath(pointer)
        context.drawPath(using: .fillStroke)
        context.restoreGState()
    }
}

func bitmap(_ pixels: Int, _ draw: (CGContext) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    draw(graphics.cgContext)
    return rep.representation(using: .png, properties: [:])!
}

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Apple's shape for a Mac app icon: an 824-point rounded square on a 1024 canvas,
/// with a soft shadow under it.
func appIcon(_ pixels: Int) -> Data {
    bitmap(pixels) { context in
        let unit = CGFloat(pixels) / 1024
        context.scaleBy(x: unit, y: unit)
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 24 * unit, color: color(0x000000, alpha: 0.3))
        context.addPath(shape)
        context.setFillColor(color(0x0B5BD3))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(shape)
        context.clip()
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [color(0x4AA8FF), color(0x0B4FCB)] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: tile.midX, y: tile.maxY),
                                   end: CGPoint(x: tile.midX, y: tile.minY), options: [])
        context.restoreGState()

        // One layer, so the shadow falls from the mark as a whole and not from each piece.
        context.setShadow(offset: CGSize(width: 0, height: -6 * unit), blur: 16 * unit, color: color(0x062F80, alpha: 0.35))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        Mark.draw(in: context, box: tile.insetBy(dx: 112, dy: 112).offsetBy(dx: 8, dy: -18), color: color(0xFFFFFF))
        context.endTransparencyLayer()
    }
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let files = FileManager.default
let iconset = files.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? files.removeItem(at: iconset)
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try appIcon(points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try appIcon(points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }

try appIcon(256).write(to: root.appendingPathComponent("docs/icon.png"))
