import Darwin
import Foundation

/// A speech or speaker model whose weights and buffers can be released as soon as its pass finishes.
protocol ReleasableModel: Sendable {
    func release() async
}

/// Serializes heavy model phases (diarization and speech recognition) and unloads each model as soon
/// as its phase ends, so large GPU/Neural Engine weights never stay resident at idle, while recording,
/// or alongside another model.
actor ModelGate {
    static let shared = ModelGate()

    private let reclaim: @Sendable () -> Void
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    private(set) var activeCount = 0
    var waiterCount: Int { waiters.count }

    init(reclaim: @escaping @Sendable () -> Void = { ModelGate.reclaimMemory() }) {
        self.reclaim = reclaim
    }

    /// Runs `body` exclusively with a model created by `make`, always releasing the model and asking
    /// the allocator to return empty arenas before returning — including on error or cancellation.
    func withModel<Model: ReleasableModel, T: Sendable>(
        make: @Sendable () -> Model,
        _ body: @Sendable (Model) async throws -> T
    ) async throws -> T {
        try await acquire()
        let model = make()
        activeCount += 1
        let outcome: Result<T, Error>
        do {
            outcome = .success(try await body(model))
        } catch {
            outcome = .failure(error)
        }
        await model.release()
        activeCount -= 1
        reclaim()
        releaseSlot()
        return try outcome.get()
    }

    /// Runs an optional first model phase (such as speaker diarization), releases it and reclaims memory,
    /// then runs the second model phase (such as speech recognition) and releases it too.
    func runPhased<First: ReleasableModel, Second: ReleasableModel, T: Sendable>(
        runFirst: Bool,
        makeFirst: @Sendable () -> First,
        first: @Sendable (First) async throws -> Void,
        makeSecond: @Sendable () -> Second,
        second: @Sendable (Second) async throws -> T
    ) async throws -> T {
        if runFirst {
            try await withModel(make: makeFirst, first)
        }
        return try await withModel(make: makeSecond, second)
    }

    /// Asks libmalloc to immediately return empty arenas to the kernel after large model frees.
    nonisolated static func reclaimMemory() {
        _ = malloc_zone_pressure_relief(nil, 0)
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if !busy {
            busy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if !busy {
                    busy = true
                    continuation.resume()
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        busy = false
    }
}
