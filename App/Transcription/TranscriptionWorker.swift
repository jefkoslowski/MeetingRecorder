import Darwin
import FluidAudio
import Foundation

/// Runs transcription and Core ML model downloads in a short-lived child instance of the app executable
/// (before AppKit/SwiftUI starts, so no Dock icon appears). When the child exits, macOS reclaims 100% of
/// Metal, Core ML, Neural Engine, and deferred-reclaim malloc memory immediately.
enum TranscriptionWorker {
    static let transcribeCommand = "transcribe-worker"
    static let downloadParakeetCommand = "download-parakeet-worker"
    static let chaptersCommand = "chapters-worker"

    private static let workerCommands: Set<String> = [transcribeCommand, downloadParakeetCommand, chaptersCommand]

    /// True when this process itself was launched as a headless worker or CLI invocation.
    static var isWorkerOrCLI: Bool {
        let args = CommandLine.arguments
        return args.count > 1 && (workerCommands.contains(args[1]) || TranscriptionCommandLine.commands.contains(args[1]))
    }

    static var isWorkerCommand: Bool {
        let args = CommandLine.arguments
        return args.count > 1 && workerCommands.contains(args[1])
    }

    static func terminateAll() {
        WorkerProcessRegistry.shared.terminateAll()
    }

    /// Runs transcription in a child worker process and streams stage, progress and live lines back.
    static func transcribe(
        sources: Core.Sources,
        language: String,
        speakers: Int,
        engine kind: Core.EngineKind,
        model: Core.WhisperModel?,
        report: TranscriptionReporter
    ) async throws -> TranscriptionPipeline.Output {
        guard let executable = Bundle.main.executableURL else {
            return try await TranscriptionPipeline.runInProcess(sources: sources, language: language, speakers: speakers, engine: kind, model: model, report: report)
        }
        let wireSource: WorkerRequest.Source
        switch sources {
        case .call(let mic, let computer):
            wireSource = .call(mic: mic?.path, computer: computer?.path)
        case .single(let file):
            wireSource = .single(file.path)
        }
        let request = WorkerRequest(
            source: wireSource,
            language: language,
            speakers: speakers,
            engine: kind.rawValue,
            modelName: model?.name
        )
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)

        let raw: (json: String, language: String)
        do {
            raw = try await WorkerRunner.run(
                executable: executable,
                arguments: [transcribeCommand],
                stdinLine: payload
            ) { event in
                switch event {
                case .stage(let text): report.stage(text)
                case .progress(let value): report.progress(value)
                case .line(let text): report.line(text)
                case .output, .failure: break
                }
            }
        } catch WorkerRunner.RunnerError.cancelled {
            throw TranscriptionError.cancelled
        } catch WorkerRunner.RunnerError.failed(let message) {
            throw TranscriptionError.failed(message)
        }

        struct Decoded: Decodable { var segments: [Core.Segment] }
        let segments = (try? JSONDecoder().decode(Decoded.self, from: Data(raw.json.utf8)))?.segments ?? []
        return TranscriptionPipeline.Output(json: raw.json, segments: segments, language: raw.language)
    }

    /// Downloads and compile-warms Parakeet v3 Core ML bundles inside a short-lived worker so Core ML
    /// compilation caches never stay resident in the GUI app.
    static func downloadParakeet(progress: @escaping @Sendable (Double?) -> Void) async throws {
        guard let executable = Bundle.main.executableURL else {
            _ = try await AsrModels.download(version: .v3, progressHandler: { update in
                if case .compiling = update.phase { progress(nil) } else { progress(update.fractionCompleted) }
            })
            ModelGate.reclaimMemory()
            return
        }
        do {
            _ = try await WorkerRunner.run(
                executable: executable,
                arguments: [downloadParakeetCommand]
            ) { event in
                if case .progress(let fraction) = event { progress(fraction) }
            }
        } catch WorkerRunner.RunnerError.cancelled {
            throw CancellationError()
        } catch WorkerRunner.RunnerError.failed(let message) {
            throw TranscriptionError.failed(message)
        }
    }

    /// Makes a meeting's chapters in a short-lived worker, which loads the chapters model, runs it on this Mac and exits,
    /// so the model's Metal and malloc memory never stays in the app.
    static func makeChapters(of meeting: URL) async throws {
        guard let executable = Bundle.main.executableURL else { throw TranscriptionError.failed(String(localized: "Something went wrong.")) }
        do {
            _ = try await WorkerRunner.run(executable: executable, arguments: [chaptersCommand, meeting.path]) { _ in }
        } catch WorkerRunner.RunnerError.cancelled {
            throw CancellationError()
        } catch WorkerRunner.RunnerError.failed(let message) {
            throw TranscriptionError.failed(message)
        }
    }

    // MARK: Worker entry point (runs before AppKit starts)

    static func runWorkerMain() -> Never {
        // Reserve the original stdout pipe exclusively for NDJSON events; redirect C stdout (whisper.cpp,
        // FluidAudio) to stderr so stray logs can never corrupt event framing.
        let eventFD = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let writer = EventWriter(fd: eventFD)

        let command = CommandLine.arguments[1]
        let requestLine: Data? = command == transcribeCommand ? readFirstStdinLine() : nil
        watchParentExit()

        Task.detached(priority: .userInitiated) {
            let code: Int32
            switch command {
            case transcribeCommand:
                code = await executeTranscribe(requestLine: requestLine, writer: writer)
            case downloadParakeetCommand:
                code = await executeDownloadParakeet(writer: writer)
            case chaptersCommand:
                code = executeChapters(meeting: URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""), writer: writer)
            default:
                code = 2
            }
            WhisperEngine.releaseAll()
            LlamaTitler.releaseAll()
            exit(code)
        }
        dispatchMain()
    }

    private static func executeTranscribe(requestLine: Data?, writer: EventWriter) async -> Int32 {
        guard let requestLine,
              let request = try? JSONDecoder().decode(WorkerRequest.self, from: requestLine),
              let kind = Core.EngineKind(rawValue: request.engine)
        else {
            writer.send(.failure("Invalid transcription worker request."))
            return 2
        }
        let sources: Core.Sources
        switch request.source {
        case .call(let mic, let computer):
            sources = .call(mic: mic.map { URL(fileURLWithPath: $0) }, computer: computer.map { URL(fileURLWithPath: $0) })
        case .single(let path):
            sources = .single(URL(fileURLWithPath: path))
        }
        let model = request.modelName.flatMap { name in Core.whisperModels.first { $0.name == name } }
        let report = TranscriptionReporter(
            stage: { writer.send(.stage($0)) },
            progress: { writer.send(.progress($0)) },
            line: { writer.send(.line($0)) }
        )
        do {
            let out = try await TranscriptionPipeline.runInProcess(
                sources: sources,
                language: request.language,
                speakers: request.speakers,
                engine: kind,
                model: model,
                report: report
            )
            writer.send(.output(json: out.json, language: out.language))
            return 0
        } catch is CancellationError {
            return 1
        } catch TranscriptionError.cancelled {
            return 1
        } catch {
            writer.send(.failure(error.localizedDescription))
            return 1
        }
    }

    private static func executeChapters(meeting: URL, writer: EventWriter) -> Int32 {
        let model = Core.chaptersModel
        do {
            let titler = try LlamaTitler(file: ModelStore.path(of: model), contextTokens: model.contextTokens)
            defer { titler.close() }
            switch Core.makeChapters(of: meeting, titler: titler) {
            case .success:
                writer.send(.output(json: "", language: ""))
                return 0
            case .failure(let error):
                writer.send(.failure(error.localizedDescription))
                return 1
            }
        } catch {
            writer.send(.failure(error.localizedDescription))
            return 1
        }
    }

    private static func executeDownloadParakeet(writer: EventWriter) async -> Int32 {
        do {
            _ = try await AsrModels.download(version: .v3, progressHandler: { update in
                if case .compiling = update.phase { writer.send(.progress(nil)) } else { writer.send(.progress(update.fractionCompleted)) }
            })
            writer.send(.output(json: "", language: ""))
            return 0
        } catch is CancellationError {
            return 1
        } catch {
            writer.send(.failure(error.localizedDescription))
            return 1
        }
    }

    private static func readFirstStdinLine() -> Data? {
        var bytes = Data()
        var byte: UInt8 = 0
        while true {
            let n = Darwin.read(STDIN_FILENO, &byte, 1)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            if byte == 0x0A { break }
            bytes.append(byte)
        }
        return bytes.isEmpty ? nil : bytes
    }

    /// Exits immediately if the parent closes stdin (for example after a crash), preventing orphan workers.
    /// Uses `_exit` so C++ static destructors (ggml's Metal teardown) never run while inference may be mid-call.
    private static func watchParentExit() {
        DispatchQueue.global(qos: .utility).async {
            var buf = [UInt8](repeating: 0, count: 64)
            while true {
                let n = Darwin.read(STDIN_FILENO, &buf, buf.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 {
                    _exit(1)
                }
            }
        }
    }
}

private final class EventWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle

    init(fd: Int32) {
        self.handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func send(_ event: WorkerEvent) {
        guard let data = WorkerEvent.encodeLine(event) else { return }
        lock.withLock {
            try? handle.write(contentsOf: data)
        }
    }
}
