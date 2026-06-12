#if DEBUG
import Foundation
import Darwin

/// THE FOOTPRINT PROBE for the rig (issue #153 item 14, Lane A — the Jetsam fix instrumentation).
///
/// WHY THIS EXISTS. The handle-drag memory bug killed the app via Jetsam, not via a catchable exception: under a
/// continuous gesture the re-obscure allocated a fresh full-res CGImage every `onChanged` tick and the buffers
/// piled at finger speed until the OS executed the process (device JetsamEvent 2026-06-11, MyClick rpages
/// ~1.7GB). A unit test can pin the PURE deferral law (`MarkerDrag.shouldReObscure`) and the obscure-invocation
/// COUNT (`ObscureInvocationCounter`), but only a live footprint reading proves the fix holds end-to-end on the
/// rig: outline tracked across many ticks, the heavy pipeline ran once, and the peak resident footprint stayed
/// sane. This is that reading — `task_vm_info.phys_footprint`, the same number Jetsam scores against.
///
/// NUMBERS ONLY (never image content — privacy law), DEBUG + rig only. It is a passive reader: it allocates
/// nothing of consequence and never mutates app state, so sampling it mid-drag cannot itself perturb the
/// footprint it measures.
enum MemoryProbe {
    /// The process's current physical footprint in BYTES — `task_vm_info.phys_footprint`, the exact metric the
    /// kernel's Jetsam scorer reads. Returns `nil` if the Mach call fails (the probe stays honest: no reading
    /// rather than a fabricated zero). The rig samples this before a synthetic handle drag and at its peak, and
    /// asserts the delta stays within a sane band (a per-tick re-obscure would balloon it; the deferred path
    /// holds it near the single-render cost).
    static func physFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    /// The same reading in megabytes (binary MB) for human-readable rig logs / assertions. `nil` when the Mach
    /// call fails. Pure conversion — `bytes / 1024 / 1024` — kept here so callers don't re-derive the divisor.
    static func physFootprintMB() -> Double? {
        physFootprintBytes().map { Double($0) / 1024 / 1024 }
    }
}

/// THE OBSCURE-INVOCATION COUNTER for the rig (issue #153 item 14, Lane A). Counts how many times the loupe's
/// re-obscure pipeline actually ran, so the rig can assert the Lane-A invariant directly: across a synthetic
/// handle drag of N continuous ticks, the count rises by EXACTLY ONE (the single `.end` render), never by N.
///
/// A process-global atomic-ish counter (a single-writer main-thread `@State`-free static) is enough: the loupe is
/// a single live surface and the gesture handler runs on the main thread, so there is no contention. The rig
/// resets it before a scenario and reads it after. DEBUG + rig only; the production path increments nothing.
enum ObscureInvocationCounter {
    /// Total re-obscure pipeline invocations since the last `reset()`. The rig reads this to prove "ran once".
    private(set) static var count: Int = 0

    /// Record one re-obscure invocation. Called from `LightTableInspectEditor.refreshDisplay` the instant it
    /// commits to running the heavy pipeline (after its own change-key guard), so the count tracks REAL renders,
    /// not skipped no-ops. No-op cost in release — the whole type is `#if DEBUG`.
    static func record() { count += 1 }

    /// Reset the counter to zero — the rig calls this at the start of a scenario so the post-drag read is the
    /// delta for that drag alone.
    static func reset() { count = 0 }
}
#endif
