import SwiftUI

/// The player's waveform: the microphone above the centre line, the Mac's audio below it. A click seeks;
/// a drag selects a range to save as a new meeting. Meetings with one mixed file mirror it on both sides.
struct MeetingWaveform: View {
    let micPeaks: [Float]
    let computerPeaks: [Float]
    let mixPeaks: [Float]
    let duration: Double
    let position: Double
    @Binding var selection: ClosedRange<Double>?
    let onSeek: (Double) -> Void

    @State private var dragStart: Double?
    @Environment(\.colorScheme) private var scheme

    private var upper: [Float] { micPeaks.isEmpty ? mixPeaks : micPeaks }
    private var lower: [Float] { computerPeaks.isEmpty ? mixPeaks : computerPeaks }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            Canvas { context, size in
                draw(&context, size: size)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let start = time(at: value.startLocation.x, width: width)
                        guard abs(value.translation.width) >= 4 else { return }
                        dragStart = start
                        let end = time(at: value.location.x, width: width)
                        selection = min(start, end)...max(start, end)
                    }
                    .onEnded { value in
                        defer { dragStart = nil }
                        if abs(value.translation.width) < 4 {
                            selection = nil
                            onSeek(time(at: value.location.x, width: width))
                        }
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Waveform")
        .accessibilityValue("\(Core.formatElapsed(Int(position))) of \(Core.formatElapsed(Int(duration)))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSeek(min(position + 5, duration))
            case .decrement: onSeek(max(position - 5, 0))
            @unknown default: break
            }
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        duration * Double(min(max(x / width, 0), 1))
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        let mid = size.height / 2
        let barWidth: CGFloat = 2, gap: CGFloat = 1
        let columns = max(Int(size.width / (barWidth + gap)), 1)
        let unplayed = Color.secondary.opacity(scheme == .dark ? 0.55 : 0.5)
        let playedFraction = duration > 0 ? CGFloat(position / duration) : 0
        let micColumns = Core.peakColumns(upper, from: 0, to: 1, columns: columns)
        let macColumns = Core.peakColumns(lower, from: 0, to: 1, columns: columns)
        for i in 0..<columns {
            let x = CGFloat(i) * (barWidth + gap)
            let played = (x + barWidth) / size.width <= playedFraction
            let up = max(CGFloat(Core.meterLevel(peak: micColumns[i])) * (mid - 2), 1)
            let down = max(CGFloat(Core.meterLevel(peak: macColumns[i])) * (mid - 2), 1)
            context.fill(Path(roundedRect: CGRect(x: x, y: mid - up, width: barWidth, height: up), cornerRadius: 1), with: .color(played ? .accentColor : unplayed))
            context.fill(Path(roundedRect: CGRect(x: x, y: mid, width: barWidth, height: down), cornerRadius: 1), with: .color(played ? .green : unplayed.opacity(0.8)))
        }
        context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: .color(.primary.opacity(0.35)))
        if let selection, duration > 0 {
            let a = size.width * CGFloat(selection.lowerBound / duration), b = size.width * CGFloat(selection.upperBound / duration)
            context.fill(Path(CGRect(x: a, y: 0, width: max(b - a, 1), height: size.height)), with: .color(.accentColor.opacity(0.22)))
            for edge in [a, b] { context.fill(Path(CGRect(x: edge - 1, y: 0, width: 2, height: size.height)), with: .color(.accentColor)) }
        }
        if duration > 0 {
            let x = size.width * playedFraction
            context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.primary))
        }
    }
}
