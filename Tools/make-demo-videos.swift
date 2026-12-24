// Draws the demo cameras' videos. Nothing in them is real footage.
//
//   swiftc -swift-version 5 -O Tools/make-demo-videos.swift -o /tmp/make-demo && /tmp/make-demo Spyglass/Demo
//
// Everything moves in cycles that divide evenly into the video, so that it loops without a jump.
// Add `still` and a time to save one picture of each scene instead.
import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let width = 1280.0, height = 720.0, length = 30.0, rate = 20.0, soundRate = 16000.0

// CGContext has its own width and height.
let frameWidth = width, frameHeight = height

// MARK: - Drawing helpers

func rgb(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(
        srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
        blue: Double(hex & 255) / 255, alpha: alpha
    )
}

func wave(_ t: Double, _ cycles: Double, _ phase: Double = 0) -> Double {
    sin(2 * .pi * (t / length * cycles + phase))
}

func smooth(_ x: Double) -> Double { let x = min(max(x, 0), 1); return x * x * (3 - 2 * x) }

/// Repeatable randomness, so every run draws the same thing.
struct Dice {
    var seed: UInt64
    mutating func roll(_ range: ClosedRange<Double> = 0 ... 1) -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return range.lowerBound + Double(seed >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
    }
}

extension CGContext {
    func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: CGColor, _ radius: Double = 0) {
        setFillColor(color)
        let r = min(radius, w / 2, h / 2)
        addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
        fillPath()
    }
    func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ color: CGColor) {
        setFillColor(color)
        fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry))
    }
    func shape(_ color: CGColor, _ points: [(Double, Double)]) {
        setFillColor(color)
        addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        closePath()
        fillPath()
    }
    func line(_ color: CGColor, _ w: Double, _ points: [(Double, Double)]) {
        setStrokeColor(color); setLineWidth(w); setLineCap(.round); setLineJoin(.round)
        addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        strokePath()
    }
    func curve(_ color: CGColor, _ w: Double, _ a: (Double, Double), _ c: (Double, Double), _ b: (Double, Double)) {
        setStrokeColor(color); setLineWidth(w); setLineCap(.round)
        move(to: CGPoint(x: a.0, y: a.1))
        addQuadCurve(to: CGPoint(x: b.0, y: b.1), control: CGPoint(x: c.0, y: c.1))
        strokePath()
    }
    /// Top to bottom, within a rectangle.
    func fade(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ colors: [CGColor]) {
        saveGState()
        clip(to: CGRect(x: x, y: y, width: w, height: h))
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
        drawLinearGradient(gradient, start: CGPoint(x: 0, y: y), end: CGPoint(x: 0, y: y + h), options: [])
        restoreGState()
    }
    func glow(_ x: Double, _ y: Double, _ r: Double, _ inner: CGColor, _ outer: CGColor) {
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [inner, outer] as CFArray, locations: nil)!
        let c = CGPoint(x: x, y: y)
        drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
    }
    func at(_ x: Double, _ y: Double, scale: Double = 1, flip: Bool = false, turn: Double = 0, _ draw: () -> Void) {
        saveGState()
        translateBy(x: x, y: y); rotate(by: turn); scaleBy(x: flip ? -scale : scale, y: scale)
        draw()
        restoreGState()
    }
    func hills(_ color: CGColor, _ base: Double, _ size: Double, _ cycles: Double, _ phase: Double) {
        var points: [(Double, Double)] = [(0, frameHeight)]
        for x in stride(from: 0.0, through: frameWidth, by: 8) {
            let across = x / frameWidth * cycles
            let bump = sin(across * 2 * .pi + phase) + 0.4 * sin(across * 5.3 * .pi + phase * 2)
            points.append((x, base - size * bump))
        }
        shape(color, points + [(frameWidth, frameHeight)])
    }
    func cloud(_ x: Double, _ y: Double, _ s: Double, _ color: CGColor) {
        at(x, y, scale: s) {
            rect(-70, -4, 140, 30, color, 15)
            oval(-28, -8, 30, 28, color); oval(14, -18, 38, 36, color); oval(46, 2, 22, 20, color)
        }
    }
    func tree(_ x: Double, _ y: Double, _ s: Double, _ sway: Double, _ dark: UInt32, _ light: UInt32) {
        oval(x, y, 70 * s, 12 * s, rgb(0x000000, 0.18))
        at(x, y, scale: s) {
            shape(rgb(0x5B4636), [(-11, 0), (-7, -120), (7, -120), (12, 0)])
            at(0, -100, turn: sway) {
                for (dx, dy, r) in [(-46.0, -30.0, 48.0), (44, -34, 50), (0, -20, 52), (-26, -88, 50), (28, -92, 48), (0, -126, 42)] {
                    oval(dx, dy, r, r * 0.95, rgb(dark))
                }
                for (dx, dy, r) in [(-34.0, -50.0, 30.0), (30, -58, 30), (-10, -108, 30), (20, -122, 22), (-4, -38, 26)] {
                    oval(dx - 6, dy - 6, r, r * 0.9, rgb(light))
                }
            }
        }
    }
    func bush(_ x: Double, _ y: Double, _ s: Double, _ dark: UInt32, _ light: UInt32) {
        at(x, y, scale: s) {
            oval(0, 2, 74, 10, rgb(0, 0.15))
            oval(-36, -20, 34, 28, rgb(dark)); oval(34, -20, 36, 28, rgb(dark)); oval(0, -32, 42, 36, rgb(dark))
            oval(-12, -42, 24, 18, rgb(light)); oval(30, -30, 18, 13, rgb(light)); oval(-42, -28, 15, 11, rgb(light))
        }
    }
    func car(_ x: Double, _ y: Double, _ s: Double, _ body: UInt32, _ dark: UInt32, roll: Double, flip: Bool = false) {
        at(x, y, scale: s, flip: flip) {
            oval(0, 4, 150, 12, rgb(0, 0.28))
            setFillColor(rgb(body))
            move(to: CGPoint(x: -140, y: -22))
            addCurve(to: CGPoint(x: -78, y: -66), control1: CGPoint(x: -142, y: -58), control2: CGPoint(x: -112, y: -62))
            addCurve(to: CGPoint(x: 46, y: -68), control1: CGPoint(x: -48, y: -112), control2: CGPoint(x: 14, y: -112))
            addCurve(to: CGPoint(x: 140, y: -24), control1: CGPoint(x: 110, y: -64), control2: CGPoint(x: 142, y: -56))
            addLine(to: CGPoint(x: 134, y: -10)); addLine(to: CGPoint(x: -134, y: -10)); closePath(); fillPath()
            shape(rgb(0x22313F), [(-66, -66), (-44, -92), (-10, -96), (-10, -66)])
            shape(rgb(0x22313F), [(-2, -66), (-2, -96), (16, -92), (38, -66)])
            shape(rgb(0xFFFFFF, 0.16), [(-56, -66), (-36, -92), (-26, -94), (-46, -66)])
            rect(-136, -34, 272, 5, rgb(dark)); rect(-24, -58, 16, 4, rgb(dark), 2)
            rect(122, -48, 14, 10, rgb(0xFFF3C4), 4); rect(-138, -48, 10, 10, rgb(0xE5484D), 3)
            for wheel in [-84.0, 84.0] {
                oval(wheel, -12, 26, 26, rgb(0x1B1E22)); oval(wheel, -12, 14, 14, rgb(0xB9C0C7))
                for spoke in 0 ..< 5 {
                    let a = roll + Double(spoke) * 2 * .pi / 5
                    line(rgb(0x6B737B), 3, [(wheel, -12), (wheel + 12 * cos(a), -12 + 12 * sin(a))])
                }
            }
        }
    }
    func cat(_ x: Double, _ y: Double, _ s: Double, step: Double, tail: Double, flip: Bool, color: UInt32) {
        at(x, y, scale: s, flip: flip) {
            let c = rgb(color)
            oval(0, 1, 46, 6, rgb(0, 0.2))
            for (hip, phase) in [(-26.0, 0.0), (-18, 0.5), (20, 0.25), (28, 0.75)] {
                let swing = 9 * sin(2 * .pi * (step + phase))
                line(c, 8, [(hip, -24), (hip + swing, -2)])
            }
            rect(-38, -44, 74, 26, c, 13)
            curve(c, 7, (-34, -36), (-62, -44), (-58 + 6 * tail, -76))
            oval(44, -50, 17, 15, c)
            shape(c, [(31, -56), (32, -76), (44, -63)]); shape(c, [(45, -63), (56, -76), (58, -55)])
            oval(50, -52, 2.4, 2.8, rgb(0x1B1E22)); oval(60, -47, 2, 1.6, rgb(0xF2A2A2))
        }
    }
    func bird(_ x: Double, _ y: Double, _ s: Double, peck: Double, flip: Bool, body: UInt32, belly: UInt32) {
        at(x, y, scale: s, flip: flip, turn: peck * 0.7) {
            shape(rgb(body), [(-12, -12), (-34, -8), (-32, -1), (-10, -4)])
            oval(0, -12, 17, 12, rgb(body)); oval(5, -8, 11, 8, rgb(belly)); oval(13, -22, 9, 8.5, rgb(body))
            shape(rgb(0xF0A33A), [(21, -24), (30, -20), (20, -18)]); oval(16, -24, 1.7, 1.7, rgb(0x15181B))
            line(rgb(0x7A5A3A), 1.6, [(-2, -1), (-2, 5)]); line(rgb(0x7A5A3A), 1.6, [(4, -1), (4, 5)])
        }
    }
    func flowers(_ dice: inout Dice, _ x: ClosedRange<Double>, _ y: ClosedRange<Double>, _ count: Int, _ colors: [UInt32]) {
        for _ in 0 ..< count {
            let px = dice.roll(x), py = dice.roll(y), r = dice.roll(3 ... 5.5)
            line(rgb(0x3E7A3A), 2, [(px, py), (px, py + 14)])
            let color = rgb(colors[Int(dice.roll(0 ... 0.999) * Double(colors.count))])
            for k in 0 ..< 5 {
                let a = Double(k) * 2 * .pi / 5
                oval(px + r * cos(a), py + r * sin(a), r * 0.8, r * 0.8, color)
            }
            oval(px, py, r * 0.55, r * 0.55, rgb(0xFFE08A))
        }
    }
    func grass(_ dice: inout Dice, _ y: ClosedRange<Double>, _ count: Int, _ color: CGColor) {
        for _ in 0 ..< count {
            let px = dice.roll(0 ... frameWidth), py = dice.roll(y), h = dice.roll(6 ... 13)
            line(color, 2, [(px - 4, py - h * 0.8), (px, py), (px + 4, py - h)])
        }
    }
}

// MARK: - Scenes

struct Scene {
    let name: String
    let still: (CGContext) -> Void
    let moving: (CGContext, Double) -> Void
    let sound: (inout Dice) -> [Double]
}

let frontDoor = Scene(name: "front_door", still: { c in
    c.fade(0, 0, width, 420, [rgb(0x5DB1E8), rgb(0xBFE3F5), rgb(0xFBEBD0)])
    c.glow(1030, 90, 230, rgb(0xFFF7DA, 0.95), rgb(0xFFF7DA, 0))
    c.oval(1030, 90, 34, 34, rgb(0xFFFBEA))
}, moving: { c, t in
    for (x, y, s, laps) in [(100.0, 90.0, 1.0, 1.0), (640, 60, 0.7, 1), (1100, 150, 0.8, 1)] {
        c.cloud((x + t / length * laps * 1600).truncatingRemainder(dividingBy: 1600) - 160, y, s, rgb(0xFFFFFF, 0.85))
    }
    c.hills(rgb(0x9CC7B4), 330, 26, 1.4, 0.4); c.hills(rgb(0x74AE8C), 365, 18, 2.1, 2.2)
    // Houses over the road.
    for (x, wall, roof, door) in [(150.0, 0xF3E3CB, 0x8B4B3E, 0x3C6E71), (480, 0xDCE6EC, 0x47566B, 0xC8553D), (850, 0xF6D9B8, 0x5D4A66, 0x2F5D50)] as [(Double, UInt32, UInt32, UInt32)] {
        c.rect(x, 268, 190, 130, rgb(wall))
        c.shape(rgb(roof), [(x - 18, 272), (x + 40, 205), (x + 150, 205), (x + 208, 272)])
        c.rect(x + 82, 326, 32, 72, rgb(door), 3)
        for w in [22.0, 136.0] {
            c.rect(x + w, 302, 36, 40, rgb(0xFFFFFF), 2); c.rect(x + w + 4, 306, 28, 32, rgb(0x8FB9CF))
            c.rect(x + w + 16, 306, 4, 32, rgb(0xFFFFFF))
        }
    }
    c.fade(0, 390, width, 330, [rgb(0x8CC06A), rgb(0x5E9E4C)])
    c.tree(80, 420, 0.95, 0.02 * wave(t, 6), 0x3F7F4B, 0x5FA35F)
    c.tree(770, 415, 0.8, 0.02 * wave(t, 6, 0.3), 0x4B8A4A, 0x79B862)
    c.tree(1190, 425, 1.1, 0.02 * wave(t, 6, 0.6), 0x3F7F4B, 0x66AB5E)
    c.rect(0, 428, width, 12, rgb(0xD8D2C4)); c.rect(0, 440, width, 78, rgb(0x59616A)); c.rect(0, 518, width, 12, rgb(0xD8D2C4))
    for x in stride(from: 20.0, to: width, by: 110) { c.rect(x, 477, 58, 5, rgb(0xF4E7B2), 2) }
    // One car passes each way.
    let first = (t - 4) / 5, second = (t - 20) / 6
    if (0 ... 1).contains(first) { c.car(-200 + 1680 * first, 508, 0.62, 0xE0563F, 0xA83B29, roll: first * 60) }
    if (0 ... 1).contains(second) { c.car(1480 - 1680 * second, 470, 0.55, 0x3F8FC4, 0x2A668F, roll: second * 60, flip: true) }
    var dice = Dice(seed: 7)
    c.grass(&dice, 545 ... 700, 90, rgb(0x4D8A40, 0.55))
    // The path up to the porch.
    c.shape(rgb(0xD9CDB8), [(560, 530), (680, 530), (800, 720), (440, 720)])
    for k in 0 ..< 5 {
        let y = 545 + pow(Double(k), 1.35) * 21, half = 60 + (y - 530) * 0.63
        c.line(rgb(0xB9AC95), 2.5, [(620 - half, y), (620 + half, y)])
    }
    c.bush(330, 640, 1.2, 0x2F6B3F, 0x4E9455); c.bush(950, 640, 1.25, 0x2F6B3F, 0x4E9455)
    c.flowers(&dice, 230 ... 430, 640 ... 672, 16, [0xF25F5C, 0xFFFFFF, 0xF7A1C4])
    c.flowers(&dice, 850 ... 1050, 640 ... 672, 16, [0x9B7EDE, 0xFFFFFF, 0xF7C948])
    // A cat strolls over, stops for a look, and carries on.
    let walk = 340 * smooth((t - 9) / 4) + 760 * smooth((t - 15) / 6)
    if t > 9, t < 21.2 {
        let speed = (t < 13 || t > 15) ? walk / 60 : 0
        c.cat(1340 - walk * 1.3, 612, 1.15, step: speed, tail: wave(t, 20), flip: true, color: 0x3B3F46)
    }
    // Porch posts, floor, and a parcel.
    c.rect(0, 0, width, 34, rgb(0xF4F1EA)); c.rect(0, 34, width, 7, rgb(0, 0.16))
    c.rect(36, 0, 46, 720, rgb(0xF4F1EA)); c.rect(74, 34, 8, 690, rgb(0xCFC9BC))
    c.rect(1198, 0, 46, 720, rgb(0xF4F1EA)); c.rect(1198, 34, 8, 690, rgb(0xCFC9BC))
    c.shape(rgb(0x9A6B47), [(0, 690), (width, 690), (width, 720), (0, 720)])
    c.rect(0, 690, width, 5, rgb(0xB98660))
    c.rect(1010, 612, 124, 88, rgb(0xC99762), 4); c.rect(1010, 612, 124, 22, rgb(0xDDB07E), 4); c.rect(1062, 612, 20, 88, rgb(0xEBD3A6))
    c.at(200, 40, turn: 0.03 * wave(t, 8)) {
        c.line(rgb(0x55483B), 3, [(-34, 0), (0, 62)]); c.line(rgb(0x55483B), 3, [(34, 0), (0, 62)])
        for (dx, dy) in [(-34.0, 78.0), (34, 80), (-16, 100), (18, 104), (0, 72)] { c.oval(dx, dy, 24, 20, rgb(0x4B9150)) }
        c.shape(rgb(0xB5654A), [(-38, 62), (38, 62), (24, 104), (-24, 104)])
        for (dx, dy, color) in [(-38.0, 70.0, 0xF25F5C), (36, 72, 0xF25F5C), (-14, 58, 0xFFD166), (12, 56, 0xF7A1C4), (42, 88, 0xFFD166)] as [(Double, Double, UInt32)] { c.oval(dx, dy, 7, 7, rgb(color)) }
    }
}, sound: { dice in
    var s = wind(&dice, 0.012); chirps(&s, &dice, 22, 0.07)
    passing(&s, &dice, 6.5, 0.10); passing(&s, &dice, 23, 0.08)
    return s
})

let driveway = Scene(name: "driveway", still: { c in
    c.fade(0, 0, width, 430, [rgb(0x3E4E88), rgb(0xC5739A), rgb(0xFFB27A), rgb(0xFFE0A8)])
    c.glow(330, 350, 330, rgb(0xFFF0C0, 0.9), rgb(0xFFD79A, 0))
    c.oval(330, 345, 40, 40, rgb(0xFFF6D8))
}, moving: { c, t in
    for (x, y, s) in [(300.0, 110.0, 0.9), (900, 70, 1.1), (1300, 170, 0.6)] {
        c.cloud((x + t / length * 1600).truncatingRemainder(dividingBy: 1600) - 160, y, s, rgb(0xFFD9C7, 0.55))
    }
    // Birds heading home.
    if t > 12, t < 26 {
        for k in 0 ..< 5 {
            let x = -80 + (t - 12) * 105 - Double(k) * 34, y = 150 + Double(k % 3) * 20 + 8 * wave(t, 8, Double(k) / 5)
            let flap = 8 * wave(t, 60, Double(k) * 0.17)
            c.line(rgb(0x3A3350), 3, [(x - 13, y - flap), (x, y), (x + 13, y - flap)])
        }
    }
    c.hills(rgb(0x7A5C86), 385, 24, 1.2, 1.1); c.hills(rgb(0x5A4C74), 410, 14, 2.3, 0.2)
    c.fade(0, 408, width, 312, [rgb(0x7D9155), rgb(0x4F6E42)])
    c.rect(0, 432, width, 9, rgb(0xC9B7A6)); c.rect(0, 441, width, 52, rgb(0x4C4D5C)); c.rect(0, 493, width, 9, rgb(0xC9B7A6))
    c.tree(80, 455, 1.15, 0.022 * wave(t, 6), 0x8A5A2E, 0xD98A3D)
    // Someone's bike ride.
    let ride = (t - 5) / 7
    if (0 ... 1).contains(ride) {
        c.at(-60 + 1000 * ride, 478, scale: 0.95) {
            let turn = ride * 50
            for w in [-24.0, 24] {
                c.setStrokeColor(rgb(0x20222B)); c.setLineWidth(3.5); c.strokeEllipse(in: CGRect(x: w - 17, y: -17, width: 34, height: 34))
                c.line(rgb(0x20222B, 0.6), 1.5, [(w - 16 * cos(turn), -16 * sin(turn)), (w + 16 * cos(turn), 16 * sin(turn))])
            }
            c.line(rgb(0x2AA198), 4, [(-24, 0), (-8, -27), (18, -27), (0, 0), (-24, 0)]); c.line(rgb(0x2AA198), 4, [(24, 0), (16, -38)])
            let knee = 7 * sin(turn)
            c.line(rgb(0x2B3A55), 7, [(-10, -36), (6, -20 + knee), (0, -2 + knee)])
            c.line(rgb(0xF2C14E), 13, [(-10, -40), (2, -66)]); c.line(rgb(0xF2C14E), 6, [(2, -64), (17, -42)])
            c.oval(7, -83, 9, 10, rgb(0xC68863)); c.rect(-4, -97, 22, 12, rgb(0xE5484D), 7)
        }
    }
    var dice = Dice(seed: 21)
    c.grass(&dice, 520 ... 700, 40, rgb(0x3F5C36, 0.5))
    // The driveway and garage.
    c.shape(rgb(0xB9AFA8), [(560, 502), (760, 502), (1240, 720), (330, 720)])
    c.line(rgb(0x9A908B), 3, [(505, 555), (877, 555)]); c.line(rgb(0x9A908B), 3, [(425, 630), (1040, 630)])
    c.rect(860, 190, 420, 372, rgb(0xE9DCC9)); c.rect(860, 190, 12, 372, rgb(0xFFFFFF, 0.5))
    for y in stride(from: 214.0, to: 560, by: 24) { c.rect(860, y, 420, 2, rgb(0xCDBDA7, 0.8)) }
    c.shape(rgb(0x4A3D52), [(824, 200), (940, 92), (1280, 92), (1280, 200)])
    c.shape(rgb(0x5C4D66), [(824, 200), (940, 92), (956, 92), (844, 200)])
    c.rect(934, 290, 300, 272, rgb(0xFFFFFF), 4); c.rect(944, 300, 280, 262, rgb(0xD5CFC8))
    for row in 0 ..< 4 { for col in 0 ..< 4 {
        let x = 952 + Double(col) * 68, y = 308 + Double(row) * 64
        c.rect(x, y, 60, 54, rgb(row == 0 ? 0xFFC98F : 0xC3BCB4), 3)
        if row == 0 { c.rect(x, y, 60, 24, rgb(0xFFE3BC), 3) }
    } }
    // The lamp glows a little.
    c.glow(900, 300, 120 + 5 * wave(t, 10), rgb(0xFFE2A0, 0.75), rgb(0xFFE2A0, 0))
    c.rect(890, 278, 20, 34, rgb(0x2F2A36), 4); c.rect(894, 284, 12, 22, rgb(0xFFF1C9), 3)
    c.car(700, 640, 1.35, 0x3F6FB5, 0x2B4E84, roll: 0.4)
    c.bush(900, 585, 0.8, 0x3E5E3C, 0x6A8B4B); c.bush(215, 640, 1.3, 0x3E5E3C, 0x6A8B4B)
    // The bin.
    c.rect(1130, 520, 58, 82, rgb(0x2F6E57), 5); c.rect(1124, 510, 70, 14, rgb(0x3C8A6E), 5)
    for k in 0 ..< 14 {
        let x0 = dice.roll(20 ... 420), start = dice.roll(0 ... length), sway = dice.roll(20 ... 50)
        let color: UInt32 = [0xE08A3C, 0xC9542F, 0xF0B34A][k % 3]
        c.at(dice.roll(10 ... 520), dice.roll(530 ... 700), turn: dice.roll(0 ... 6)) { c.oval(0, 0, 9, 4.5, rgb(color)) }
        let p = (t + start).truncatingRemainder(dividingBy: 15) / 15
        c.at(x0 + p * 170 + sway * sin(p * 14), 250 + p * 420, turn: p * 11) {
            c.oval(0, 0, 9, 4.5, rgb(color, min(1, (1 - p) * 6, p * 10)))
        }
    }
}, sound: { dice in
    var s = wind(&dice, 0.02); chirps(&s, &dice, 7, 0.035)
    // Freewheeling.
    for k in 0 ..< 60 { add(&s, 7.5 + Double(k) * 0.05, 0.004, 3200, 0.05 * sin(Double(k) / 60 * .pi)) }
    return s
})

let garden = Scene(name: "garden", still: { c in
    c.fade(0, 0, width, 380, [rgb(0x4AA3DF), rgb(0xA9DBF3), rgb(0xE4F5F4)])
}, moving: { c, t in
    for (x, y, s) in [(200.0, 80.0, 1.1), (820, 120, 0.8), (1400, 60, 0.9)] {
        c.cloud((x + t / length * 1600).truncatingRemainder(dividingBy: 1600) - 160, y, s, rgb(0xFFFFFF, 0.9))
    }
    c.tree(140, 360, 1.05, 0.015 * wave(t, 6, 0.2), 0x55935B, 0x7DB873); c.tree(640, 350, 0.9, 0.015 * wave(t, 6, 0.5), 0x4C8A57, 0x74B06B)
    c.hills(rgb(0x6FAE74), 330, 14, 1.7, 0.8)
    for x in stride(from: 0.0, to: width, by: 46) {
        c.shape(rgb(0xC79A6B), [(x + 2, 260), (x + 23, 240), (x + 44, 260), (x + 44, 410), (x + 2, 410)])
        c.rect(x + 38, 260, 6, 150, rgb(0xAD8052))
    }
    c.rect(0, 290, width, 12, rgb(0xB48657)); c.rect(0, 372, width, 12, rgb(0xB48657))
    c.fade(0, 400, width, 320, [rgb(0x8FCB62), rgb(0x57A046)])
    for k in 0 ..< 4 { c.shape(rgb(0xFFFFFF, 0.05), [(Double(k) * 360 - 60, 720), (Double(k) * 360 + 120, 720), (Double(k) * 270 + 250, 400), (Double(k) * 270 + 130, 400)]) }
    var dice = Dice(seed: 5)
    c.grass(&dice, 430 ... 705, 120, rgb(0x3F8A3A, 0.5))
    // Shed.
    c.oval(1115, 452, 160, 14, rgb(0, 0.18))
    c.rect(985, 250, 250, 200, rgb(0x7FA7A0)); for x in stride(from: 985.0, to: 1235, by: 25) { c.rect(x, 250, 2, 200, rgb(0x65908A)) }
    c.shape(rgb(0x54606E), [(960, 256), (1110, 168), (1260, 256)])
    c.rect(1010, 300, 80, 150, rgb(0xF3EBDD), 3); c.rect(1078, 372, 6, 14, rgb(0x54606E), 3)
    c.rect(1130, 300, 74, 60, rgb(0xF3EBDD), 3); c.rect(1137, 307, 60, 46, rgb(0x9CC9DB)); c.rect(1165, 307, 4, 46, rgb(0xF3EBDD))
    c.flowers(&dice, 965 ... 1260, 432 ... 462, 26, [0xF25F5C, 0xFFD166, 0xF7A1C4, 0x9B7EDE])
    // Swing.
    c.oval(330, 560, 190, 14, rgb(0, 0.13))
    c.line(rgb(0xD9534F), 11, [(190, 560), (232, 268), (274, 560)]); c.line(rgb(0xD9534F), 11, [(386, 560), (428, 268), (470, 560)])
    c.line(rgb(0xD9534F), 11, [(232, 268), (428, 268)])
    for (x, phase) in [(290.0, 0.0), (370, 0.18)] {
        c.at(x, 270, turn: 0.2 * wave(t, 10, phase) * (0.6 + 0.4 * wave(t, 1))) {
            c.line(rgb(0x6A737C), 3, [(-18, 0), (-18, 196)]); c.line(rgb(0x6A737C), 3, [(18, 0), (18, 196)])
            c.rect(-25, 194, 50, 10, rgb(0xF7C948), 4)
        }
    }
    // Bird table, with visitors.
    c.oval(760, 604, 60, 9, rgb(0, 0.18))
    c.rect(753, 440, 14, 164, rgb(0x8A6240)); c.rect(690, 430, 140, 13, rgb(0xA6784F), 4)
    c.rect(700, 366, 8, 66, rgb(0x8A6240)); c.rect(812, 366, 8, 66, rgb(0x8A6240))
    c.shape(rgb(0x6B4A32), [(674, 372), (760, 318), (846, 372)])
    c.oval(760, 430, 26, 5, rgb(0xE8CF8E))
    func visit(_ arrive: Double, _ leave: Double, _ spot: Double, _ from: Double, _ body: UInt32, _ belly: UInt32) {
        guard t > arrive - 1.2, t < leave + 1.2 else { return }
        let away = max(1 - smooth((t - arrive + 1.2) / 1.2), smooth((t - leave) / 1.2))
        let x = spot + from * away, y = 425 - 260 * away
        if away > 0.01 {
            let flap = 20 * wave(t, 150)
            c.shape(rgb(body), [(x - 9, y - 14), (x + 9, y - 14), (x + (from > 0 ? 8 : -8), y - 16 - flap)])
        }
        let peck = away < 0.01 && Int(t * 2.5) % 4 == 1 ? 1.0 : 0
        c.bird(x, y, 1.15, peck: peck, flip: spot > 760, body: body, belly: belly)
    }
    visit(3, 16, 728, -520, 0x3B7DB8, 0xF6D365); visit(6, 21, 796, 480, 0x8A5A44, 0xE2725B); visit(23, 28, 730, -500, 0x3B7DB8, 0xF6D365)
    // A ball left out, a butterfly, and the flowerbed in front.
    c.oval(560, 640, 30, 6, rgb(0, 0.18)); c.oval(560, 616, 25, 25, rgb(0xF25F5C)); c.shape(rgb(0xFFFFFF), [(548, 594), (562, 591), (574, 640), (558, 641)])
    let bx = 900 + 230 * wave(t, 2), by = 540 + 60 * wave(t, 5) + 18 * wave(t, 13), open = 0.35 + 0.65 * abs(wave(t, 45))
    for side in [-1.0, 1] {
        c.oval(bx + side * 9 * open, by - 6, 10 * open, 11, rgb(0xFF9F40)); c.oval(bx + side * 7 * open, by + 7, 7 * open, 8, rgb(0xFFC46B))
    }
    c.line(rgb(0x3A2E28), 3, [(bx, by - 10), (bx, by + 11)])
    c.bush(60, 716, 1.3, 0x2F7041, 0x4F9A56); c.bush(1210, 722, 1.5, 0x2F7041, 0x4F9A56)
    c.flowers(&dice, 0 ... 250, 660 ... 706, 26, [0xFFFFFF, 0xF7A1C4, 0x9B7EDE]); c.flowers(&dice, 1060 ... 1280, 640 ... 706, 26, [0xFFD166, 0xF25F5C, 0xFFFFFF])
}, sound: { dice in
    var s = wind(&dice, 0.010); chirps(&s, &dice, 34, 0.08)
    // The swing creaks.
    for k in 0 ..< 10 { for j in 0 ..< 8 { add(&s, Double(k) * 3 + 1 + Double(j) * 0.02, 0.02, 900 + Double(j) * 45, 0.012) } }
    return s
})

/// Drawn in greys, the way cameras see in the dark.
let nursery = Scene(name: "nursery", still: { c in
    func g(_ v: UInt32, _ a: Double = 1) -> CGColor { rgb(v << 16 | v << 8 | v, a) }
    c.fade(0, 0, width, 520, [g(0x4A), g(0x6E)]); c.fade(0, 520, width, 200, [g(0x58), g(0x3C)])
    c.rect(0, 508, width, 14, g(0x8C))
    for x in stride(from: 40.0, to: width, by: 120) { for y in stride(from: 50.0, to: 500, by: 110) {
        let shift = Int(y / 110) % 2 == 0 ? 0.0 : 60
        c.at(x + shift, y) { c.shape(g(0x82, 0.35), (0 ..< 10).map { k in
            let a = Double(k) * .pi / 5 - .pi / 2, r = k % 2 == 0 ? 9.0 : 4
            return (r * cos(a), r * sin(a)) }) }
    } }
    // Window with a moon.
    c.rect(110, 90, 250, 270, g(0xA8), 6); c.rect(124, 104, 222, 242, g(0x1E))
    c.glow(280, 170, 90, g(0xFF, 0.4), g(0xFF, 0)); c.oval(280, 170, 28, 28, g(0xF2)); c.oval(292, 163, 24, 24, g(0x2A))
    for (x, y) in [(160.0, 140.0), (205, 210), (150, 270), (240, 290), (310, 260), (190, 160)] { c.oval(x, y, 2, 2, g(0xE0)) }
    c.rect(231, 104, 8, 242, g(0xA8)); c.rect(124, 220, 222, 8, g(0xA8))
    // Shelf with books and blocks.
    c.rect(960, 230, 240, 12, g(0xB0), 3)
    for (k, h) in [58.0, 70, 50, 64, 74, 56].enumerated() { c.rect(974 + Double(k) * 20, 230 - h, 17, h, g([0x9A, 0x74, 0xB8, 0x86, 0x66, 0xA8][k]), 2) }
    c.rect(1110, 196, 34, 34, g(0xBE), 4); c.rect(1148, 196, 34, 34, g(0x90), 4); c.rect(1129, 162, 34, 34, g(0xA6), 4)
    c.oval(640, 640, 420, 60, g(0x76)); c.oval(640, 640, 380, 50, g(0x82))
}, moving: { c, t in
    func g(_ v: UInt32, _ a: Double = 1) -> CGColor { rgb(v << 16 | v << 8 | v, a) }
    // Curtains stir.
    for (x, dir) in [(96.0, 1.0), (374, -1)] {
        for k in 0 ..< 5 {
            let sway = 5 * wave(t, 4, Double(k) * 0.07) * dir
            let x0 = x + dir * Double(k) * 13 - (dir < 0 ? 13 : 0)
            c.shape(g(k % 2 == 0 ? 0x94 : 0x86), [(x0, 78), (x0 + 14, 78), (x0 + 14 + sway, 400), (x0 + sway, 400)])
        }
    }
    c.rect(76, 72, 318, 8, g(0xB8), 4)
    // Crib: back rails, mattress, bear, blanket, front rails.
    c.oval(640, 640, 270, 22, g(0, 0.35))
    for x in stride(from: 408.0, through: 872, by: 29) { c.rect(x, 380, 7, 180, g(0x9A), 3) }
    c.rect(400, 372, 480, 12, g(0xA8), 5)
    c.rect(400, 530, 480, 44, g(0xC2), 8)
    let breath = 4 * wave(t, 8)
    c.oval(486, 516, 62, 26, g(0xE2))
    c.oval(502, 474, 14, 14, g(0x86)); c.oval(545, 470, 14, 14, g(0x86)); c.oval(502, 474, 7, 7, g(0xA8)); c.oval(545, 470, 7, 7, g(0xA8))
    c.oval(524, 498, 34, 30, g(0x92)); c.oval(528, 508, 15, 11, g(0xBC)); c.oval(529, 503, 5, 3.5, g(0x36))
    c.curve(g(0x36), 2.5, (506, 495), (511, 500), (516, 495)); c.curve(g(0x36), 2.5, (538, 494), (543, 499), (548, 494))
    c.setFillColor(g(0xD2)); c.move(to: CGPoint(x: 548, y: 536))
    c.addCurve(to: CGPoint(x: 850, y: 536), control1: CGPoint(x: 580, y: 462 - breath), control2: CGPoint(x: 790, y: 470 - breath))
    c.fillPath()
    for (x, y) in [(620.0, 512.0), (680, 502), (742, 508), (798, 522), (650, 528), (712, 526), (770, 530)] { c.oval(x, y - breath * 0.5, 5, 5, g(0xF0)) }
    for x in stride(from: 408.0, through: 872, by: 29) { c.rect(x, 420, 9, 180, g(0xDA), 4) }
    c.rect(394, 412, 492, 15, g(0xE8), 6); c.rect(394, 584, 492, 17, g(0xE8), 6)
    c.rect(388, 350, 17, 290, g(0xF0), 6); c.rect(875, 350, 17, 290, g(0xF0), 6)
    // The mobile turns.
    c.curve(g(0xC8), 6, (884, 360), (880, 150), (660, 160)); c.line(g(0xC8), 2, [(660, 160), (660, 196)])
    c.setStrokeColor(g(0xD8)); c.setLineWidth(4); c.strokeEllipse(in: CGRect(x: 565, y: 186, width: 190, height: 26))
    for k in (0 ..< 5).sorted(by: { wave(t, 3, Double($0) / 5) < wave(t, 3, Double($1) / 5) }) {
        let p = Double(k) / 5, x = 660 + 95 * wave(t, 3, p + 0.25), depth = wave(t, 3, p), y = 199 + 13 * depth
        let shade = UInt32(190 + 45 * depth), s = 1 + 0.15 * depth, drop = 44 + Double(k % 2) * 14
        c.line(g(0xB0), 1.5, [(x, y), (x, y + drop)])
        c.at(x, y + drop + 14, scale: s) {
            if k % 2 == 0 { c.shape(g(shade), (0 ..< 10).map { j in
                let a = Double(j) * .pi / 5 - .pi / 2, r = j % 2 == 0 ? 19.0 : 9
                return (r * cos(a), r * sin(a)) })
            } else { c.rect(-20, -4, 40, 15, g(shade), 8); c.oval(-6, -5, 11, 10, g(shade)); c.oval(8, -3, 9, 8, g(shade)) }
        }
    }
    // Night light, and the dark edges of a night picture.
    c.glow(1090, 440, 150 + 6 * wave(t, 6), g(0xFF, 0.32), g(0xFF, 0))
    c.rect(1020, 470, 140, 14, g(0xB4), 4); c.rect(1034, 484, 12, 140, g(0x9A)); c.rect(1134, 484, 12, 140, g(0x9A))
    c.oval(1090, 440, 30, 30, g(0xF6)); c.rect(1072, 460, 36, 11, g(0xC4), 4)
    let edge = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [g(0, 0), g(0, 0), g(0, 0.55)] as CFArray, locations: [0, 0.55, 1])!
    c.drawRadialGradient(edge, startCenter: CGPoint(x: 640, y: 370), startRadius: 0, endCenter: CGPoint(x: 640, y: 370), endRadius: 760, options: [])
}, sound: { dice in
    // A music box over a quiet hush. Original tune.
    var s = wind(&dice, 0.014)
    let notes: [Double] = [72, 76, 79, 76, 74, 77, 81, 77, 72, 76, 79, 84, 83, 79, 76, 74, 72, 69, 72, 76, 74, 71, 67, 71, 72]
    for (k, note) in notes.enumerated() {
        let f = 440 * pow(2, (note - 69) / 12), at = 1 + Double(k) * 1.1
        add(&s, at, 0.55, f, 0.05); add(&s, at, 0.25, f * 2, 0.02); add(&s, at, 0.10, f * 4.1, 0.008)
    }
    return s
})

// MARK: - Sound

let sampleCount = Int(length * soundRate)

/// A note that fades away, wrapping round the end so the loop has no gap.
func add(_ s: inout [Double], _ at: Double, _ decay: Double, _ frequency: Double, _ level: Double) {
    for i in 0 ..< Int(decay * 7 * soundRate) {
        let x = Double(i) / soundRate
        s[(Int(at * soundRate) + i) % sampleCount] += level * min(1, x / 0.004) * exp(-x / decay) * sin(2 * .pi * frequency * x)
    }
}

func hush(_ dice: inout Dice, _ softness: Double) -> [Double] {
    var value = 0.0, s = [Double](repeating: 0, count: sampleCount)
    for pass in 0 ..< 2 { for i in 0 ..< sampleCount {
        if pass == 0, i < sampleCount - 16000 { continue }
        value += (dice.roll(-1 ... 1) - value) * softness
        s[i] = value / sqrt(softness)
    } }
    return s
}

func wind(_ dice: inout Dice, _ level: Double) -> [Double] {
    hush(&dice, 0.06).enumerated().map { i, x in
        let t = Double(i) / soundRate
        return x * level * (1 + 0.45 * wave(t, 3) + 0.25 * wave(t, 7, 0.3))
    }
}

func chirps(_ s: inout [Double], _ dice: inout Dice, _ count: Int, _ level: Double) {
    for _ in 0 ..< count {
        let at = dice.roll(0 ... length), base = dice.roll(2600 ... 4300), loud = level * dice.roll(0.3 ... 1), notes = Int(dice.roll(2 ... 5))
        for k in 0 ..< notes {
            let size = 0.07, start = Int((at + Double(k) * 0.12) * soundRate), bend = dice.roll(-900 ... 900)
            var phase = 0.0
            for i in 0 ..< Int(size * soundRate) {
                let p = Double(i) / (size * soundRate)
                phase += 2 * .pi * (base + bend * p) / soundRate
                s[(start + i) % sampleCount] += loud * pow(sin(.pi * p), 2) * sin(phase)
            }
        }
    }
}

func passing(_ s: inout [Double], _ dice: inout Dice, _ middle: Double, _ level: Double) {
    let noise = hush(&dice, 0.12)
    for i in 0 ..< sampleCount {
        let d = (Double(i) / soundRate - middle) / 1.1
        s[i] += noise[i] * level * exp(-d * d)
    }
}

// MARK: - Output

struct Failed: Error { let what: String }

func context(_ data: UnsafeMutableRawPointer?, _ rowBytes: Int) -> CGContext {
    let c = CGContext(
        data: data, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: rowBytes,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    c.translateBy(x: 0, y: height); c.scaleBy(x: 1, y: -1)
    return c
}

func write(_ scene: Scene, to folder: URL) async throws {
    let file = folder.appending(path: "\(scene.name).mp4")
    try? FileManager.default.removeItem(at: file)
    let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
    writer.shouldOptimizeForNetworkUse = true
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(width), AVVideoHeightKey: Int(height),
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 150_000, AVVideoMaxKeyFrameIntervalKey: Int(rate),
            AVVideoAllowFrameReorderingKey: false,
        ] as [String: Any],
    ])
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: soundRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000,
    ])
    let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(width), kCVPixelBufferHeightKey as String: Int(height),
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
    ])
    writer.add(video); writer.add(audio)
    guard writer.startWriting() else { throw writer.error ?? Failed(what: "start") }
    writer.startSession(atSourceTime: .zero)

    var dice = Dice(seed: 99)
    let samples = scene.sound(&dice).map { Int16(max(-1, min(1, $0)) * 32000) }
    var description = AudioStreamBasicDescription(
        mSampleRate: soundRate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
    )
    var format: CMFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)

    let still = context(nil, 0)
    scene.still(still)
    let backdrop = still.makeImage()!
    let perFrame = Int(soundRate / rate)
    // Side by side, because the writer makes whichever is ahead wait for the other.
    async let sounds: Void = {
        for n in 0 ..< Int(length * rate) {
            while !audio.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var block: CMBlockBuffer?, sample: CMSampleBuffer?
            let bytes = perFrame * 2
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            _ = samples[n * perFrame ..< (n + 1) * perFrame].withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: perFrame, presentationTimeStamp: CMTime(value: Int64(n * perFrame), timescale: Int32(soundRate)), packetDescriptions: nil, sampleBufferOut: &sample)
            guard audio.append(sample!) else { throw writer.error ?? Failed(what: "sound") }
        }
        audio.markAsFinished()
    }()
    for n in 0 ..< Int(length * rate) {
        while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, frames.pixelBufferPool!, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        let c = context(CVPixelBufferGetBaseAddress(buffer!), CVPixelBufferGetBytesPerRow(buffer!))
        c.saveGState(); c.translateBy(x: 0, y: height); c.scaleBy(x: 1, y: -1)
        c.draw(backdrop, in: CGRect(x: 0, y: 0, width: width, height: height)); c.restoreGState()
        scene.moving(c, Double(n) / rate)
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        guard frames.append(buffer!, withPresentationTime: CMTime(value: Int64(n), timescale: Int32(rate))) else { throw writer.error ?? Failed(what: "frame") }
    }
    video.markAsFinished()
    try await sounds
    writer.endSession(atSourceTime: CMTime(seconds: length, preferredTimescale: 600))
    await writer.finishWriting()
    if writer.status != .completed { throw writer.error ?? Failed(what: "finish") }
    print(file.lastPathComponent, try FileManager.default.attributesOfItem(atPath: file.path)[.size]!)
}

let arguments = CommandLine.arguments
guard arguments.count > 1 else { fatalError("Say which folder to write to") }
let folder = URL(filePath: arguments[1])
let scenes = [frontDoor, driveway, garden, nursery]
if arguments.count > 3, arguments[2] == "still", let time = Double(arguments[3]) {
    for scene in scenes {
        let c = context(nil, 0)
        scene.still(c); scene.moving(c, time)
        let file = folder.appending(path: "\(scene.name)-\(Int(time)).png")
        let out = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(out, c.makeImage()!, nil)
        CGImageDestinationFinalize(out)
    }
} else {
    try await withThrowingTaskGroup(of: Void.self) { group in
        for scene in scenes { group.addTask { try await write(scene, to: folder) } }
        try await group.waitForAll()
    }
}
