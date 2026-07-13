import Foundation
import os

/// X38 — fail-loud breadcrumbs for Light Table bean-handle open.
///
/// Carl's hang starts the moment the LT peanut is tapped, **before the table paints**. Build 1630
/// Console showed a flood of `Publishing changes from within view updates` (~20ms) with **zero**
/// lines containing `X38` — either the tap never reached `begin`, or `Logger`/`print` were filtered.
///
/// Current path (RingNavShell + LightTableView):
/// 1. Triple-emit every line: `print` + `NSLog` + `Logger`, always with literal `X38` in the message.
/// 2. `tapFired` runs as the **first line** of the bean Button action (before any navigation).
/// 3. Empty black stub paints with animations disabled; **no** `LightTableView` until second tap
///    on the stub ("Tap to load") OR a long delay (~2.5s).
/// 4. Camera session stops after the stub commit so live `displayImage` cannot republish into LT layout.
///
/// Console filter after next install: see `consolePredicate` below (also printed once at first emit).
enum LightTableOpenTrace {
    private static let log = Logger(subsystem: "camera.myclick", category: "X38Open")
    private static let lock = NSLock()
    private static var openID: Int = 0
    private static var startedAt: CFAbsoluteTime = 0
    private static var lastCheckpoint: String = "idle"
    private static var completed = true
    private static var hangTask: Task<Void, Never>?
    private static var printedFilterHint = false

    /// Exact Console.app / `log stream` predicate Carl should use after the next install.
    static let consolePredicate =
        #"subsystem == "camera.myclick" OR eventMessage CONTAINS[c] "X38""#

    /// Last checkpoint string (thread-safe). Useful for on-screen debug / Carl's Console read.
    static var lastCheckpointString: String {
        lock.lock(); defer { lock.unlock() }
        return lastCheckpoint
    }

    /// VERY FIRST line of a Light Table bean Button action — before `cross` / `wrap` / surface mutation.
    /// Always emits even when no open is in flight, so a tap that never reaches `begin` is still visible.
    static func tapFired(_ source: String) {
        shout("[X38] TAP \(source)")
    }

    /// Always-on breadcrumb (camera teardown, etc.) — does not require an open in flight.
    static func note(_ message: String) {
        shout("[X38] \(message)")
    }

    /// Start a new open attempt (bean cross / wrap → Light Table).
    /// If an open is already in flight, this is a **continue** (does not reset the watchdog clock)
    /// so `bean.cross` + `ring.surface.lightTable` stay one attempt.
    static func begin(_ reason: String) {
        lock.lock()
        let alreadyInFlight = !completed
        if alreadyInFlight {
            lastCheckpoint = "continue:\(reason)"
            let id = openID
            let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
            lock.unlock()
            emit(id, "\(lastCheckpoint) +\(String(format: "%.0f", elapsed * 1000))ms")
            return
        }
        hangTask?.cancel()
        openID += 1
        let id = openID
        startedAt = CFAbsoluteTimeGetCurrent()
        lastCheckpoint = "begin:\(reason)"
        completed = false
        lock.unlock()
        emit(id, lastCheckpoint)
        hangTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            lock.lock()
            let stuck = !completed
            let cp = lastCheckpoint
            let oid = openID
            let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
            lock.unlock()
            if stuck {
                shout("[X38-HANG] Light Table open #\(oid) still not painted after \(String(format: "%.2f", elapsed))s — last checkpoint: \(cp)")
            }
        }
    }

    /// Stamp a checkpoint on the current open (no-op if no open in flight).
    static func checkpoint(_ name: String) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        lastCheckpoint = name
        let id = openID
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
        lock.unlock()
        emit(id, "\(name) +\(String(format: "%.0f", elapsed * 1000))ms")
    }

    /// Open path reached a painted / appeared state — cancel the hang watchdog.
    static func complete(_ name: String) {
        lock.lock()
        lastCheckpoint = name
        completed = true
        let id = openID
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
        hangTask?.cancel()
        hangTask = nil
        lock.unlock()
        emit(id, "complete:\(name) +\(String(format: "%.0f", elapsed * 1000))ms")
    }

    /// Start a **fresh** open attempt even if one is in flight (hydrate phase after stub painted).
    static func beginFresh(_ reason: String) {
        lock.lock()
        hangTask?.cancel()
        openID += 1
        let id = openID
        startedAt = CFAbsoluteTimeGetCurrent()
        lastCheckpoint = "begin:\(reason)"
        completed = false
        lock.unlock()
        emit(id, lastCheckpoint)
        hangTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            lock.lock()
            let stuck = !completed
            let cp = lastCheckpoint
            let oid = openID
            let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
            lock.unlock()
            if stuck {
                shout("[X38-HANG] Light Table open #\(oid) still not painted after \(String(format: "%.2f", elapsed))s — last checkpoint: \(cp)")
            }
        }
    }

    private static func emit(_ id: Int, _ message: String) {
        shout("[X38] open#\(id) \(message)")
    }

    /// Triple-emit so Console cannot miss the line regardless of subsystem / stdout filters.
    private static func shout(_ line: String) {
        lock.lock()
        let needHint = !printedFilterHint
        if needHint { printedFilterHint = true }
        lock.unlock()
        if needHint {
            let hint = "[X38] Console filter: \(consolePredicate)"
            print(hint)
            fflush(stdout)
            NSLog("%@", hint)
            log.notice("\(hint, privacy: .public)")
        }
        print(line)
        fflush(stdout)
        NSLog("%@", line)
        log.notice("\(line, privacy: .public)")
    }
}
