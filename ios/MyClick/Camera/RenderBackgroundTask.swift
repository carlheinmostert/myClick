import Foundation
import UIKit
import os

/// A72 — THE BACKGROUND-EXECUTION ASSERTION AN IN-FLIGHT VIDEO RENDER HOLDS.
///
/// WHY IT EXISTS. `VideoRenderWorker` had no `UIApplication` reference and no scene-phase awareness at all, and
/// the app declares only `remote-notification` under `UIBackgroundModes`. So a render turning over when the
/// photographer switched apps was SUSPENDED mid-frame and left `.rendering` — and the launch drain (see
/// `ViewfinderModel`'s "LAUNCH DRAIN") re-enqueues every `.rendering` frame on EVERY cold start, so a clip that
/// keeps being interrupted burns a fresh full Pass-1 recognition sweep each launch. The device diag file holds 17
/// historical `OUTCOME=FAILED` lines, so that loop is reachable rather than theoretical.
///
/// WHAT IT IS NOT, AND THIS IS THE PART TO HOLD ON TO. It is NOT a licence to render indefinitely in the
/// background. iOS grants a bounded window — tens of seconds — and kills a process that overstays it. What this
/// buys is a GRACE WINDOW in which a render either finishes, or stops at a frame boundary of its own choosing
/// with its Pass-1 analysis already checkpointed, rather than being cut mid-frame by a suspension it never saw.
///
/// ASYNCHRONOUS ON PURPOSE. `UIApplication` is main-thread-only and the render runs on `VideoRenderWorker`'s
/// utility queue. A `DispatchQueue.main.sync` from there DEADLOCKS the headless tests, which drive `enqueue` and
/// then block the MAIN thread on a semaphore the worker queue signals — so the hop is `async` in both directions
/// and the ordering rests on `DispatchQueue.main` being serial and FIFO: an `end` dispatched after a `begin`
/// cannot run before it. `begin` therefore returns nothing; whether the OS granted anything is reported by the
/// implementation, loudly, rather than handed back to a caller that could not have used it in time anyway.
protocol RenderBackgroundTasking: Sendable {
    /// Take an assertion for the render about to start. `expiration` fires on the OS's terms shortly before the
    /// granted time runs out, on the main thread; the implementation releases the assertion BEFORE calling it.
    func begin(name: String, expiration: @escaping @Sendable () -> Void)
    /// Release it. Idempotent, and safe to call when no assertion was ever granted.
    func end()
}

/// The production `RenderBackgroundTasking` — a real `UIApplication` background-task assertion.
///
/// `@unchecked Sendable`: the one piece of mutable state (`identifier`) is guarded by `lock`, and every
/// `UIApplication` call is made on the main queue.
final class UIApplicationRenderBackgroundTask: RenderBackgroundTasking, @unchecked Sendable {
    private static let log = Logger(subsystem: "camera.myclick", category: "video-render")
    private let lock = NSLock()
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    func begin(name: String, expiration: @escaping @Sendable () -> Void) {
        DispatchQueue.main.async { [self] in
            // NEVER HOLD TWO. The worker is single-flight and `end()` runs from a `defer` on every render
            // outcome, so this should be a no-op — but an assertion leaked by a begin that landed twice would
            // sit there until the OS reclaimed it, and reclaiming it is the OS killing us.
            endOnMain()
            let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                // THE OS IS TAKING THE TIME BACK. End the assertion FIRST — an expiration handler that returns
                // without ending its task is how an app gets killed instead of warned — and only then tell the
                // render, which stops at its next frame boundary and ends somewhere the photographer can see it.
                self?.endOnMain()
                expiration()
            }
            if id == .invalid {
                // FAIL LOUD. No assertion means the next backgrounding suspends this render mid-frame exactly as
                // every render was suspended before A72. The render is NOT killed for it: it is running fine in
                // the foreground and destroying a healthy render over a background permission it does not need
                // yet would be a self-inflicted regression. Saying so here is the difference between a known
                // limitation and a silent one.
                Self.log.error("video render: iOS granted no background-task assertion — a render interrupted by backgrounding will be suspended mid-frame and re-run from the start on the next launch")
            }
            lock.lock(); identifier = id; lock.unlock()
        }
    }

    func end() {
        DispatchQueue.main.async { [self] in endOnMain() }
    }

    /// MAIN THREAD ONLY. Ends whatever assertion is held and forgets it; a second call does nothing.
    private func endOnMain() {
        lock.lock()
        let held = identifier
        identifier = .invalid
        lock.unlock()
        guard held != .invalid else { return }
        UIApplication.shared.endBackgroundTask(held)
    }
}
