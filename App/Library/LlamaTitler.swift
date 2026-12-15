import CLlama
import Foundation

/// The chapters model, run by llama.cpp on this Mac (on the GPU through Metal). It reads one part of a transcript and
/// writes a short title; nothing is sent anywhere, and the app links no code that could send it. Greedy sampling, so the
/// same part gives the same title.
final class LlamaTitler: Core.ChapterTitler, @unchecked Sendable {
    /// The longest answer, in tokens: a title of 6 words fits in far fewer.
    private static let maxAnswerTokens = 40
    private static let batchSize = 512

    enum LoadError: LocalizedError {
        case model, context
        var errorDescription: String? {
            switch self {
            case .model: String(localized: "The chapters model could not be loaded. Download it again from Settings.")
            case .context: String(localized: "There is not enough memory to run the chapters model.")
            }
        }
    }

    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private let lock = NSLock()
    private let contextTokens: Int

    /// ggml's Metal device aborts the process at exit while a model is alive, so the live one is freed at quit,
    /// as the whisper contexts are.
    private static let live = LiveBox()
    private final class LiveBox: @unchecked Sendable { let lock = NSLock(); var titlers: [Weak] = [] }
    private struct Weak { weak var titler: LlamaTitler? }

    /// llama.cpp's own log is silenced (it is a progress log for a command line), once, before any model loads.
    private static let backend: Void = {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()
    private static func initializeBackend() { _ = backend }

    init(file: URL, contextTokens: Int) throws {
        self.contextTokens = contextTokens
        Self.initializeBackend()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 99
        guard let model = llama_model_load_from_file(file.path, modelParams) else { throw LoadError.model }
        var contextParams = llama_context_default_params()
        contextParams.n_ctx = UInt32(contextTokens)
        contextParams.n_batch = UInt32(Self.batchSize)
        contextParams.n_ubatch = UInt32(Self.batchSize)
        guard let context = llama_init_from_model(model, contextParams) else {
            llama_model_free(model)
            throw LoadError.context
        }
        self.model = model
        self.context = context
        let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        self.sampler = sampler
        Self.live.lock.lock()
        Self.live.titlers.removeAll { $0.titler == nil }
        Self.live.titlers.append(Weak(titler: self))
        Self.live.lock.unlock()
    }

    deinit { close() }

    func close() {
        lock.lock(); defer { lock.unlock() }
        if let sampler { llama_sampler_free(sampler) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        sampler = nil; context = nil; model = nil
    }

    static func releaseAll() {
        live.lock.lock()
        let titlers = live.titlers.compactMap(\.titler)
        live.titlers.removeAll()
        live.lock.unlock()
        titlers.forEach { $0.close() }
    }

    func answer(_ prompt: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let model, let context, let sampler, let vocab = llama_model_get_vocab(model) else { return nil }
        llama_memory_clear(llama_get_memory(context), true)
        llama_sampler_reset(sampler)
        // A part the core sized by bytes can still hold more tokens than the context in a script the model reads poorly;
        // the transcript is cut from its end until it fits, so the title is made from the start of the part.
        var text = prompt
        var tokens: [llama_token] = []
        while true {
            let utf8 = Array(text.utf8)
            // A token is at least a byte, so the byte count bounds the buffer.
            tokens = [llama_token](repeating: 0, count: utf8.count + 8)
            let count = Int(llama_tokenize(vocab, text, Int32(utf8.count), &tokens, Int32(tokens.count), false, true))
            if count > 0 && count + Self.maxAnswerTokens <= contextTokens { tokens.removeLast(tokens.count - count); break }
            guard count != 0, let end = text.range(of: "</transcript>", options: .backwards), let start = text.range(of: "<transcript>\n"),
                  start.upperBound < end.lowerBound else { return nil }
            let body = text[start.upperBound..<end.lowerBound]
            guard body.count > 16 else { return nil }
            text = String(text[..<start.upperBound]) + String(body.prefix(body.count * 3 / 4)) + String(text[end.lowerBound...])
        }
        let count = tokens.count
        guard let batch = llama_batch_ext_init(context) else { return nil }
        defer { llama_batch_ext_free(batch) }

        var position: llama_pos = 0
        /// Feeds tokens at consecutive positions, asking for the logits of the last one.
        func feed(_ chunk: ArraySlice<llama_token>) -> Bool {
            llama_batch_ext_clear(batch)
            for token in chunk {
                let index = llama_batch_ext_add_token(batch, 0, token)
                guard index >= 0 else { return false }
                var at = position
                llama_batch_ext_set_pos(batch, index, &at)
                position += 1
            }
            llama_batch_ext_set_output_logits(batch, Int32(chunk.count - 1), true)
            return llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0
        }
        var fed = 0
        while fed < count {
            let end = min(fed + Self.batchSize, count)
            guard feed(tokens[fed..<end]) else { return nil }
            fed = end
        }
        var bytes: [UInt8] = []
        for _ in 0..<Self.maxAnswerTokens {
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            var piece = [CChar](repeating: 0, count: 64)
            let length = Int(llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false))
            if length > 0 { bytes.append(contentsOf: piece[0..<length].map { UInt8(bitPattern: $0) }) }
            guard feed([token][...]) else { return nil }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
