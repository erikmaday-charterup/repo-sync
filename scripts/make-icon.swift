// Draws the Repo Sync app icon at the pixel size given as the second argument (1024 by default) to the PNG path given as the first.
// 16, 32 and 64 have drawings of their own, on whole pixels, because scaling the large one down blurs it.
import AppKit

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let pixels = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 1024
let plateTop = rgb(0x4F8EF7)
let plateBottom = rgb(0x1F57D6)
let backCard = NSColor.white.withAlphaComponent(0.55)

struct SmallIcon {
    var plateInset: CGFloat
    var plateRadius: CGFloat
    var card: NSSize
    var cardRadius: CGFloat
    var cards: Int
    var step: CGFloat
    // Half the arrow's height, and how far its head reaches to each side.
    var arrow: CGFloat
}

let smallIcons = [
    16: SmallIcon(plateInset: 1, plateRadius: 3, card: NSSize(width: 8, height: 7), cardRadius: 1, cards: 2, step: 2, arrow: 2),
    32: SmallIcon(plateInset: 3, plateRadius: 6, card: NSSize(width: 14, height: 11), cardRadius: 2, cards: 3, step: 2, arrow: 3),
    64: SmallIcon(plateInset: 6, plateRadius: 12, card: NSSize(width: 28, height: 20), cardRadius: 4, cards: 3, step: 4, arrow: 5)
]

func bitmap(_ side: Int, _ draw: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func drawSmall(_ icon: SmallIcon, side: CGFloat) {
    let plate = NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: icon.plateInset, dy: icon.plateInset)
    NSGradient(starting: plateTop, ending: plateBottom)?.draw(in: NSBezierPath(roundedRect: plate, xRadius: icon.plateRadius, yRadius: icon.plateRadius), angle: -90)
    let spread = CGFloat(icon.cards - 1) * icon.step
    let origin = NSPoint(x: ((side - icon.card.width - spread) / 2).rounded(.down), y: ((side - icon.card.height - spread) / 2).rounded(.down))
    for index in 0..<icon.cards {
        let offset = CGFloat(index) * icon.step
        let rect = NSRect(origin: NSPoint(x: origin.x + offset, y: origin.y + spread - offset), size: icon.card)
        (index == icon.cards - 1 ? NSColor.white : backCard).setFill()
        NSBezierPath(roundedRect: rect, xRadius: icon.cardRadius, yRadius: icon.cardRadius).fill()
    }
    let front = NSRect(origin: NSPoint(x: origin.x + spread, y: origin.y), size: icon.card)
    plateBottom.set()
    if side == 16 {
        // Too small for lines: a shaft and a stepped head.
        NSRect(x: front.midX - 1, y: front.midY - 0.5, width: 2, height: 2).fill()
        NSRect(x: front.midX - 2, y: front.midY - 1.5, width: 4, height: 1).fill()
        NSRect(x: front.midX - 1, y: front.midY - 2.5, width: 2, height: 1).fill()
        return
    }
    let top = (front.midY + icon.arrow).rounded()
    let bottom = (front.midY - icon.arrow).rounded()
    NSRect(x: front.midX - 1, y: bottom, width: 2, height: top - bottom).fill()
    let head = NSBezierPath()
    head.lineWidth = 2
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    head.move(to: NSPoint(x: front.midX - icon.arrow, y: bottom + icon.arrow + 0.5))
    head.line(to: NSPoint(x: front.midX, y: bottom + 0.5))
    head.line(to: NSPoint(x: front.midX + icon.arrow, y: bottom + icon.arrow + 0.5))
    head.stroke()
}

func drawLarge() {
    // Apple's macOS icon grid: an 824pt rounded square centred on a 1024pt canvas.
    let plate = NSRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = NSBezierPath(roundedRect: plate, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    plateBottom.setFill()
    platePath.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: plateTop, ending: plateBottom)?.draw(in: platePath, angle: -90)

    // Three stacked repo cards stepping toward the lower right, with a down arrow on the front one.
    let cardSize = NSSize(width: 430, height: 330)
    let step = CGPoint(x: 62, y: -62)
    let origin = CGPoint(x: plate.midX - cardSize.width / 2 - step.x, y: plate.midY - cardSize.height / 2 - step.y + 6)
    for i in 0..<3 {
        let rect = NSRect(x: origin.x + step.x * CGFloat(i), y: origin.y + step.y * CGFloat(i), width: cardSize.width, height: cardSize.height)
        let isFront = i == 2
        (isFront ? NSColor.white : backCard).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 54, yRadius: 54).fill()
        guard isFront else { continue }
        let arrow = NSBezierPath()
        arrow.lineWidth = 38
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.move(to: CGPoint(x: rect.midX, y: rect.midY + 92))
        arrow.line(to: CGPoint(x: rect.midX, y: rect.midY - 82))
        arrow.move(to: CGPoint(x: rect.midX - 78, y: rect.midY - 6))
        arrow.line(to: CGPoint(x: rect.midX, y: rect.midY - 84))
        arrow.line(to: CGPoint(x: rect.midX + 78, y: rect.midY - 6))
        plateBottom.setStroke()
        arrow.stroke()
    }
}

let rep = bitmap(pixels) {
    if let small = smallIcons[pixels] {
        drawSmall(small, side: CGFloat(pixels))
    } else {
        let scale = NSAffineTransform()
        scale.scale(by: CGFloat(pixels) / 1024)
        scale.concat()
        drawLarge()
    }
}
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: out)
