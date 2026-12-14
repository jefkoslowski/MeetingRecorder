import SwiftUI

/// The About window: the icon, the wordmark, the version and where the app comes from.
struct AboutView: View {
    private static let info = Bundle.main.infoDictionary
    private let version = Self.info?["CFBundleShortVersionString"] as? String ?? "?"
    private let build = Self.info?["CFBundleVersion"] as? String ?? "?"

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            // The asset has a light and a dark drawing; its accessibility label is the app name because the drawing is text.
            Image("Wordmark")
                .resizable()
                .scaledToFit()
                .frame(height: 30)
                .accessibilityLabel("Meeting Recorder")
            Text("Version \(version) (\(build))")
                .foregroundStyle(.secondary)
            Text("Based on omarchy-meeting-recorder by Jankees van Woezik")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let copyright = Self.info?["NSHumanReadableCopyright"] as? String {
                Text(verbatim: copyright)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: CodeSigning.aboutLine)
                .font(.caption)
                .foregroundStyle(.secondary)
            AboutActions()
        }
        .font(.callout)
        .padding(.horizontal, 32)
        .padding(.vertical, 28)
        .frame(width: 440)
    }
}

/// The row of buttons below the credit. Check for Updates… appears only in a release build, which holds an update address;
/// a build from source never looks for updates.
struct AboutActions: View {
    @Environment(\.openWindow) private var openWindow
    @State private var showingLicenses = false
    @Bindable private var updater = Updater.shared

    var body: some View {
        HStack {
            Button("Licenses…") { showingLicenses = true }
            Button { openWindow(id: "support") } label: { Label("Support…", systemImage: "heart") }
            if updater.isConfigured {
                Button("Check for Updates…") { Task { await updater.checkNow() } }
                    .disabled(updater.isBusy)
            }
        }
        .sheet(isPresented: $showingLicenses) { LicensesSheet() }
    }
}
