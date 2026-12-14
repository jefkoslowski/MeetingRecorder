#if DEMO_MODE
import AppKit
import SwiftUI

/// What one frame of the demo shows besides the app's own window.
struct DemoStageState {
    /// The row of the menu bar item's menu under the pointer, or nil while the menu is closed.
    var menuHighlight: Int?
    var menuOpen = false
    var cursor: CGPoint?
    var phase: Phase = .idle
    var clock = "0:00"
    var mic: [Double] = []
    var computer: [Double] = []
}

/// The 800 by 600 picture: a neutral background, a menu bar, and the window as the app drew it. The screen is never captured,
/// so nothing of the person's own can be in it. The menu is drawn here from the same titles and state as `MenuBarContent`,
/// because an `NSMenu` cannot be drawn into an image.
struct DemoStage: View {
    nonisolated static let size = CGSize(width: 800, height: 600)
    nonisolated static let menuBarHeight: CGFloat = 24
    let window: NSImage?
    let state: DemoStageState

    /// Where the menu bar item sits, and where its menu opens.
    static let itemCenter = CGPoint(x: 722, y: menuBarHeight / 2)
    static let menuOrigin = CGPoint(x: 600, y: menuBarHeight + 2)
    nonisolated static let rowHeight: CGFloat = 22
    static let menuWidth: CGFloat = 192

    static func rows(for phase: Phase, clock: String) -> [MenuRow] {
        var rows: [MenuRow] = []
        switch phase {
        case .idle: rows.append(.item("Start Recording"))
        case .recording: rows += [.label("Recording \(clock)"), .item("Pause Recording"), .item("Stop Recording")]
        case .paused: rows += [.label("Paused \(clock)"), .item("Resume Recording"), .item("Stop Recording")]
        case .saving: rows.append(.label("Saving…"))
        }
        rows += [.divider, .item("Show Window"), .item("Show Compact Panel"), .divider, .item("Quit Meeting Recorder")]
        return rows
    }

    enum MenuRow: Equatable {
        case item(String), label(String), divider
        var height: CGFloat { self == .divider ? 9 : DemoStage.rowHeight }
    }

    /// The centre of a menu row, for the pointer.
    static func center(ofRow title: String, phase: Phase, clock: String) -> CGPoint {
        var y = menuOrigin.y + 6
        for row in rows(for: phase, clock: clock) {
            if row == .item(title) { return CGPoint(x: menuOrigin.x + 60, y: y + row.height / 2) }
            y += row.height
        }
        return menuOrigin
    }

    /// How the window is scaled and where its top left lands, so the driver can place the pointer on what the picture shows.
    nonisolated static func fit(_ window: CGSize) -> (scale: CGFloat, origin: CGPoint) {
        let available = CGSize(width: 764, height: size.height - menuBarHeight - 22)
        let scale = min(available.width / window.width, available.height / window.height)
        return (scale, CGPoint(x: (size.width - window.width * scale) / 2, y: menuBarHeight + 14))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(red: 0.90, green: 0.91, blue: 0.93), Color(red: 0.80, green: 0.82, blue: 0.86)], startPoint: .top, endPoint: .bottom)
            if let window {
                let fit = Self.fit(window.size)
                Image(nsImage: window)
                    .resizable().interpolation(.high)
                    .frame(width: window.size.width * fit.scale, height: window.size.height * fit.scale)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
                    .offset(x: fit.origin.x, y: fit.origin.y)
            }
            menuBar
            if state.menuOpen { menu }
            if let cursor = state.cursor {
                Image(nsImage: NSCursor.arrow.image)
                    .offset(x: cursor.x - NSCursor.arrow.hotSpot.x, y: cursor.y - NSCursor.arrow.hotSpot.y)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.colorScheme, .light)
    }

    private var menuBar: some View {
        HStack(spacing: 16) {
            Image(systemName: "waveform.circle").font(.system(size: 13, weight: .semibold))
            Text("Meeting Recorder").font(.system(size: 13, weight: .bold))
            ForEach(["File", "Edit", "View", "Recording", "Window", "Help"], id: \.self) { Text($0).font(.system(size: 13)) }
            Spacer()
            statusItem
        }
        .foregroundStyle(.black.opacity(0.85))
        .padding(.horizontal, 14)
        .frame(width: Self.size.width, height: Self.menuBarHeight)
        .background(.white.opacity(0.62))
    }

    @ViewBuilder
    private var statusItem: some View {
        Group {
            if state.phase == .recording || state.phase == .paused {
                HStack(spacing: 4) {
                    Image(nsImage: MenuBarLabel.recordingImage(mic: state.mic, computer: state.computer, paused: state.phase == .paused))
                    Text(state.clock).font(.system(size: 13).monospacedDigit())
                }
                .fixedSize()
            } else {
                Image(systemName: "waveform.circle").font(.system(size: 14))
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(state.menuOpen ? Color.black.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .padding(.trailing, 40)
    }

    private var menu: some View {
        let rows = Self.rows(for: state.phase, clock: state.clock)
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                switch row {
                case .divider:
                    Divider().padding(.horizontal, 10).frame(height: row.height)
                case .label(let text):
                    Text(text).font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: row.height, alignment: .leading)
                case .item(let text):
                    Text(text).font(.system(size: 13))
                        .foregroundStyle(state.menuHighlight == index ? Color.white : Color.black)
                        .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: row.height, alignment: .leading)
                        .background(state.menuHighlight == index ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .padding(.horizontal, 5)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: Self.menuWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .background(Color.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.black.opacity(0.12)))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .offset(x: Self.menuOrigin.x, y: Self.menuOrigin.y)
    }
}
#endif
