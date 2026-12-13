import AppKit
import SwiftUI

/// The text of meeting notes. While editing, the paragraph with the cursor is lit, the others are dimmed,
/// and the lit one is kept in the middle of the panel. Which paragraph that is comes from the core.
struct NotesTextView: NSViewRepresentable {
    /// Editable notes are the ones beside the recorder, saved to `store`; read-only ones are a meeting's copy.
    enum Mode { case editing(NotesStore), reading(String) }
    let mode: Mode

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NotesScrollView {
        let scroll = NotesScrollView()
        let coordinator = context.coordinator
        coordinator.scroll = scroll
        scroll.text.delegate = coordinator
        scroll.text.onPressEnd = { [weak coordinator] in coordinator?.recenter(animated: true) }
        if case .editing(let store) = mode {
            coordinator.store = store
            scroll.text.isEditable = true
            scroll.text.string = store.text
            scroll.text.undoManager?.removeAllActions()
            coordinator.loaded = store.loadCount
            store.jumper = { [weak coordinator] forward in coordinator?.jump(forward: forward) }
        } else if case .reading(let text) = mode {
            // Before the text is set: setting it moves the selection, which would light a paragraph.
            scroll.lights = false
            // A meeting's copy is read beside the transcript, in the size of body text.
            scroll.text.font = .preferredFont(forTextStyle: .body)
            scroll.text.isEditable = false
            scroll.text.string = text
        }
        DispatchQueue.main.async {
            coordinator.highlight(animated: false)
            // Opening notes means writing or reading them: the cursor goes in, so typing does not land in another field.
            if scroll.text.isEditable { scroll.window?.makeFirstResponder(scroll.text) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NotesScrollView, context: Context) {
        let coordinator = context.coordinator
        switch mode {
        case .editing(let store):
            if coordinator.loaded != store.loadCount {
                coordinator.loaded = store.loadCount
                scroll.text.string = store.text
                scroll.text.setSelectedRange(NSRange(location: 0, length: 0))
                scroll.text.undoManager?.removeAllActions()
                coordinator.highlight(animated: false)
                scroll.window?.makeFirstResponder(scroll.text)
            }
        case .reading(let text):
            if scroll.text.string != text { scroll.text.string = text }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var scroll: NotesScrollView?
        var store: NotesStore?
        var loaded = 0
        /// The paragraph lit last, to scroll only when the cursor moves to another one.
        private var lit: Int?

        func textDidChange(_ notification: Notification) {
            guard let text = scroll?.text else { return }
            store?.edited(text.string)
            highlight(animated: true)
        }

        func textViewDidChangeSelection(_ notification: Notification) { highlight(animated: true) }

        func highlight(animated: Bool) {
            guard let scroll, scroll.lights else { return }
            let state = scroll.light()
            store?.setPosition(state.lit.map { ($0 + 1, state.paragraphs.count) })
            if state.lit != lit {
                lit = state.lit
                if scroll.text.isPressing { scroll.text.scrollWaiting = true } else { scroll.centerLit(animated: animated) }
            }
        }

        func recenter(animated: Bool) { scroll?.centerLit(animated: animated) }

        /// Moves the cursor to the start of the next or previous paragraph; lighting it scrolls it to the middle.
        func jump(forward: Bool) {
            guard let scroll else { return }
            let text = scroll.text
            guard let target = Core.notesJump(text.string, cursor: text.selectedRange().location, forward: forward) else { return }
            let before = text.selectedRange().location
            text.setSelectedRange(NSRange(location: target, length: 0))
            if before == target { scroll.centerLit(animated: true) }
        }
    }
}

/// A text view that tells when a mouse press ends: scrolling under the pointer during one would turn a click into a selection.
final class NotesNSTextView: NSTextView {
    private(set) var isPressing = false
    var scrollWaiting = false
    var onPressEnd: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        isPressing = true
        super.mouseDown(with: event)
        isPressing = false
        if scrollWaiting {
            scrollWaiting = false
            onPressEnd?()
        }
    }
}

final class NotesScrollView: NSScrollView {
    let text: NotesNSTextView
    /// False for a meeting's read-only copy, which has no cursor to light.
    var lights = true
    private static let column: CGFloat = 640
    private var lastSize = NSSize.zero

    init() {
        let storage = NSTextStorage()
        // TextKit 1: the dimming is a temporary attribute of the layout manager, which leaves the text, and its undo, alone.
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        text = NotesNSTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        text.isRichText = false
        text.allowsUndo = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.font = .systemFont(ofSize: 17)
        text.textColor = .labelColor
        text.drawsBackground = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.defaultParagraphStyle = {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 4
            style.paragraphSpacing = 4
            return style
        }()
        text.setAccessibilityLabel(String(localized: "Meeting notes"))
        documentView = text
        hasVerticalScroller = true
        drawsBackground = false
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        guard contentSize != lastSize else { return }
        lastSize = contentSize
        // A column in the middle, however wide the panel; room above the first paragraph and below the last so both can sit in the middle.
        let side = max(24, (contentSize.width - Self.column) / 2)
        text.textContainerInset = NSSize(width: side, height: lights ? contentSize.height * 0.45 : 16)
        DispatchQueue.main.async { [weak self] in self?.centerLit(animated: false) }
    }

    /// The paragraphs and the one with the cursor; the others are dimmed.
    func light() -> Core.NotesState {
        let state = Core.notesLit(text.string, cursor: text.selectedRange().location)
        guard let layout = text.layoutManager else { return state }
        let all = NSRange(location: 0, length: (text.string as NSString).length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        guard let index = state.lit, let range = state.range(index) else { return state }
        let dim = NSColor.labelColor.withAlphaComponent(0.28)
        let before = NSRange(location: 0, length: range.location)
        let after = NSRange(location: NSMaxRange(range), length: all.length - NSMaxRange(range))
        for part in [before, after] where part.length > 0 { layout.addTemporaryAttribute(.foregroundColor, value: dim, forCharacterRange: part) }
        return state
    }

    /// Scrolls the lit paragraph to the middle of the panel; without animation when Reduce Motion is on.
    func centerLit(animated: Bool) {
        guard lights, let layout = text.layoutManager, let container = text.textContainer else { return }
        let state = Core.notesLit(text.string, cursor: text.selectedRange().location)
        guard let index = state.lit, let range = state.range(index) else { return }
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        let visible = contentView.bounds.height
        let highest = max(0, text.frame.height - visible)
        let y = min(max(rect.midY - visible / 2, 0), highest)
        let target = NSPoint(x: 0, y: y)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                contentView.animator().setBoundsOrigin(target)
            }
        } else {
            contentView.setBoundsOrigin(target)
        }
        reflectScrolledClipView(contentView)
    }
}
