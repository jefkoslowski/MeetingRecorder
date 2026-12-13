import CWhisper
import Foundation

/// whisper.cpp through its C API, on the GPU through Metal. Greedy decoding with token times aligned on the model's
/// attention heads (DTW), as the original does: plain token times drift by up to a second, too much to tell where one
/// speaker takes over.
final class WhisperEngine: SpeechEngine, @unchecked Sendable {
    private let model: Core.WhisperModel
    private var context: OpaquePointer?
    private let lock = NSLock()

    init(model: Core.WhisperModel) {
        self.model = model
        Self.registry.lock.lock()
        Self.registry.engines.removeAll { $0.engine == nil }
        Self.registry.engines.append(Weak(self))
        Self.registry.lock.unlock()
    }
    deinit { releaseSync() }

    /// ggml's Metal device aborts the process at exit while a context is still alive, so every context is freed
    /// after each transcription and before the app or the command line quits.
    func releaseSync() {
        lock.lock(); defer { lock.unlock() }
        if let context {
            autoreleasepool { whisper_free(context) }
        }
        context = nil
    }

    func release() async {
        await Task.detached(priority: .utility) { [self] in releaseSync() }.value
    }

    static func releaseAll() {
        registry.lock.lock()
        let live = registry.engines.compactMap(\.engine)
        registry.engines.removeAll()
        registry.lock.unlock()
        live.forEach { $0.releaseSync() }
    }

    private struct Weak { weak var engine: WhisperEngine?; init(_ engine: WhisperEngine) { self.engine = engine } }
    private final class Registry: @unchecked Sendable { let lock = NSLock(); var engines: [Weak] = [] }
    private static let registry = Registry()

    func prepare(language: String, progress: @escaping @Sendable (Double?) -> Void) async throws {
        if language != "auto", model.englishOnly, language != "en" {
            throw TranscriptionError.unsupportedLanguage(engine: "Whisper \(model.name)", language: language)
        }
        if !ModelStore.isInstalled(model) {
            try await ModelStore.download(model, progress: { progress($0) })
        }
        progress(nil)
        try await Task.detached(priority: .userInitiated) { [self] in try load() }.value
    }

    private func load() throws {
        lock.lock(); defer { lock.unlock() }
        if context != nil { return }
        var params = whisper_context_default_params()
        params.use_gpu = true
        if let preset = Self.preset(model.aheads) {
            // DTW is switched off by whisper.cpp while flash attention is on, which is its default.
            params.flash_attn = false
            params.dtw_token_timestamps = true
            params.dtw_aheads_preset = preset
        }
        let loaded = autoreleasepool {
            whisper_init_from_file_with_params(ModelStore.path(of: model).path, params)
        }
        guard let loaded else {
            throw TranscriptionError.failed(String(localized: "The model could not be loaded: \(ModelStore.path(of: model).lastPathComponent)"))
        }
        context = loaded
    }

    private static func preset(_ name: String) -> whisper_alignment_heads_preset? {
        switch name {
        case "TINY": WHISPER_AHEADS_TINY
        case "TINY_EN": WHISPER_AHEADS_TINY_EN
        case "BASE": WHISPER_AHEADS_BASE
        case "BASE_EN": WHISPER_AHEADS_BASE_EN
        case "SMALL": WHISPER_AHEADS_SMALL
        case "SMALL_EN": WHISPER_AHEADS_SMALL_EN
        case "MEDIUM": WHISPER_AHEADS_MEDIUM
        case "MEDIUM_EN": WHISPER_AHEADS_MEDIUM_EN
        case "LARGE_V3": WHISPER_AHEADS_LARGE_V3
        case "LARGE_V3_TURBO": WHISPER_AHEADS_LARGE_V3_TURBO
        default: nil
        }
    }

    /// What the C callbacks reach: whisper.cpp keeps a raw pointer to it for the length of `whisper_full`.
    private final class Callbacks {
        let onLine: @Sendable (EngineLine) -> Void
        let progress: @Sendable (Double) -> Void
        var context: OpaquePointer?
        init(onLine: @escaping @Sendable (EngineLine) -> Void, progress: @escaping @Sendable (Double) -> Void) { self.onLine = onLine; self.progress = progress }
    }

    func run(audio: [Float], language: String, onLine: @escaping @Sendable (EngineLine) -> Void, progress: @escaping @Sendable (Double) -> Void) async throws -> EngineResult {
        let callbacks = Callbacks(onLine: onLine, progress: progress)
        let box = Unmanaged.passRetained(callbacks)
        defer { box.release() }
        let cancelled = CancelFlag()
        return try await withTaskCancellationHandler {
            // whisper_full is blocking C; the context and raw pointers are only used under `lock`.
            let handles = UncheckedBox(box: box)
            return try await Task.detached(priority: .userInitiated) { [self] in
                try lockedRun(audio: audio, language: language, box: handles.box, cancelled: cancelled)
            }.value
        } onCancel: { cancelled.set() }
    }

    private struct UncheckedBox: @unchecked Sendable {
        let box: Unmanaged<Callbacks>
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    private func lockedRun(audio: [Float], language: String, box: Unmanaged<Callbacks>, cancelled: CancelFlag) throws -> EngineResult {
        lock.lock(); defer { lock.unlock() }
        guard let context else { throw TranscriptionError.failed("The model is not loaded.") }
        box.takeUnretainedValue().context = context
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(min(16, max(4, ProcessInfo.processInfo.activeProcessorCount)))
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.no_speech_thold = 0.6
        // Word times, so a segment can be split where the speaker changes.
        params.token_timestamps = true
        params.split_on_word = true
        params.detect_language = false
        params.progress_callback_user_data = box.toOpaque()
        params.progress_callback = { _, _, percent, user in
            guard let user else { return }
            Unmanaged<Callbacks>.fromOpaque(user).takeUnretainedValue().progress(Double(max(0, min(100, percent))) / 100)
        }
        params.new_segment_callback_user_data = box.toOpaque()
        params.new_segment_callback = { ctx, _, count, user in
            guard let ctx, let user else { return }
            let callbacks = Unmanaged<Callbacks>.fromOpaque(user).takeUnretainedValue()
            let total = whisper_full_n_segments(ctx)
            for i in max(0, total - count)..<total {
                guard let cText = whisper_full_get_segment_text(ctx, i) else { continue }
                callbacks.onLine(EngineLine(startMs: whisper_full_get_segment_t0(ctx, i) * 10, endMs: whisper_full_get_segment_t1(ctx, i) * 10, text: String(cString: cText)))
            }
        }
        params.abort_callback_user_data = Unmanaged.passUnretained(cancelled).toOpaque()
        params.abort_callback = { user in
            guard let user else { return false }
            return Unmanaged<CancelFlag>.fromOpaque(user).takeUnretainedValue().isSet
        }
        let status: Int32 = language.withCString { cLanguage in
            params.language = cLanguage
            return audio.withUnsafeBufferPointer { whisper_full(context, params, $0.baseAddress, Int32($0.count)) }
        }
        if cancelled.isSet { throw TranscriptionError.cancelled }
        guard status == 0 else { throw TranscriptionError.failed(String(localized: "The speech model failed (code \(status)).")) }

        let detected = whisper_lang_str(whisper_full_lang_id(context)).map { String(cString: $0) }
        let eot = whisper_token_eot(context)
        var words: [Core.EngineWord] = []
        for segment in 0..<whisper_full_n_segments(context) {
            let noSpeech = whisper_full_get_segment_no_speech_prob(context, segment)
            // Bytes first: a character can be split over two tokens.
            var current: (bytes: [UInt8], start: Int64, end: Int64)?
            func flush() {
                guard let c = current else { return }
                current = nil
                let text = String(decoding: c.bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { words.append(Core.EngineWord(text: text, startMs: c.start, endMs: c.end, noSpeech: noSpeech, segment: Int(segment))) }
            }
            for t in 0..<whisper_full_n_tokens(context, segment) {
                let data = whisper_full_get_token_data(context, segment, t)
                if data.id >= eot { continue }  // timestamps and other special tokens
                guard let cText = whisper_full_get_token_text(context, segment, t) else { continue }
                let bytes = Array(UnsafeBufferPointer(start: UnsafeRawPointer(cText).assumingMemoryBound(to: UInt8.self), count: strlen(cText)))
                // DTW gives one moment per token; fall back to the plain times.
                let (t0, t1): (Int64, Int64) = data.t_dtw >= 0 ? (data.t_dtw * 10, data.t_dtw * 10) : (data.t0 * 10, data.t1 * 10)
                if current != nil, bytes.first != UInt8(ascii: " ") {
                    current!.bytes.append(contentsOf: bytes)
                    current!.end = max(current!.end, t1)
                } else {
                    flush()
                    current = (bytes, t0, t1)
                }
            }
            flush()
        }
        return EngineResult(words: words, language: detected)
    }
}
