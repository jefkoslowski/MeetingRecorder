import Foundation

/// The command line of the original, for the transcription regression test (bench/run.py) and for comparing engines:
///
///     transcribe <mic> <computer> [--language xx] [--engine whisper|apple|parakeet] [--model name]
///     transcribe-file <audio> [--language xx] [--speakers N] [--engine ...] [--model ...]
///     diarize <audio> [--speakers N]
///     chapters <meeting folder>      makes the chapters with the downloaded model and prints them
///
/// Markdown or JSON goes to standard output. It runs inside the app, which Apple's speech assets need, with no window.
@MainActor
enum TranscriptionCommandLine {
    nonisolated static let commands: Set<String> = ["transcribe", "transcribe-file", "diarize", "chapters", "after-transcript"]

    nonisolated static var requested: Bool {
        let args = CommandLine.arguments
        return args.count > 1 && commands.contains(args[1])
    }

    nonisolated static func runMain() -> Never {
        let args = Array(CommandLine.arguments.dropFirst())
        Task.detached(priority: .userInitiated) {
            let code = await run(args)
            WhisperEngine.releaseAll()
            exit(code)
        }
        dispatchMain()
    }

    private static func option(_ name: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func write(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    nonisolated private static func fail(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    static func run(_ args: [String]) async -> Int32 {
        let positional = args.dropFirst().prefix { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
        let language = option("--language", in: args) ?? "auto"
        let speakers = option("--speakers", in: args).flatMap(Int.init) ?? 0
        let engine = option("--engine", in: args).flatMap(Core.EngineKind.init(rawValue:)) ?? TranscriptionSettings.shared.engine
        let modelName = option("--model", in: args) ?? TranscriptionSettings.shared.whisperModel
        let model = Core.whisperModels.first { $0.name == modelName }
        let report = TranscriptionReporter(stage: { fail("[\($0)]") }, progress: { _ in }, line: { _ in })
        do {
            switch args[0] {
            case "transcribe":
                guard positional.count == 2 else { fail("usage: transcribe <mic> <computer> [--language xx]"); return 2 }
                let out = try await TranscriptionPipeline.run(sources: .call(mic: positional[0], computer: positional[1]), language: language, speakers: 0, engine: engine, model: model, report: report)
                write(Core.markdown(title: "Bench", date: "1970-01-01 00:00", transcriptJSON: out.json))
            case "transcribe-file":
                guard positional.count == 1 else { fail("usage: transcribe-file <audio> [--language xx] [--speakers N]"); return 2 }
                let out = try await TranscriptionPipeline.run(sources: .single(positional[0]), language: language, speakers: speakers, engine: engine, model: model, report: report)
                write(Core.markdown(title: "Bench", date: "1970-01-01 00:00", transcriptJSON: out.json))
            case "chapters":
                guard positional.count == 1 else { fail("usage: chapters <meeting folder>"); return 2 }
                let service = ChaptersService.shared
                if let why = service.unavailableReason { fail(why); return 1 }
                guard await service.make(meeting: positional[0]) else { fail(service.lastError ?? "Chapters could not be made"); return 1 }
                for chapter in Core.openMeeting(positional[0])?.manifest.chapters ?? [] { write("[\(Core.formatElapsed(chapter.startMs / 1000))] \(chapter.title)") }
            case "after-transcript":
                guard positional.count == 1 else { fail("usage: after-transcript <meeting folder>"); return 2 }
                await AfterTranscript.run(meeting: positional[0])
                for chapter in Core.openMeeting(positional[0])?.manifest.chapters ?? [] { write("[\(Core.formatElapsed(chapter.startMs / 1000))] \(chapter.title)") }
            default:
                guard positional.count == 1 else { fail("usage: diarize <audio> [--speakers N]"); return 2 }
                let samples = try AudioLoader.speechSamples(of: positional[0])
                let raw = try await ModelGate.shared.withModel(make: { Diarizer() }) { diarizer in
                    try await diarizer.prepare { _ in }
                    return try await diarizer.turns(of: samples)
                }
                let turns = Core.turns(raw: raw, speakers: speakers)
                let json = turns.map { "{\"speaker\":\($0.speaker),\"start\":\($0.start),\"end\":\($0.end)}" }.joined(separator: ",")
                write("[\(json)]")
            }
            return 0
        } catch {
            fail("meeting-recorder: \(error.localizedDescription)")
            return 1
        }
    }
}
