import Foundation

// MARK: - DecryptLimiter — a bounded counting gate for Stream display-decrypts (Part b)
//
// Today each `StreamViewModel.ensureDecryptedForDisplay` spawns ONE unstructured `Task` with no shared
// throttle, so a fast scroll (or a prefetch window) can fan out an unbounded number of concurrent
// signed-URL downloads + AES-GCM decrypts. This is a simple counting semaphore: every decrypt routes
// through `withPermit`, which holds at most `maxConcurrent` in flight; the rest suspend (FIFO) until a
// permit frees.
//
// CANCELLATION (should-fix): `acquire` honours task cancellation via `withTaskCancellationHandler` — a
// waiter cancelled while suspended resumes (throwing `CancellationError`) and is removed from the queue, so
// a row that scrolls away mid-wait never holds the gate. `withPermit` releases SYNCHRONOUSLY in the same
// async context (a `defer { release() }` on the actor) — NOT `defer { Task { await release() } }`, which can
// reorder/leak the release and starve the gate.
//
// An `actor` gives the mutual exclusion for free: `inFlight`, the waiter queue, and `release` are all
// actor-isolated, so the count can never race.
actor DecryptLimiter {
    /// The max number of concurrent decrypts (Part b — a named constant). 3 keeps the visible rows + a
    /// short look-ahead flowing without saturating the network / CPU.
    static let maxConcurrent = 3

    private let limit: Int
    private var inFlight = 0
    /// FIFO waiters, each keyed by an id so a cancelled waiter can be removed without resuming the wrong one.
    private var waiters: [(id: UUID, cont: CheckedContinuation<Void, Error>)] = []

    init(limit: Int = DecryptLimiter.maxConcurrent) { self.limit = limit }

    /// TEST hook: the current number of in-flight permits (for the concurrency-cap + cancellation tests).
    var currentInFlight: Int { inFlight }

    /// Run `body` while holding a permit. Acquires (suspending if at the limit), runs `body`, and releases
    /// synchronously on the actor whether `body` returns or throws. Acquisition itself is cancellable: a
    /// caller cancelled while WAITING for a permit throws `CancellationError` and never enters `body`.
    func withPermit<T>(_ body: () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }     // synchronous, actor-isolated — no nested Task, no reorder/leak
        return try await body()
    }

    /// Acquire a permit, suspending (cancellably) if `inFlight` is at the limit.
    private func acquire() async throws {
        if inFlight < limit {
            inFlight += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                // Re-check under actor isolation: a permit may have freed between the count test and here.
                if inFlight < limit {
                    inFlight += 1
                    cont.resume()
                } else {
                    waiters.append((id, cont))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Release a permit: hand it to the next waiter if any (keeping `inFlight` at the head-count), else drop
    /// the count. Called from `withPermit`'s `defer`, always on the actor.
    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            // The permit transfers directly to the resumed waiter — inFlight stays accounted (one out, one
            // in), so it does NOT decrement here.
            next.cont.resume()
        } else {
            inFlight -= 1
        }
    }

    /// Remove a cancelled waiter and resume it with a `CancellationError`, so it leaves `withPermit` without
    /// running `body` and without ever holding a permit. A no-op if it was already resumed (it got a permit
    /// first).
    private func cancelWaiter(_ id: UUID) {
        guard let idx = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: idx)
        waiter.cont.resume(throwing: CancellationError())
    }
}
