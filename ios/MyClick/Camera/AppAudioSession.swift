// MyClick/Camera/AppAudioSession.swift
//
// ONE OWNER FOR THE SHARED AVAudioSession (workline AN4 Part 2, decision 9).
//
// There is exactly one `AVAudioSession.sharedInstance()` per process, and until this file existed FOUR
// places in the app set a category on it independently: `CameraSession.applyAudioSession` (the mic
// posture), `EnrolmentVoice` and `EnrolmentShutter` (the spoken pose prompt and the banked-pose click),
// and — the moment a playback surface could unmute a clip — the Light Table and the Stream. Whoever ran
// LAST won, SILENTLY. That is a no-silent-fallback violation with a concrete failure: the Light Table is
// reachable while the camera is alive, so unmuting a clip could drop the camera's record-capable session
// out from under a mic-on capture, and the capture would seal a silent track with the mic UI lit.
//
// The shape here is a DEMAND SET, not a setter. Each component raises a named demand keyed to ITSELF and
// drops it again; the resolved category is a pure function of the union (`AppAudioSessionPlan.resolve`).
// Two players therefore cannot cancel each other, and the pure resolver is unit-testable with no device,
// no simulator and no audio hardware — which is the only way the priority order gets pinned at all.

import AVFoundation
import Foundation
import os

/// THE PURE HALF — the whole category decision, as a function of the demands in force.
///
/// Deliberately free of any reference to the live session so it can be exhaustively tested. Nothing here
/// touches `AVAudioSession.sharedInstance()`; `AppAudioSession` below is the only thing that does.
enum AppAudioSessionPlan {

    /// A resolved audio-session posture. `Equatable` so the owner can skip a re-apply that would change
    /// nothing — thrashing the shared session is how other apps' audio gets ducked and un-ducked for no
    /// reason, and how a route change lands mid-recording. `Hashable` so a test can assert that the whole
    /// resolver only ever emits the documented set of postures, never a fifth one assembled by accident.
    struct Plan: Hashable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
        /// Whether the session should be ACTIVE. False means hand the channel back (with
        /// `.notifyOthersOnDeactivation`) so anything we interrupted resumes.
        let active: Bool

        /// Whether this posture can actually RECORD. The distinction the capture path needs, and the one no
        /// guard in `CameraSession` interrogated before: a mic INPUT attached to a session sitting at
        /// `.ambient` connects happily and then never delivers a single buffer (see
        /// `CameraSession.setMicrophoneEnabled`'s ON-direction note). Every guard on the shutter path asked
        /// the capture GRAPH whether an input was attached; none of them asked the SESSION whether that input
        /// could possibly carry sound, so the exact failure the ON-direction ordering exists to prevent was
        /// structurally invisible to them.
        ///
        /// `.record` is included even though `resolve` never emits it today: this is a property of the
        /// CATEGORY, not of the four postures we happen to have, and a future row that records without
        /// playback must not silently read as "cannot record".
        var isRecordCapable: Bool {
            (category == .playAndRecord || category == .record) && active
        }

        /// Hashed by RAW VALUES, spelled out rather than synthesised: the AVFoundation option set does not
        /// carry a `Hashable` conformance the compiler can derive one from, and hashing the same four fields
        /// `==` compares is the whole requirement.
        func hash(into hasher: inout Hasher) {
            hasher.combine(category.rawValue)
            hasher.combine(mode.rawValue)
            hasher.combine(options.rawValue)
            hasher.combine(active)
        }
    }

    /// Resolve the single posture that serves every demand currently raised.
    ///
    /// PRIORITY, and each step is a decision rather than an accident:
    ///
    /// 1. **The microphone wins outright.** `.playAndRecord` already permits OUTPUT and already ignores the
    ///    hardware silent switch, so a playback demand arriving during a mic-on capture needs no arbitration
    ///    at all — the record category serves it. This also means a mic-on capture can never be silently
    ///    demoted to an output-only category, which was the concrete failure this file exists to prevent.
    ///    `.mixWithOthers` is deliberately absent: mic-on INTERRUPTS other audio like Apple Camera (AN4
    ///    decision 8), because with mixing on, the photographer's own playlist came through the speaker AND
    ///    was recorded into the clip.
    ///
    /// 2. **An explicit playback unmute interrupts, like Apple Photos** (AN4 decision 4). `.playback` with NO
    ///    `.mixWithOthers`: music pauses while the clip sounds and resumes when the demand drops. `.playback`
    ///    is also the category that sounds THROUGH the hardware silent switch (AN4 decision 3) — an explicit
    ///    unmute that produced no sound on a silenced phone would read as a bug, with nothing on screen to
    ///    explain it.
    ///
    /// 3. **The two enrolment writers DUCK rather than interrupt**, and they keep one row each — see
    ///    `spokenPrompt` and `audibleCue` below. These rows are an HONEST EXTENSION of the four-row table AN4
    ///    Part 2 specified, not cases that table could express. Both enrolment writers deliberately mix and
    ///    duck, and folding them into row 2 would have silently converted "lower the parent's music while I
    ///    read the prompt" into "stop the parent's music". Decision 4's no-`mixWithOthers` rule is about CLIP
    ///    PLAYBACK — a user asking to hear a video — not about a spoken instruction or a 30 ms UI click, so
    ///    extending the table is the faithful reading of it rather than a loophole in it.
    ///
    /// 4. **Nothing raised: the polite default.** `.ambient` claims no microphone and mixes, which is what
    ///    keeps YouTube playing when the camera opens — the promise the product actually makes — and the
    ///    session is deactivated so anything interrupted resumes.
    ///
    /// The function is TOTAL, so combinations that are not reachable today still resolve rather than
    /// trapping: enrolment runs on its own screen with its own capture session and takes no microphone, and
    /// the Light Table's players are torn down before the enrolment sweep mounts. If those surfaces ever do
    /// overlap, the order above is what they get, and it is stated here rather than discovered on a phone.
    ///
    /// - Parameters:
    ///   - microphone: a capture session wants to RECORD audio (`CameraSession`).
    ///   - playback: a playback surface has been explicitly UNMUTED by the user (Light Table, Stream).
    ///   - spokenPrompt: `EnrolmentVoice` wants an output-only session that DUCKS other audio rather than
    ///     taking the channel, in `.spokenAudio` mode — continuous spoken content. Defaults to false so the
    ///     four-row microphone/playback table reads exactly as specified.
    ///   - audibleCue: `EnrolmentShutter` wants the same ducking output posture for its banked-pose click,
    ///     but at `.default` mode — a 30 ms snap is not spoken content, and the mode is the ONE thing that
    ///     differed between the two writers before they folded in here. Kept distinct rather than rounded to
    ///     the voice's mode, so neither writer's behaviour changes.
    static func resolve(microphone: Bool, playback: Bool,
                        spokenPrompt: Bool = false, audibleCue: Bool = false) -> Plan {
        if microphone {
            return Plan(category: .playAndRecord, mode: .videoRecording,
                        options: [.defaultToSpeaker, .allowBluetooth], active: true)
        }
        if playback {
            return Plan(category: .playback, mode: .default, options: [], active: true)
        }
        if spokenPrompt {
            // The spoken prompt wins over the click when both are raised — during an enrolment sweep they
            // always are, since the click fires on a banked pose while the voice session is up. `.spokenAudio`
            // is the mode that governs the CONTINUOUS content, and the click is audible under it either way
            // (both rows are `.playback`, which is what makes the snap sound over the ringer switch).
            return Plan(category: .playback, mode: .spokenAudio,
                        options: [.duckOthers, .mixWithOthers], active: true)
        }
        if audibleCue {
            // The click alone — spoken prompts off, or VoiceOver running, both of which leave `EnrolmentVoice`
            // inert. Exactly the category, mode and options `EnrolmentShutter.configureSessionIfNeeded` set
            // before AN4 Part 2: `.playback` ignores the mute switch (the founder asked for an always-audible
            // snap), and duck + mix keep any background audio alive alongside it.
            return Plan(category: .playback, mode: .default,
                        options: [.duckOthers, .mixWithOthers], active: true)
        }
        return Plan(category: .ambient, mode: .default, options: [], active: false)
    }
}

/// THE IMPURE HALF — the process-wide owner of `AVAudioSession.sharedInstance()`.
///
/// `@MainActor` because every caller already is (or documents itself as main-queue-only): `CameraSession`'s
/// mic toggle, the Light Table's `EmbeddedRenderMovieController`, the Stream's sound glyph, and both
/// enrolment writers. Serialising on main is also what makes the "apply only on change" comparison sound.
@MainActor
final class AppAudioSession {
    static let shared = AppAudioSession()

    /// What a component can ask the session for. One case per posture, never per component — several
    /// components may raise the SAME demand and the union is what resolves.
    enum Demand: Hashable {
        /// A capture session needs to record audio.
        case microphone
        /// A playback surface has been explicitly unmuted.
        case playback
        /// `EnrolmentVoice` wants a ducking, mixing, spoken-audio output session for its pose prompts.
        case spokenPrompt
        /// `EnrolmentShutter` wants the same ducking output posture for its banked-pose click, at default mode.
        case audibleCue
    }

    /// Owners per demand, keyed by object identity so two players raising `.playback` cannot cancel each
    /// other — the demand only falls when the LAST owner drops it.
    ///
    /// The reference is WEAK and dead owners are pruned on every apply. That is not tidiness: a component
    /// that is deallocated without dropping its demand would otherwise pin an interrupting `.playback`
    /// session forever, and the user's music would simply stay dead with nothing on screen to explain it.
    /// This is the same class of bug as the `CameraSession.stop()` leak AN4 Part 2 fixed, so the owner
    /// refuses to be able to have it.
    private var owners: [Demand: [ObjectIdentifier: WeakOwner]] = [:]

    /// The last plan actually pushed to the session, so an unchanged resolution is a no-op.
    private var applied: AppAudioSessionPlan.Plan?

    private let log = Logger(subsystem: "camera.myclick", category: "audio-session")

    /// Whether we are running under the XCTest host. A RUNTIME gate (never a `#if`, so the device/app build is
    /// byte-identical — the branch is simply never taken outside a test run), matching `CameraSession
    /// .isHostedTest` and `EnrolmentShutter.isHostedTest`.
    ///
    /// WHY: activating a real `AVAudioSession` across a large parallel test run is slow and pollutes shared AV
    /// state — it has already flaked the enrolment model suite once, which is the scar `EnrolmentShutter`
    /// records. Several suites drive real players (`EmbeddedRenderMovieControllerTests` loads genuine clips),
    /// and every `tearDown` drops a demand, so without this the shared session would be reconfigured hundreds
    /// of times for no benefit: a unit test cannot hear anything.
    ///
    /// The DEMAND BOOKKEEPING and the PURE RESOLUTION still run under test — only the two `AVAudioSession`
    /// calls are skipped — so `AppAudioSessionPlanTests` proves the whole decision and nothing about the
    /// owner's behaviour is stubbed out.
    static let isHostedTest: Bool = NSClassFromString("XCTestCase") != nil

    private struct WeakOwner {
        weak var object: AnyObject?
    }

    private init() {}

    /// Raise `demand` on behalf of `owner`. Idempotent per owner. Returns false — with a loud log and no
    /// silent fallback — when the resulting posture could not be applied, so the caller can revert its UI
    /// and tell the user, exactly as `CameraSession.applyAudioSession` did before this file existed.
    @discardableResult
    func raise(_ demand: Demand, owner: AnyObject) -> Bool {
        owners[demand, default: [:]][ObjectIdentifier(owner)] = WeakOwner(object: owner)
        return apply()
    }

    /// Drop `demand` for `owner`. Safe when it was never raised, so teardown paths need no bookkeeping.
    @discardableResult
    func drop(_ demand: Demand, owner: AnyObject) -> Bool {
        owners[demand]?.removeValue(forKey: ObjectIdentifier(owner))
        if owners[demand]?.isEmpty == true { owners.removeValue(forKey: demand) }
        return apply()
    }

    /// Whether `demand` is currently raised by anyone.
    ///
    /// PROMOTED FROM DIAGNOSTICS (AN4 A19). This used to be documented "diagnostics and tests; production
    /// reads nothing", which is no longer true and must not read as if it were: `CameraSession` mirrors this
    /// (together with `appliedPlan`) into a queue-readable snapshot so the shutter can REFUSE a mic-on
    /// recording whose audio session is not actually record-capable. It is a supported read, and a change to
    /// its meaning changes whether clips record.
    func isRaised(_ demand: Demand) -> Bool {
        pruneDeadOwners()
        return !(owners[demand]?.isEmpty ?? true)
    }

    /// The posture LAST SUCCESSFULLY PUSHED to the shared session, or nil when nothing has been applied yet —
    /// which also covers the case that matters most: `apply()` deliberately leaves this alone when the session
    /// REFUSED the change, so a stale-but-true reading is never presented as the live one.
    ///
    /// Exposed for the capture path's session-posture guard (AN4 A19). `isRaised(.microphone)` alone is not
    /// enough to record: the demand can be up while the category change that serves it was refused, and the
    /// only honest answer to "can this clip carry sound?" is what actually landed on the session.
    var appliedPlan: AppAudioSessionPlan.Plan? { applied }

    /// Resolve the union and push it to the shared session — but ONLY when it differs from what is already
    /// applied. Returns false if the session refused the change.
    @discardableResult
    private func apply() -> Bool {
        pruneDeadOwners()
        let plan = AppAudioSessionPlan.resolve(
            microphone: !(owners[.microphone]?.isEmpty ?? true),
            playback: !(owners[.playback]?.isEmpty ?? true),
            spokenPrompt: !(owners[.spokenPrompt]?.isEmpty ?? true),
            audibleCue: !(owners[.audibleCue]?.isEmpty ?? true))
        guard plan != applied else { return true }
        // Under the test host, record the resolution and stop short of the hardware (see `isHostedTest`).
        guard !Self.isHostedTest else {
            applied = plan
            return true
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(plan.category, mode: plan.mode, options: plan.options)
            if plan.active {
                try session.setActive(true)
            } else {
                // Best-effort hand-back. Deactivating a session that was never active throws on some
                // states, and treating that as a failure popped a spurious "couldn't update the
                // microphone" alert at launch. The CATEGORY above is what makes us non-interrupting; this
                // only nudges others to resume.
                try? session.setActive(false, options: [.notifyOthersOnDeactivation])
            }
            applied = plan
            log.info("""
                audio session: category=\(plan.category.rawValue, privacy: .public) \
                mode=\(plan.mode.rawValue, privacy: .public) \
                options=\(plan.options.rawValue, privacy: .public) \
                active=\(plan.active, privacy: .public)
                """)
            return true
        } catch {
            // LOUD, and `applied` is deliberately left alone: the session is in an unknown posture, so the
            // next demand change must re-attempt rather than compare against a plan that never landed.
            log.error("""
                audio session REFUSED category=\(plan.category.rawValue, privacy: .public) \
                mode=\(plan.mode.rawValue, privacy: .public): \
                \(String(describing: error), privacy: .public)
                """)
            return false
        }
    }

    /// Forget owners that have been deallocated (see `owners`). Cheap — these dictionaries hold at most a
    /// handful of entries.
    private func pruneDeadOwners() {
        for (demand, entries) in owners {
            let live = entries.filter { $0.value.object != nil }
            if live.isEmpty {
                owners.removeValue(forKey: demand)
            } else if live.count != entries.count {
                owners[demand] = live
            }
        }
    }
}
