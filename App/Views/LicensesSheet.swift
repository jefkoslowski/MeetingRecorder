import SwiftUI

/// The sheet behind Licenses… in the About window: Meeting Recorder's own license, the original project's notice, and
/// the notices of the libraries and models, as text you can select and copy.
struct LicensesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var texts: LicenseTexts?
    @State private var shown = Shown.license

    enum Shown: String, CaseIterable, Identifiable {
        case license, original, libraries
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .license: "License"
            case .original: "Original project"
            case .libraries: "Libraries and models"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Meeting Recorder is free software: you can share and change it under the GNU General Public License, version 3 or any later version. It comes with no warranty.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Whose license to show", selection: $shown) {
                ForEach(Shown.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Whose license to show")
            SelectableText(text: text(for: shown), label: label(for: shown))
                .overlay { if texts == nil { ProgressView() } }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 620, minHeight: 480, idealHeight: 520)
        .task {
            // Reading the files is off the main thread: the notices run to a hundred kilobytes.
            texts = await Task.detached { LicenseTexts.loadFromBundle() }.value
        }
    }

    private func text(for shown: Shown) -> String {
        guard let texts else { return "" }
        switch shown {
        case .license: return texts.license
        case .original: return texts.original
        case .libraries: return texts.libraries
        }
    }

    private func label(for shown: Shown) -> String {
        switch shown {
        case .license: String(localized: "Meeting Recorder's license, the GNU General Public License, version 3")
        case .original: String(localized: "The original project's license")
        case .libraries: String(localized: "Licenses of the libraries built into Meeting Recorder, and the models it downloads")
        }
    }
}

/// Read-only selectable text in a scroll view. TextKit 1, because TextKit 2 estimates the height of text it has not drawn
/// yet, and the scroller of a hundred-kilobyte notice file would jump.
private struct SelectableText: NSViewRepresentable {
    let text: String
    let label: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .lineBorder
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.setAccessibilityLabel(label)
        if view.string != text {
            view.string = text
            view.scrollToBeginningOfDocument(nil)
        }
    }
}
