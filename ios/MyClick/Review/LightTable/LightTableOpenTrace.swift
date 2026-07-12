import Foundation
import os

/// X38 — fail-loud breadcrumbs for Light Table bean-handle open.
///
/// Carl's hang starts the moment the LT peanut is tapped, **before the table paints**. The first
/// fix (`loadFromPocketAsync`) only ran in `onAppear`, which never fires if the first layout never
/// completes. This tracer stamps every step from bean tap → first appear so the next hang's Console
/// log names the last checkpoint that ran.
///
/// Usage: `LightTableOpenTrace.begin("bean.cross")` on tap, then `checkpoint(...)` along the path,
/// `complete("appeared")` once `LightTableView.onAppear` runs. A 2s watchdog prints loud if appear
/// never lands.
enum LightTableOpenTrace {
    private static let log = Logger(subsystem: "camera.myclick", category: "X38Open")
    private static let lock = NSLock()
    private static var openID: Int = 0
    private static var startedAt: CFAbsoluteTime = 0
    private static var lastCheckpoint: String = "idle"
    private static var completed = true
    private static var hangTask: Task<Void, Never>?

    /// Start a new open attempt (bean cross / wrap → Light Table).
    static func begin(_ reason: String) {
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
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            lock.lock()
            let stuck = !completed
            let cp = lastCheckpoint
            let oid = openID
            let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
            lock.unlock()
            if stuck {
                let msg = "[X38-HANG] Light Table open #\(oid) still not painted after \(String(format: "%.2f", elapsed))s — last checkpoint: \(cp)"
                print(msg)
                log.fault("\(msg, privacy: .public)")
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

    private static func emit(_ id: Int, _ message: String) {
        let line = "[X38] open#\(id) \(message)"
        print(line)
        log.info("\(line, privacy: .public)")
    }
}
