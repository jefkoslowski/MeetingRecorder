import Darwin
import Foundation

/// Input sent from the GUI app to its headless transcription worker over stdin (one JSON line).
struct WorkerRequest: Codable, Equatable, Sendable {
    enum Source: Codable, Equatable, Sendable {
        case call(mic: String?, computer: String?)
        case single(String)
    }

    var source: Source
    var language: String
    var speakers: Int
    var engine: String
    var modelName: String?
}

/// Progress and result events streamed from the headless worker over stdout (one JSON line per event).
enum WorkerEvent: Codable, Equatable, Sendable {
    case stage(String)
    case progress(Double?)
    case line(String)
    case output(json: String, language: String)
    case failure(String)

    static func encodeLine(_ event: WorkerEvent) -> Data? {
        guard var data = try? JSONEncoder().encode(event) else { return nil }
        data.append(0x0A)
        return data
    }

    static func decodeLine(_ line: String) -> WorkerEvent? {
        guard !line.isEmpty, let data = line.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WorkerEvent.self, from: data)
    }
}

/// Splits incremental pipe bytes into complete UTF-8 lines without buffering unbounded data.
struct LineBuffer: Sendable {
    private var pending = Data()

    mutating func append(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        pending.append(chunk)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let slice = pending[pending.startIndex..<newline]
            if let text = String(data: slice, encoding: .utf8) {
                lines.append(text.hasSuffix("\r") ? String(text.dropLast()) : text)
            }
            pending.removeSubrange(pending.startIndex...newline)
        }
        return lines
    }

    mutating func finish() -> String? {
        guard !pending.isEmpty else { return nil }
        let data = pending
        pending.removeAll(keepingCapacity: false)
        return String(data: data, encoding: .utf8)
    }
}

/// Tracks active worker child processes so app quit terminates them cleanly.
final class WorkerProcessRegistry: @unchecked Sendable {
    static let shared = WorkerProcessRegistry()

    private let lock = NSLock()
    private var cancelers: [UUID: @Sendable () -> Void] = [:]

    func register(cancel: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { cancelers[id] = cancel }
        return id
    }

    func unregister(_ id: UUID) {
        _ = lock.withLock { cancelers.removeValue(forKey: id) }
    }

    var activeCount: Int { lock.withLock { cancelers.count } }

    func terminateAll() {
        let active = lock.withLock { Array(cancelers.values) }
        for cancel in active { cancel() }
    }
}

/// Bridges `Process.terminationHandler` to Swift concurrency without blocking a cooperative thread.
/// Foundation's `Process.waitUntilExit()` spins a `CFRunLoop` and can deadlock on macOS when called
/// concurrently with termination from another thread.
private final class TerminationSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var continuation: CheckedContinuation<Int32, Never>?

    var hasExited: Bool { lock.withLock { status != nil } }

    func signal(_ exitStatus: Int32) {
        let pending = lock.withLock { () -> CheckedContinuation<Int32, Never>? in
            guard status == nil else { return nil }
            status = exitStatus
            let cont = continuation
            continuation = nil
            return cont
        }
        pending?.resume(returning: exitStatus)
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { cont in
            let existing = lock.withLock { () -> Int32? in
                if let status { return status }
                continuation = cont
                return nil
            }
            if let existing { cont.resume(returning: existing) }
        }
    }
}

/// Owns one running child `Process` and its pipes under a lock so cancellation and normal exit never race.
private final class RunningWorker: @unchecked Sendable {
    // Retain `Process` for the worker's lifetime so its `terminationHandler` always fires.
    private let process: Process
    let pid: pid_t
    let stdinPipe: Pipe
    let stdoutPipe: Pipe
    let stderrPipe: Pipe
    let termination: TerminationSignal
    private let registry: WorkerProcessRegistry
    private var regID: UUID?
    private let lock = NSLock()
    private var closed = false
    private var terminated = false

    init(
        process: Process,
        stdinPipe: Pipe,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        termination: TerminationSignal,
        registry: WorkerProcessRegistry
    ) {
        self.process = process
        self.pid = process.processIdentifier
        self.stdinPipe = stdinPipe
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe
        self.termination = termination
        self.registry = registry
    }

    func setRegistration(_ id: UUID) {
        lock.withLock { regID = id }
    }

    func cancel() {
        let shouldTerminate = lock.withLock { () -> Bool in
            if terminated { return false }
            terminated = true
            return true
        }
        guard shouldTerminate else { return }
        closeStdin()
        // Signal by PID only while the child is unreaped so a recycled PID is never signalled.
        if !termination.hasExited {
            kill(pid, SIGTERM)
            let deadline = Date().addingTimeInterval(1.0)
            while !termination.hasExited && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if !termination.hasExited {
                kill(pid, SIGKILL)
            }
        }
    }

    func finish() async -> Int32 {
        closeStdin()
        let status = await termination.wait()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()
        if let id = lock.withLock({ () -> UUID? in let current = regID; regID = nil; return current }) {
            registry.unregister(id)
        }
        return status
    }

    private func closeStdin() {
        let shouldClose = lock.withLock { () -> Bool in
            if closed { return false }
            closed = true
            return true
        }
        if shouldClose {
            try? stdinPipe.fileHandleForWriting.close()
        }
    }
}

enum WorkerRunner {
    enum RunnerError: LocalizedError, Equatable {
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: "The operation was cancelled."
            case .failed(let message): message
            }
        }
    }

    /// Launches `executable` with `arguments`, writes optional `stdinLine` (keeping stdin open so the
    /// child detects parent exit), streams `WorkerEvent`s to `onEvent`, and returns the final output.
    static func run(
        executable: URL,
        arguments: [String],
        stdinLine: Data? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        registry: WorkerProcessRegistry = .shared,
        onEvent: @escaping @Sendable (WorkerEvent) -> Void
    ) async throws -> (json: String, language: String) {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let termination = TerminationSignal()
        process.terminationHandler = { proc in
            termination.signal(proc.terminationStatus)
        }

        let stderrBox = StderrCollector()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderrBox.append(data)
            }
        }

        let lines = AsyncStream<String> { continuation in
            let buffer = LockedLineBuffer()
            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    if let tail = buffer.finish() { continuation.yield(tail) }
                    continuation.finish()
                } else {
                    for line in buffer.append(data) { continuation.yield(line) }
                }
            }
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw RunnerError.failed(error.localizedDescription)
        }

        let running = RunningWorker(
            process: process,
            stdinPipe: stdinPipe,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            termination: termination,
            registry: registry
        )
        running.setRegistration(registry.register { running.cancel() })

        if let stdinLine {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinLine)
        }

        return try await withTaskCancellationHandler {
            var output: (json: String, language: String)?
            var failureMessage: String?

            for await line in lines {
                guard let event = WorkerEvent.decodeLine(line) else { continue }
                switch event {
                case .output(let json, let language):
                    output = (json, language)
                case .failure(let message):
                    failureMessage = message
                default:
                    onEvent(event)
                }
            }

            let status = await running.finish()
            if Task.isCancelled { throw RunnerError.cancelled }
            if let failureMessage { throw RunnerError.failed(failureMessage) }
            if let output, status == 0 { return output }
            let detail = stderrBox.lastLine ?? "The transcription worker exited unexpectedly (status \(status))."
            throw RunnerError.failed(detail)
        } onCancel: {
            DispatchQueue.global(qos: .userInitiated).async { running.cancel() }
        }
    }
}

private final class LockedLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = LineBuffer()
    func append(_ data: Data) -> [String] { lock.withLock { buffer.append(data) } }
    func finish() -> String? { lock.withLock { buffer.finish() } }
}

private final class StderrCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func append(_ data: Data) {
        guard let chunk = String(data: data, encoding: .utf8) else { return }
        lock.withLock {
            text += chunk
            // Keep only the tail so diagnostic output from C libraries never accumulates.
            if text.count > 8_192 { text = String(text.suffix(4_096)) }
        }
    }
    var lastLine: String? {
        lock.withLock {
            text.split(whereSeparator: \.isNewline).last.map(String.init)
        }
    }
}
