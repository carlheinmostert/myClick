import AVFoundation
import XCTest
@testable import MyClick

/// AN4 Part 2 — the single audio-session owner's PURE core.
///
/// `AppAudioSessionPlan.resolve` is the whole category decision, and it is the reason folding four
/// independent `AVAudioSession` writers into one owner is checkable at all. Until this existed, "whoever runs
/// last wins" was a property of the app that no test could see; here the priority order is a function, and a
/// regression in it is a red test rather than a silent clip.
///
/// Nothing in this file touches `AVAudioSession.sharedInstance()` — activating a real session across a
/// parallel test run pollutes shared AV state (the same reason `EnrolmentShutter` gates itself under the test
/// host). The impure half is device-verified; this is the part that can be proven.
final class AppAudioSessionPlanTests: XCTestCase {

    // MARK: - The four specified rows

    /// ROW 1 + 2 — the MICROPHONE wins outright, whatever else is raised.
    ///
    /// `.playAndRecord` already permits output and already ignores the hardware silent switch, so a playback
    /// demand arriving mid-capture needs no arbitration: the record category serves it. The load-bearing half
    /// is the converse — a mic-on capture must NEVER be demoted to an output-only category, because that is
    /// how a clip seals a silent track with the mic UI lit.
    func test_microphone_winsOverEverything_andRecordsCapable() {
        for playback in [true, false] {
            let plan = AppAudioSessionPlan.resolve(microphone: true, playback: playback)
            XCTAssertEqual(plan.category, .playAndRecord, "playback=\(playback)")
            XCTAssertEqual(plan.mode, .videoRecording)
            XCTAssertEqual(plan.options, [.defaultToSpeaker, .allowBluetooth])
            XCTAssertTrue(plan.active)
        }
    }

    /// ROW 3 — an explicit playback unmute INTERRUPTS, like Apple Photos (decision 4), and sounds through the
    /// hardware silent switch (decision 3). `.playback` is the category that does both.
    func test_playbackOnly_isInterruptingPlayback() {
        let plan = AppAudioSessionPlan.resolve(microphone: false, playback: true)
        XCTAssertEqual(plan.category, .playback)
        XCTAssertEqual(plan.mode, .default)
        XCTAssertEqual(plan.options, [])
        XCTAssertTrue(plan.active)
    }

    /// ROW 4 — nothing raised: the polite mixing default, DEACTIVATED so anything we interrupted resumes.
    /// This is the posture the product actually promises (music keeps playing when the camera opens), so it
    /// has to be what a fully-dropped demand set resolves to.
    func test_nothingRaised_isThePoliteAmbientDefault() {
        let plan = AppAudioSessionPlan.resolve(microphone: false, playback: false)
        XCTAssertEqual(plan.category, .ambient)
        XCTAssertEqual(plan.mode, .default)
        XCTAssertEqual(plan.options, [])
        XCTAssertFalse(plan.active, "a demand-free session must hand the channel back, not hold it")
    }

    /// THE RULE decisions 4 and 8 share: neither the record posture nor the playback posture MIXES. Mic-on
    /// interrupts like Apple Camera (with mixing on, the photographer's own playlist came through the speaker
    /// AND was recorded into the clip); an unmuted clip interrupts like Apple Photos.
    func test_noMicrophoneOrPlaybackRowEverMixes() {
        for microphone in [true, false] {
            for playback in [true, false] {
                let plan = AppAudioSessionPlan.resolve(microphone: microphone, playback: playback)
                XCTAssertFalse(plan.options.contains(.mixWithOthers),
                               "microphone=\(microphone) playback=\(playback) must not mix")
                XCTAssertFalse(plan.options.contains(.duckOthers),
                               "microphone=\(microphone) playback=\(playback) must not duck")
            }
        }
    }

    /// The four microphone/playback rows are exhaustive and TOTAL — every combination resolves, nothing traps.
    func test_theFourRowsAreExhaustive() {
        let plans = [(true, true), (true, false), (false, true), (false, false)].map {
            AppAudioSessionPlan.resolve(microphone: $0.0, playback: $0.1)
        }
        XCTAssertEqual(plans.count, 4)
        // Three distinct postures across four combinations: the mic rows collapse into one.
        XCTAssertEqual(Set(plans.map(\.category.rawValue)).count, 3)
    }

    // MARK: - The two enrolment rows (an HONEST EXTENSION of the table)

    /// `EnrolmentVoice`'s spoken pose prompts DUCK rather than interrupt, and that is not a loophole in
    /// decision 4 — decision 4 governs CLIP PLAYBACK (a user asking to hear a video), not a spoken
    /// instruction read over a parent's background audio. This row exists so folding the writer into the
    /// owner did not silently convert "lower the music while I read the prompt" into "stop the music".
    ///
    /// Byte-for-byte the category, mode and options `EnrolmentVoice.configureSessionIfNeeded` used to set.
    func test_spokenPrompt_ducksAndMixes_inSpokenAudioMode() {
        let plan = AppAudioSessionPlan.resolve(microphone: false, playback: false, spokenPrompt: true)
        XCTAssertEqual(plan.category, .playback)
        XCTAssertEqual(plan.mode, .spokenAudio)
        XCTAssertEqual(plan.options, [.duckOthers, .mixWithOthers])
        XCTAssertTrue(plan.active)
    }

    /// `EnrolmentShutter`'s banked-pose click: the SAME ducking output posture, but at `.default` mode. The
    /// mode is the one thing that differed between the two enrolment writers before they folded in here, and
    /// it keeps its own row rather than being rounded up to `.spokenAudio` — a 30 ms snap is not continuous
    /// spoken content, and rounding it would have been a silent behaviour change.
    ///
    /// `.playback` is also the click's load-bearing requirement: it is what makes the snap sound over the
    /// ringer switch, which is the whole point of the cue (the founder asked for an always-audible snap).
    func test_audibleCue_keepsItsOwnDefaultModeRow() {
        let plan = AppAudioSessionPlan.resolve(microphone: false, playback: false, audibleCue: true)
        XCTAssertEqual(plan.category, .playback)
        XCTAssertEqual(plan.mode, .default)
        XCTAssertEqual(plan.options, [.duckOthers, .mixWithOthers])
        XCTAssertTrue(plan.active)

        // And the two enrolment rows are genuinely different postures, which is the reason there are two.
        XCTAssertNotEqual(plan, AppAudioSessionPlan.resolve(microphone: false, playback: false,
                                                            spokenPrompt: true))
    }

    /// During a sweep BOTH enrolment demands are raised — the click fires on a banked pose while the voice
    /// session is up — and the spoken prompt wins, because `.spokenAudio` is the mode that governs the
    /// continuous content. The click stays audible either way: both rows are `.playback`.
    func test_bothEnrolmentDemands_resolveToTheSpokenPromptRow() {
        let both = AppAudioSessionPlan.resolve(microphone: false, playback: false,
                                               spokenPrompt: true, audibleCue: true)
        XCTAssertEqual(both, AppAudioSessionPlan.resolve(microphone: false, playback: false,
                                                        spokenPrompt: true))
        XCTAssertEqual(both.category, .playback)
    }

    /// An enrolment demand must never demote a live recording or a deliberate unmute. Stated as a test
    /// because the priority is the whole reason a single owner is safer than four writers.
    func test_enrolmentDemands_neverOutrankMicrophoneOrPlayback() {
        let micWins = AppAudioSessionPlan.resolve(microphone: true, playback: false,
                                                  spokenPrompt: true, audibleCue: true)
        XCTAssertEqual(micWins.category, .playAndRecord)
        XCTAssertEqual(micWins.mode, .videoRecording)

        let playbackWins = AppAudioSessionPlan.resolve(microphone: false, playback: true,
                                                       spokenPrompt: true, audibleCue: true)
        XCTAssertEqual(playbackWins.category, .playback)
        XCTAssertEqual(playbackWins.options, [], "an unmuted clip interrupts; it does not inherit ducking")
    }

    /// The resolver is TOTAL over all sixteen combinations, and every result is one of the FOUR documented
    /// postures — never a fifth one assembled by accident. Compared as whole `Plan` values rather than by
    /// string munging, so a wrong option set is caught as readily as a wrong category.
    ///
    /// It also pins the ACTIVE rule in one place: exactly one combination — the empty demand set — hands the
    /// channel back, and every other one holds it. That is what makes a fully-dropped demand set the thing
    /// that lets the user's music resume.
    func test_resolverIsTotalOverEveryCombination() {
        let known: Set<AppAudioSessionPlan.Plan> = [
            AppAudioSessionPlan.resolve(microphone: true, playback: false),
            AppAudioSessionPlan.resolve(microphone: false, playback: true),
            AppAudioSessionPlan.resolve(microphone: false, playback: false, spokenPrompt: true),
            AppAudioSessionPlan.resolve(microphone: false, playback: false, audibleCue: true),
            AppAudioSessionPlan.resolve(microphone: false, playback: false)
        ]
        XCTAssertEqual(known.count, 5, "the five documented postures must be genuinely distinct")

        for microphone in [true, false] {
            for playback in [true, false] {
                for spokenPrompt in [true, false] {
                    for audibleCue in [true, false] {
                        let plan = AppAudioSessionPlan.resolve(microphone: microphone, playback: playback,
                                                               spokenPrompt: spokenPrompt,
                                                               audibleCue: audibleCue)
                        let label = "mic=\(microphone) play=\(playback) "
                            + "spoken=\(spokenPrompt) cue=\(audibleCue)"
                        XCTAssertTrue(known.contains(plan), "undocumented posture for \(label)")
                        // Only the fully-empty demand set hands the channel back.
                        let anyDemand = microphone || playback || spokenPrompt || audibleCue
                        XCTAssertEqual(plan.active, anyDemand, label)
                    }
                }
            }
        }
    }

    // MARK: - AN4 A19 — record-capability, and the demand round trip a close/open performs

    /// `isRecordCapable` is the fact the shutter's new session-posture guard turns on, so which postures own it
    /// is not an implementation detail — it decides whether a mic-on clip records or is refused. Exactly one
    /// row qualifies. The `.playback` rows are the interesting negatives: they are ACTIVE and they make sound,
    /// which is precisely why "the session is up" was never the same question as "the session can record".
    func test_onlyTheMicrophoneRow_isRecordCapable() {
        for playback in [true, false] {
            XCTAssertTrue(AppAudioSessionPlan.resolve(microphone: true, playback: playback).isRecordCapable,
                          "the microphone row must be able to record (playback=\(playback))")
        }
        XCTAssertFalse(AppAudioSessionPlan.resolve(microphone: false, playback: true).isRecordCapable)
        XCTAssertFalse(AppAudioSessionPlan.resolve(microphone: false, playback: false).isRecordCapable,
                       "the polite ambient default must never read as record-capable — that is the A19 state")
        XCTAssertFalse(AppAudioSessionPlan.resolve(microphone: false, playback: false,
                                                   spokenPrompt: true).isRecordCapable)
        XCTAssertFalse(AppAudioSessionPlan.resolve(microphone: false, playback: false,
                                                   audibleCue: true).isRecordCapable)
    }

    /// THE MECHANISM A19 FIXED, at the only layer a test can reach it.
    ///
    /// `CameraSession.start()` no-ops entirely under the XCTest host (`isHostedTest`), so the restore itself is
    /// device-only and is NOT what this asserts. What it does assert is the contract `start()` now leans on: a
    /// close drops the microphone demand and resolves the shared session back to a posture that cannot record,
    /// and only a matching RAISE puts a record-capable posture back. Before A19 nothing performed that raise on
    /// any open after the first, and this is the fact that made the resulting clip silent.
    @MainActor
    func test_closeThenReopen_restoresARecordCapablePosture_whenTheMicIsOn() {
        let camera = NSObject()   // stands in for the `CameraSession` that owns the demand
        defer { AppAudioSession.shared.drop(.microphone, owner: camera) }

        // Camera open, mic on — `applyAudioSession()` raises.
        XCTAssertTrue(AppAudioSession.shared.raise(.microphone, owner: camera))
        XCTAssertTrue(AppAudioSession.shared.isRaised(.microphone))
        XCTAssertEqual(AppAudioSession.shared.appliedPlan?.isRecordCapable, true)

        // `stop()` — the demand goes with the camera, and the posture stops being able to record.
        XCTAssertTrue(AppAudioSession.shared.drop(.microphone, owner: camera))
        XCTAssertFalse(AppAudioSession.shared.isRaised(.microphone))
        XCTAssertEqual(AppAudioSession.shared.appliedPlan?.isRecordCapable, false)

        // `start()` — and this raise is the half that did not exist. Without it the next clip is silent.
        XCTAssertTrue(AppAudioSession.shared.raise(.microphone, owner: camera))
        XCTAssertTrue(AppAudioSession.shared.isRaised(.microphone))
        XCTAssertEqual(AppAudioSession.shared.appliedPlan?.isRecordCapable, true)
    }

    /// The muted case must stay untouched by the same round trip: a close and a re-open with the mic OFF leave
    /// the polite, non-recording default in force. The restore `start()` performs is symmetric with `stop()`,
    /// not unconditional — a camera open must never claim a microphone the photographer did not ask for.
    @MainActor
    func test_closeThenReopen_leavesThePolitePosture_whenTheMicIsOff() {
        let camera = NSObject()
        defer { AppAudioSession.shared.drop(.microphone, owner: camera) }

        // Mic off: `applyAudioSession()` DROPS on both the open and the close, so nothing is ever raised.
        XCTAssertTrue(AppAudioSession.shared.drop(.microphone, owner: camera))
        XCTAssertFalse(AppAudioSession.shared.isRaised(.microphone))
        XCTAssertEqual(AppAudioSession.shared.appliedPlan?.isRecordCapable, false)

        XCTAssertTrue(AppAudioSession.shared.drop(.microphone, owner: camera))
        XCTAssertFalse(AppAudioSession.shared.isRaised(.microphone))
        XCTAssertEqual(AppAudioSession.shared.appliedPlan?.isRecordCapable, false)
    }
}
