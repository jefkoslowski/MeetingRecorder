import SwiftUI

/// The player's waveform: the microphone above the centre line, the Mac's audio below it. A click seeks;
/// a drag selects a range to save as a new meeting. Meetings with one mixed file mirror it on both sides.
struct MeetingWaveform: View {
    let micPeaks: [Float]
    let computerPeaks: [Float]
    let mixPeaks: [Float]
    let duration: Double
    let position: Double
    var chapters: [Core.Chapter] = []
    /// Microphone and computer audio on their own lanes; false mirrors one file on both sides in one color.
    var twoLanes = true
    @Binding var selection: ClosedRange<Double>?
    let onSeek: (Double) -> Void

    @State private var dragStart: Double?
    /// The chapter marker under the pointer, whose title is shown above the waveform.
    @State private var hovered: (chapter: Core.Chapter, x: CGFloat)?
    /// A press focuses the view for the arrow keys but draws no ring: the ring is for keyboard focus.
    @FocusState private var focused: Bool
    @State private var pointerFocus = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var upper: [Float] { micPeaks.isEmpty ? mixPeaks : micPeaks }
    private var lower: [Float] { computerPeaks.isEmpty ? mixPeaks : computerPeaks }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            Canvas { context, size in
                draw(&context, size: size)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = marker(near: point.x, width: width)
                case .ended: hovered = nil
                }
            }
            .overlay {
                if let hovered {
                    // The label starts at the marker and grows away from the nearer edge, so it stays inside the waveform.
                    let right = hovered.x > width / 2
                    Text(hovered.chapter.title)
                        .font(.caption).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize()
                        .padding(right ? .trailing : .leading, max(right ? width - hovered.x : hovered.x, 0))
                        .padding(.top, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .topTrailing : .topLeading)
                        .allowsHitTesting(false)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        pointerFocus = true
                        let start = time(at: value.startLocation.x, width: width)
                        guard abs(value.translation.width) >= 4 else { return }
                        dragStart = start
                        let end = time(at: value.location.x, width: width)
                        selection = min(start, end)...max(start, end)
                    }
                    .onEnded { value in
                        // A press that did not take focus must not hide the ring for a later Tab.
                        defer { dragStart = nil; Task { @MainActor in if !focused { pointerFocus = false } } }
                        if abs(value.translation.width) < 4 {
                            selection = nil
                            onSeek(time(at: value.location.x, width: width))
                        }
                    }
            )
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .overlay {
            if focused && !pointerFocus { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false) }
        }
        .onChange(of: focused) { _, now in if !now { pointerFocus = false } }
        // Arrows move the playhead; Shift with an arrow stretches a range from the playhead, the keyboard's way to the
        // range a drag selects. Escape clears it.
        .onKeyPress(keys: [.leftArrow]) { press in
            pointerFocus = false
            if press.modifiers.contains(.shift) { extendSelection(by: -5) } else { onSeek(max(position - 5, 0)) }
            return .handled
        }
        .onKeyPress(keys: [.rightArrow]) { press in
            pointerFocus = false
            if press.modifiers.contains(.shift) { extendSelection(by: 5) } else { onSeek(min(position + 5, duration)) }
            return .handled
        }
        .onKeyPress(.escape) { guard selection != nil else { return .ignored }; selection = nil; return .handled }
        // A slider for assistive technology: the playhead is its value, and the range has actions of its own.
        .accessibilityRepresentation {
            Slider(value: Binding(get: { min(max(position, 0), max(duration, 1)) }, set: { onSeek($0) }), in: 0...max(duration, 1), step: 5)
                .accessibilityLabel("Waveform")
                .accessibilityHint("Adjust to move 5 seconds. Left and right arrow keys also move; Shift with an arrow selects a range.")
                .accessibilityValue(Text(valueText))
                .accessibilityAction(named: "Start range at playhead") { setRange(start: position) }
                .accessibilityAction(named: "End range at playhead") { setRange(end: position) }
                .accessibilityAction(named: "Clear range") { selection = nil }
        }
    }

    private var valueText: String {
        let spot = "\(Core.formatElapsed(Int(position))) of \(Core.formatElapsed(Int(duration)))"
        guard let selection else { return spot }
        return String(localized: "\(spot), range \(Core.formatElapsed(Int(selection.lowerBound))) to \(Core.formatElapsed(Int(selection.upperBound))) selected")
    }

    /// The edge of the range that Shift-arrows move; the other edge stays where the range began.
    @State private var keyRange: (anchor: Double, edge: Double)?

    private func extendSelection(by delta: Double) {
        var range = keyRange ?? (anchor: position, edge: position)
        // A range made another way (a drag, the actions) starts a new keyboard range at the playhead.
        if let selection, keyRange.map({ min($0.anchor, $0.edge)...max($0.anchor, $0.edge) }) != selection { range = (anchor: position, edge: position) }
        else if selection == nil { range = (anchor: position, edge: position) }
        range.edge = min(max(range.edge + delta, 0), duration)
        keyRange = range
        selection = min(range.anchor, range.edge)...max(range.anchor, range.edge)
        onSeek(range.edge)
    }

    private func setRange(start: Double? = nil, end: Double? = nil) {
        let a = start ?? selection?.lowerBound ?? 0, b = end ?? selection?.upperBound ?? duration
        selection = min(a, b)...max(a, b)
    }

    /// The chapter whose marker is within a few points of `x`.
    private func marker(near x: CGFloat, width: CGFloat) -> (chapter: Core.Chapter, x: CGFloat)? {
        guard duration > 0 else { return nil }
        return chapters
            .map { (chapter: $0, x: width * CGFloat(Double($0.startMs) / 1000 / duration)) }
            .filter { abs($0.x - x) <= 6 }
            .min { abs($0.x - x) < abs($1.x - x) }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        duration * Double(min(max(x / width, 0), 1))
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        let mid = size.height / 2
        let barWidth: CGFloat = 2, gap: CGFloat = 1
        let columns = max(Int(size.width / (barWidth + gap)), 1)
        let more = contrast == .increased
        let unplayed = Color.secondary.opacity(more ? 0.95 : (scheme == .dark ? 0.55 : 0.5))
        let playedFraction = duration > 0 ? CGFloat(position / duration) : 0
        let micColumns = Core.peakColumns(upper, from: 0, to: 1, columns: columns)
        let macColumns = Core.peakColumns(lower, from: 0, to: 1, columns: columns)
        for i in 0..<columns {
            let x = CGFloat(i) * (barWidth + gap)
            let played = (x + barWidth) / size.width <= playedFraction
            let up = max(CGFloat(Core.meterLevel(peak: micColumns[i])) * (mid - 2), 1)
            let down = max(CGFloat(Core.meterLevel(peak: macColumns[i])) * (mid - 2), 1)
            context.fill(Path(roundedRect: CGRect(x: x, y: mid - up, width: barWidth, height: up), cornerRadius: 1), with: .color(played ? .accentColor : unplayed))
            context.fill(Path(roundedRect: CGRect(x: x, y: mid, width: barWidth, height: down), cornerRadius: 1), with: .color(played ? (twoLanes ? .orange : .accentColor) : unplayed.opacity(0.8)))
        }
        context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: .color(.primary.opacity(more ? 0.8 : 0.35)))
        if let selection, duration > 0 {
            let a = size.width * CGFloat(selection.lowerBound / duration), b = size.width * CGFloat(selection.upperBound / duration)
            context.fill(Path(CGRect(x: a, y: 0, width: max(b - a, 1), height: size.height)), with: .color(.accentColor.opacity(more ? 0.4 : 0.22)))
            for edge in [a, b] { context.fill(Path(CGRect(x: edge - 1, y: 0, width: 2, height: size.height)), with: .color(.accentColor)) }
        }
        if duration > 0 {
            for chapter in chapters {
                let x = size.width * CGFloat(Double(chapter.startMs) / 1000 / duration)
                context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.primary.opacity(more ? 0.7 : 0.25)))
                var flag = Path()
                flag.move(to: CGPoint(x: x - 4, y: 0)); flag.addLine(to: CGPoint(x: x + 4, y: 0)); flag.addLine(to: CGPoint(x: x, y: 6)); flag.closeSubpath()
                context.fill(flag, with: .color(.primary.opacity(0.6)))
            }
            let x = size.width * playedFraction
            context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.primary))
        }
    }
}
