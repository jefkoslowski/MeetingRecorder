import AppKit
import SwiftUI

/// The Support window: one grouped list of the ways to give.
struct SupportView: View {
    let pix: PixOffer?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Image(systemName: "heart")
                    .font(.system(size: 22))
                    .foregroundStyle(.pink)
                    .accessibilityHidden(true)
                Text("Meeting Recorder is free and open source. If it saves you time, you can support its development.")
                    .font(.callout.weight(.medium))
                Text("Links open in your browser. Meeting Recorder sends nothing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            // A grouped list drawn by hand: a Form has no height of its own, and the window is sized to its content.
            VStack(spacing: 0) {
                row("GitHub Sponsors", detail: "Any amount, monthly or one-time, by card.", button: "Sponsor on GitHub") { SupportOffer.open(SupportOffer.sponsors) }
                Divider().padding(.leading, 14)
                row("Ko-fi", detail: "Any amount, monthly or one-time, by card or PayPal.", button: "Give on Ko-fi") { SupportOffer.open(SupportOffer.kofi) }
                if let pix {
                    Divider().padding(.leading, 14)
                    PixRow(pix: pix, scale: displayScale)
                }
            }
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 22)
        .frame(width: 420)
    }

    private func row(_ title: LocalizedStringKey, detail: LocalizedStringKey, button: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(button, action: action)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }
}

/// Pix: the code drawn here, the key under it, and a button that copies the code for a bank app's "Pix Copia e Cola".
private struct PixRow: View {
    let pix: PixOffer
    let scale: CGFloat
    @State private var copied = false
    @State private var reset: Task<Void, Never>?

    /// How long Copy Pix code reads Copied before it returns.
    static let copiedFor: Duration = .milliseconds(1_500)

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Pix").fontWeight(.medium)
                        Text("BRAZIL")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.green.opacity(0.16), in: .rect(cornerRadius: 4))
                    }
                    Text("Any amount, from any Brazilian bank.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(copied ? "Copied" : "Copy Pix code", action: copy)
            }
            VStack(spacing: 8) {
                // White in both appearances: a bank app cannot scan a code whose modules follow a dark window.
                Group {
                    if let image = QRImage.make(payload: pix.payload, points: 150, scale: scale) {
                        Image(nsImage: image).interpolation(.none)
                    } else {
                        Color.clear.frame(width: 150, height: 150)
                    }
                }
                .padding(13)
                .background(.white, in: .rect(cornerRadius: 12))
                .accessibilityLabel("Pix QR code")
                Text(pix.key)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityLabel("Pix key")
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 16)
    }

    /// A second press starts the moment again.
    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pix.payload, forType: .string)
        copied = true
        reset?.cancel()
        reset = Task {
            try? await Task.sleep(for: Self.copiedFor)
            if !Task.isCancelled { copied = false }
        }
    }
}

/// Lets code outside a view (the reminder) open the Support window; the menu bar item, which lives for the whole run, sets it.
@MainActor
final class SupportRouter {
    static let shared = SupportRouter()
    var open: (() -> Void)?
    func show() { NSApp.activate(); open?() }
}

/// The menu item and the About button share this label: the heart is a symbol, never an emoji.
struct SupportLabel: View {
    var body: some View {
        Label("Support Meeting Recorder…", systemImage: "heart")
    }
}

/// "Support Meeting Recorder…" in the app menu, after Settings…, before Services.
struct SupportCommand: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .systemServices) {
            Button { NSApp.activate(); openWindow(id: "support") } label: { SupportLabel() }
        }
    }
}
