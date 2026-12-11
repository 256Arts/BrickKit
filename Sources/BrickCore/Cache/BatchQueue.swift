import Foundation
import Synchronization

/// How a `TieredCache` gets values it doesn't have.
struct CacheFetcher<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    /// Most keys per `fetch` call; read before every batch, so it may follow a changing source.
    var maxBatchSize: @Sendable () -> Int
    /// Batches in flight at once.
    var maxConcurrentBatches: Int
    /// Keys are only batched with keys of the same partition (e.g. one VAT type per price guide request).
    var partition: @Sendable (Key) -> Int
    /// Values for `keys`; a key missing from the result has no value at the source.
    var fetch: @Sendable ([Key]) async throws -> [Key: Value]

    /// One key per request.
    static func single(concurrency: Int, _ fetch: @escaping @Sendable (Key) async throws -> Value?) -> Self {
        Self(maxBatchSize: { 1 }, maxConcurrentBatches: concurrency, partition: { _ in 0 }) { keys in
            var result: [Key: Value] = [:]
            for key in keys { result[key] = try await fetch(key) }
            return result
        }
    }
}

/// Turns single-key requests into batches.
///
/// Scheduling: a request joins a queue (urgent ones at the front) and the queue is drained right after the
/// current burst of requests has been queued. Each batch takes the front request's partition and as many more
/// requests of that partition as fit, in queue order. While `maxConcurrentBatches` batches are in flight new
/// requests wait, so batches grow with load instead of on a timer: a lone request never waits, and a flood of
/// them is sent in full batches.
actor BatchQueue<Key: Hashable & Sendable, Value: Sendable> {
    private struct Request {
        let id: UInt64
        let key: Key
        let partition: Int
        let reply: Reply<Value?>
    }

    private let fetcher: CacheFetcher<Key, Value>
    private var queue: [Request] = []
    private var running = 0
    private var isDrainScheduled = false
    private var nextID: UInt64 = 0

    init(_ fetcher: CacheFetcher<Key, Value>) { self.fetcher = fetcher }

    /// The value for `key`, or `nil` if the source has none.
    func value(for key: Key, urgent: Bool = false) async throws -> Value? {
        nextID += 1
        let request = Request(id: nextID, key: key, partition: fetcher.partition(key), reply: Reply())
        if urgent { queue.insert(request, at: 0) } else { queue.append(request) }
        scheduleDrain()
        let id = request.id
        return try await withTaskCancellationHandler {
            try await request.reply.value()
        } onCancel: {
            request.reply.resolve(.failure(CancellationError()))
            Task { await self.withdraw(id) }
        }
    }

    private func withdraw(_ id: UInt64) {
        queue.removeAll { $0.id == id }
    }

    private func scheduleDrain() {
        guard !isDrainScheduled else { return }
        isDrainScheduled = true
        Task { self.drain() }
    }

    private func drain() {
        isDrainScheduled = false
        while running < max(fetcher.maxConcurrentBatches, 1), let first = queue.first {
            let size = max(fetcher.maxBatchSize(), 1)
            var batch: [Request] = []
            var keys = Set<Key>()
            queue.removeAll { request in
                guard batch.count < size, request.partition == first.partition else { return false }
                batch.append(request)
                keys.insert(request.key) // the same key twice is fetched once
                return true
            }
            running += 1
            let fetch = fetcher.fetch
            Task {
                do {
                    let values = try await fetch(Array(keys))
                    for request in batch { request.reply.resolve(.success(values[request.key])) }
                } catch {
                    for request in batch { request.reply.resolve(.failure(error)) }
                }
                self.batchDidFinish()
            }
        }
    }

    private func batchDidFinish() {
        running -= 1
        if !queue.isEmpty { scheduleDrain() }
    }
}

/// A one-shot result that one task waits for and another provides; only the first resolution counts.
final class Reply<T: Sendable>: Sendable {
    private struct State {
        var result: Result<T, any Error>?
        var waiter: CheckedContinuation<T, any Error>?
    }

    private let state = Mutex(State())

    func resolve(_ result: Result<T, any Error>) {
        let waiter: CheckedContinuation<T, any Error>? = state.withLock { s in
            guard s.result == nil else { return nil }
            s.result = result
            defer { s.waiter = nil }
            return s.waiter
        }
        waiter?.resume(with: result)
    }

    func value() async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<T, any Error>? = state.withLock { s in
                if let result = s.result { return result }
                s.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}
