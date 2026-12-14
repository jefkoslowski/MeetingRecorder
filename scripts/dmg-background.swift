// Draws the DMG window background: swift scripts/dmg-background.swift <out.tiff>
// One TIFF with a 1x and a 2x picture of the 660 x 400 window, so Finder is sharp on Retina and on other screens.
// The icons themselves are Finder's; this only draws the surface and the arrow between their two places.
import AppKit

let size = NSSize(width: 660, height: 400)
guard CommandLine.arguments.count == 2 else { FileHandle.standardError.write(Data("usage: dmg-background.swift <out.tiff>\n".utf8)); exit(2) }

func draw(scale: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ink = NSColor(white: 0.18, alpha: 1)
    NSGradient(starting: NSColor(white: 0.97, alpha: 1), ending: NSColor(white: 0.86, alpha: 1))!.draw(in: NSRect(origin: .zero, size: size), angle: -90)

    // Icons sit at x 170 and x 490, centred at y 190 from the top (Finder's coordinates); AppKit's origin is bottom-left.
    let y: CGFloat = 400 - 190
    let arrow = NSBezierPath()
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 270, y: y)); arrow.line(to: NSPoint(x: 390, y: y))
    arrow.move(to: NSPoint(x: 366, y: y + 22)); arrow.line(to: NSPoint(x: 392, y: y)); arrow.line(to: NSPoint(x: 366, y: y - 22))
    NSColor(white: 0.45, alpha: 1).setStroke()
    arrow.stroke()

    let para = NSMutableParagraphStyle(); para.alignment = .center
    let title = NSAttributedString(string: "Drag Meeting Recorder to Applications", attributes: [
        .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: ink, .paragraphStyle: para])
    title.draw(in: NSRect(x: 0, y: 400 - 64, width: 660, height: 26))
    let hint = NSAttributedString(string: "Then open it from Applications. The first open asks for one extra step; the README has it.", attributes: [
        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 0.40, alpha: 1), .paragraphStyle: para])
    hint.draw(in: NSRect(x: 30, y: 28, width: 600, height: 18))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let image = NSImage(size: size)
image.addRepresentation(draw(scale: 1))
image.addRepresentation(draw(scale: 2))
guard let data = NSBitmapImageRep.representationOfImageReps(in: image.representations, using: .tiff, properties: [:]) else { exit(1) }
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
