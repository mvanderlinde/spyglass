// Puts App Store pictures on a background with a caption, at the same size as the original.
//
//   frame-store-images <folder of s1-wall.png etc.> <output folder>
import AppKit

let captions = [
    ("s1-wall", "All your cameras, live", "See and hear your whole Frigate system at a glance"),
    ("s2-live", "Listen in and talk back", "Hold the microphone to speak through the camera"),
    ("s3-recordings", "Scrub back to the moment", "The timeline shows where things happened"),
    ("s4-alarm", "Know when one drops out", "Set an alarm for the cameras that matter most"),
]
let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int) -> CGColor {
    CGColor(colorSpace: space, components: [16, 8, 0].map { CGFloat(hex >> $0 & 255) / 255 } + [1])!
}

for (name, title, detail) in captions {
    let source = input.appendingPathComponent(name + ".png")
    guard let image = NSBitmapImageRep(data: try Data(contentsOf: source))?.cgImage else { fatalError(name) }
    let width = CGFloat(image.width), height = CGFloat(image.height), isWide = width > height
    // App Store pictures can't have transparency.
    let context = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.drawLinearGradient(
        CGGradient(colorsSpace: space, colors: [color(0x2A8C9C), color(0x0B2239)] as CFArray, locations: nil)!,
        start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: []
    )

    let unit = min(width, height) / 100
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let centred = NSMutableParagraphStyle()
    centred.alignment = .center
    func write(_ text: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat, top: CGFloat) {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        let line = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha), .paragraphStyle: centred,
        ])
        precondition(line.size().width < width * 0.94, "\(text) is too wide")
        line.draw(in: CGRect(x: 0, y: height - top - size * 1.3, width: width, height: size * 1.3))
    }
    let titleSize = unit * (isWide ? 5.2 : 7.4), detailSize = unit * (isWide ? 2.7 : 3.7)
    let top = unit * (isWide ? 4.5 : 9)
    write(title, size: titleSize, weight: .bold, alpha: 1, top: top)
    write(detail, size: detailSize, weight: .medium, alpha: 0.85, top: top + titleSize * 1.4)

    let screenTop = top + titleSize * 1.4 + detailSize * 1.4 + unit * (isWide ? 3.5 : 6)
    let bottom = unit * (isWide ? 4 : 7), border = unit * 1.1
    let screenHeight = height - screenTop - bottom, scale = screenHeight / height
    let screen = CGRect(x: (width - width * scale) / 2, y: bottom, width: width * scale, height: screenHeight)
    let corner = unit * (isWide ? 2.4 : 11) * scale
    context.setShadow(offset: CGSize(width: 0, height: -unit), blur: unit * 4, color: CGColor(gray: 0, alpha: 0.5))
    context.setFillColor(color(0x10161C))
    context.addPath(CGPath(
        roundedRect: screen.insetBy(dx: -border, dy: -border),
        cornerWidth: corner + border, cornerHeight: corner + border, transform: nil
    ))
    context.fillPath()
    context.setShadow(offset: .zero, blur: 0, color: nil)
    context.addPath(CGPath(roundedRect: screen, cornerWidth: corner, cornerHeight: corner, transform: nil))
    context.clip()
    context.interpolationQuality = .high
    context.draw(image, in: screen)

    let picture = NSBitmapImageRep(cgImage: context.makeImage()!)
    try picture.representation(using: .png, properties: [:])!
        .write(to: output.appendingPathComponent(name + ".png"))
}
