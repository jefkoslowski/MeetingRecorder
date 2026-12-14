import AppKit
import Testing

/// Where the 14-day notice sits: the plan says it never covers the compact panel.
@Suite struct SupportReminderPlacementTests {
    // A 1512 x 982 screen with a 38-point menu bar, and the notice's 340 x 147 size.
    let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
    let size = NSSize(width: 340, height: 147)

    @Test func theNoticeSitsUnderTheMenuBarAtTheRightEdge() {
        let frame = SupportPlacement.frame(size: size, screen: screen, menuBar: 38, avoid: nil)
        #expect(frame == NSRect(x: 1512 - 12 - 340, y: 982 - 38 - 12 - 147, width: 340, height: 147))
    }

    @Test func aCompactPanelAtThatSpotMovesTheNoticeToTheLeftEdge() {
        let panel = NSRect(x: 1200, y: 800, width: 360, height: 60)
        let frame = SupportPlacement.frame(size: size, screen: screen, menuBar: 38, avoid: panel)
        #expect(!frame.intersects(panel))
        #expect(frame.minX == CGFloat(12))
    }

    @Test func aPanelSpanningTheWholeTopPutsTheNoticeBelowIt() {
        let panel = NSRect(x: 0, y: 760, width: 1512, height: 60)
        let frame = SupportPlacement.frame(size: size, screen: screen, menuBar: 38, avoid: panel)
        #expect(!frame.intersects(panel))
        #expect(frame.maxY == CGFloat(748))
    }
}
