import SwiftUI

/// The meeting notes beside the recorder: the text, and a footer with the file, the paragraph and the buttons.
struct NotesPanel: View {
    let store: NotesStore

    var body: some View {
        VStack(spacing: 0) {
            Label("Meeting Notes", systemImage: "note.text")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            NotesTextView(mode: .editing(store))
                .overlay {
                    if store.text.isEmpty {
                        Text("Write what you want to cover, or open notes you already have. They stay beside you while you record.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .padding(32).allowsHitTesting(false)
                    }
                }
            Divider()
            HStack(spacing: 4) {
                Text(store.url?.lastPathComponent ?? "")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(store.url?.path ?? "")
                Spacer(minLength: 8)
                if let position = store.position {
                    Text("\(position.index) / \(position.count)")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Paragraph \(position.index) of \(position.count)"))
                }
                Button { store.jump(forward: false) } label: { Label("Previous Paragraph", systemImage: "chevron.up") }
                    .help("Previous paragraph (⌘[)")
                Button { store.jump(forward: true) } label: { Label("Next Paragraph", systemImage: "chevron.down") }
                    .help("Next paragraph (⌘])")
                Button { store.close() } label: { Label("Close the Meeting Notes", systemImage: "xmark") }
                    .help("Close the meeting notes")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .alert("Something went wrong", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }
}
