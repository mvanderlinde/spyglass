// Draws the app icon. Run from the repo root: swift Tools/MakeIcon.swift <output.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024.0
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
    data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!
let center = CGPoint(x: size / 2, y: size / 2)

func color(_ hex: Int, _ alpha: Double = 1) -> CGColor {
    CGColor(
        srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
        blue: Double(hex & 255) / 255, alpha: alpha
    )
}

func gradient(_ stops: [(Double, CGColor)]) -> CGGradient {
    CGGradient(
        colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) }
    )!
}

func circle(_ radius: Double) -> CGRect {
    CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
}

func clipped(to path: CGPath, evenOdd: Bool = false, _ draw: () -> Void) {
    context.saveGState()
    context.addPath(path)
    context.clip(using: evenOdd ? .evenOdd : .winding)
    draw()
    context.restoreGState()
}

func ring(_ outer: Double, _ inner: Double) -> CGPath {
    let path = CGMutablePath()
    path.addEllipse(in: circle(outer))
    path.addEllipse(in: circle(inner))
    return path
}

func radial(_ stops: [(Double, CGColor)], at point: CGPoint, radius: Double) {
    context.drawRadialGradient(
        gradient(stops), startCenter: point, startRadius: 0, endCenter: point, endRadius: radius,
        options: [.drawsAfterEndLocation]
    )
}

func brass(_ outer: Double, _ inner: Double, flipped: Bool = false) {
    clipped(to: ring(outer, inner), evenOdd: true) {
        let light = color(0xFFF0C2), mid = color(0xD9A250), dark = color(0x7A4A1C)
        CGContextDrawConicGradient(
            context, gradient([
                (0, mid), (0.12, light), (0.27, mid), (0.45, dark),
                (0.62, mid), (0.70, color(0xF0C77A)), (0.85, dark), (1, mid),
            ]),
            center, (flipped ? 1.25 : 0.25) * .pi
        )
    }
}

// Background
radial(
    [(0, color(0x12808F)), (0.55, color(0x0A3F52)), (1, color(0x041522))],
    at: CGPoint(x: size * 0.42, y: size * 0.66), radius: size * 0.82
)

// Barrel, with the bevel reversed on the inner step so it reads as depth
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -26), blur: 70, color: color(0x000000, 0.6))
context.setFillColor(color(0x5C3614))
context.fillEllipse(in: circle(392))
context.restoreGState()
brass(392, 330)
brass(330, 306, flipped: true)
context.setStrokeColor(color(0xFFF6DA, 0.55))
context.setLineWidth(4)
context.strokeEllipse(in: circle(389))

// Glass
let glass = CGPath(ellipseIn: circle(306), transform: nil)
clipped(to: glass) {
    radial([(0, color(0x0E4E60)), (1, color(0x03121C))], at: center, radius: 306)

    // Iris: each blade is a half-plane edge tangent to the opening
    let blades = 7, opening = 118.0, reach = 300.0
    for index in 0 ..< blades {
        let angle = Double(index) / Double(blades) * 2 * .pi + 0.3
        let next = angle + 2 * .pi / Double(blades)
        func point(_ radius: Double, _ angle: Double) -> CGPoint {
            CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
        let blade = CGMutablePath()
        blade.move(to: point(opening, angle))
        blade.addLine(to: point(opening, next))
        blade.addLine(to: point(reach, next + 0.95))
        blade.addArc(
            center: center, radius: reach, startAngle: next + 0.95, endAngle: angle + 0.95,
            clockwise: true
        )
        blade.closeSubpath()
        let light = 0.5 + 0.5 * cos(angle - 2.0)
        clipped(to: blade) {
            context.drawLinearGradient(
                gradient([
                    (0, color(0x2C8FA0, 0.45 + 0.4 * light)), (1, color(0x072B3A, 0.95)),
                ]),
                start: point(opening, angle), end: point(reach, angle + 0.8),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        context.addPath(blade)
        context.setStrokeColor(color(0x9BE8F0, 0.35))
        context.setLineWidth(3)
        context.strokePath()
    }

    // Light through the opening
    context.setBlendMode(.screen)
    radial(
        [(0, color(0xE8FFFF)), (0.22, color(0x5FE3EC)), (0.55, color(0x1B8A9B, 0.45)), (1, color(0x000000, 0))],
        at: center, radius: 215
    )
    context.setBlendMode(.normal)

    // Edge shade, then a soft reflection across the top
    radial([(0, color(0x000000, 0)), (0.78, color(0x000000, 0)), (1, color(0x000A12, 0.8))], at: center, radius: 306)
    let shine = CGMutablePath()
    shine.addEllipse(in: circle(286))
    shine.addEllipse(in: circle(330).offsetBy(dx: 52, dy: -118))
    clipped(to: CGPath(ellipseIn: circle(286), transform: nil)) {
        clipped(to: shine, evenOdd: true) {
            context.drawLinearGradient(
                gradient([(0, color(0xFFFFFF, 0.55)), (1, color(0xFFFFFF, 0.02))]),
                start: CGPoint(x: 330, y: 780), end: CGPoint(x: 560, y: 560), options: []
            )
        }
    }
}

let output = URL(filePath: CommandLine.arguments.dropFirst().first ?? "AppIcon.png")
let destination = CGImageDestinationCreateWithURL(
    output as CFURL, UTType.png.identifier as CFString, 1, nil
)!
CGImageDestinationAddImage(destination, context.makeImage()!, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("Couldn't write \(output.path())") }
