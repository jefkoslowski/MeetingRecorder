import AppKit

/// Where the 14-day notice sits.
enum SupportPlacement {
    /// Under the menu bar at the right edge, and never over `avoid`: beside it when the room is there, else below it.
    static func frame(size: NSSize, screen: NSRect, menuBar: CGFloat, avoid: NSRect?) -> NSRect {
        let margin: CGFloat = 12
        let top = screen.maxY - menuBar - margin - size.height
        let rect = NSRect(x: screen.maxX - margin - size.width, y: top, width: size.width, height: size.height)
        guard let avoid, rect.intersects(avoid) else { return rect }
        let left = NSRect(x: screen.minX + margin, y: top, width: size.width, height: size.height)
        if !left.intersects(avoid) { return left }
        let below = NSRect(x: rect.minX, y: avoid.minY - margin - size.height, width: size.width, height: size.height)
        return below.minY >= screen.minY + margin ? below : rect
    }
}
