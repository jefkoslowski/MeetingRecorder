import SwiftUI

/// A live level wave: mirrored bars, newest at the right. Decorative to
/// VoiceOver; the input's name and state carry the meaning.
struct WaveView: View {
    let history: [Double]
    var tint: Color = .accentColor
    var frozen = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            let values = history
            let step = size.width / CGFloat(values.count)
            let width = max(1, step * 0.6)
            for (i, v) in values.enumerated() {
                let h = max(2, CGFloat(v) * size.height)
                let rect = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: width, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(tint.opacity(frozen ? (contrast == .increased ? 0.7 : 0.4) : 1.0)))
            }
        }
        .accessibilityHidden(true)
    }
}
