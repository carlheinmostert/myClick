// MyClickTests/EnrolmentSpeechTests.swift
//
// Tests for the PURE speak-decision seam (EnrolmentSpeech.swift): the phrasing map (terse on-screen →
// natural spoken English), prompt RESOLUTION (precedence across the model's three published signals), and
// the SpeechGate dedupe (speak-once-per-distinct-prompt; replace on change; silence resets memory).
//
// These are pure value-type tests — no AVSpeechSynthesizer, no audio session, no camera, no simulator —
// so they run everywhere including hosted CI (unlike the camera-backed EnrolmentModelTests).

import XCTest
@testable import MyClick

final class EnrolmentSpeechTests: XCTestCase {

    // MARK: - Resolution (precedence across the published signals)

    func test_resolve_countdownBeatsEverything() {
        // A running countdown owns the screen before the harvest arms — it beats a lost lock and a nudge.
        let p = EnrolmentPrompt.resolve(countdown: 3, subjectLockLost: true, name: "Mia",
                                        nudge: "Slowly turn your head to the left")
        XCTAssertEqual(p, .countdown(3))
    }

    func test_resolve_lockLostBeatsNudge() {
        let p = EnrolmentPrompt.resolve(countdown: nil, subjectLockLost: true, name: "Mia",
                                        nudge: "Slowly turn your head to the left")
        XCTAssertEqual(p, .findSubject(name: "Mia"))
    }

    func test_resolve_nudgeWhenPresent() {
        let p = EnrolmentPrompt.resolve(countdown: nil, subjectLockLost: false, name: "Mia",
                                        nudge: "Slowly tip your head up")
        XCTAssertEqual(p, .pose(onScreen: "Slowly tip your head up"))
    }

    func test_resolve_silentWhenNothing() {
        XCTAssertEqual(EnrolmentPrompt.resolve(countdown: nil, subjectLockLost: false, name: "Mia",
                                               nudge: nil), .silent)
    }

    func test_resolve_blankNudgeIsSilent() {
        // The view uses a single blank space " " to hold the layout height; that must not speak.
        XCTAssertEqual(EnrolmentPrompt.resolve(countdown: nil, subjectLockLost: false, name: "Mia",
                                               nudge: " "), .silent)
    }

    // MARK: - Phrasing map (the on-screen text is NEVER changed; only the spoken form is softened)

    func test_everyPoseNudgeHasASpokenPhrase() {
        // The map must cover EVERY pose's on-screen nudge, so a turning operator never hears the raw terse
        // form for a known pose. If a nudge's copy changes, this round-trip fails until the map is updated.
        for pose in EnrolmentPose.allCases {
            let spoken = EnrolmentPrompt.spokenPose(for: pose.nudge)
            XCTAssertFalse(spoken.isEmpty, "no spoken phrase for pose \(pose.name)")
            XCTAssertNotNil(EnrolmentPrompt.poseSpeechMap[pose.nudge],
                            "pose \(pose.name) nudge '\(pose.nudge)' is not in the phrasing map")
        }
    }

    func test_phrasingMapSoftensTerseDirections() {
        // The spoken form adds the gentle words the ear expects ("to the") that read as clutter on screen, and
        // leads with "Slowly" to match the on-screen nudge (AF26).
        XCTAssertEqual(EnrolmentPrompt.spokenPose(for: "Slowly turn your head to the left"),
                       "Slowly turn your head to the left.")
        XCTAssertEqual(EnrolmentPrompt.spokenPose(for: "Slowly turn your head to the right"),
                       "Slowly turn your head to the right.")
        XCTAssertEqual(EnrolmentPrompt.spokenPose(for: "Slowly turn left and tip your chin up"),
                       "Slowly turn to the left and tip your chin up.")
    }

    func test_unknownNudgeFallsThroughUnchanged() {
        // Fail-soft: an unmapped string is spoken verbatim rather than dropped to silence.
        XCTAssertEqual(EnrolmentPrompt.spokenPose(for: "Hold still"), "Hold still")
    }

    func test_poseSpokenPhrase() {
        XCTAssertEqual(EnrolmentPrompt.pose(onScreen: "Slowly tip your head down").spokenPhrase,
                       "Slowly tip your head down.")
    }

    // MARK: - Countdown phrasing

    func test_countdownSpeaksWords() {
        XCTAssertEqual(EnrolmentPrompt.countdown(3).spokenPhrase, "Three.")
        XCTAssertEqual(EnrolmentPrompt.countdown(2).spokenPhrase, "Two.")
        XCTAssertEqual(EnrolmentPrompt.countdown(1).spokenPhrase, "One.")
    }

    // MARK: - Find-subject phrasing (name interpolation)

    func test_findSubjectInterpolatesName() {
        XCTAssertEqual(EnrolmentPrompt.findSubject(name: "Mia").spokenPhrase, "Find Mia again.")
    }

    func test_findSubjectBlankNameFallsBackToThem() {
        XCTAssertEqual(EnrolmentPrompt.findSubject(name: "   ").spokenPhrase, "Find them again.")
    }

    func test_silentHasNoPhrase() {
        XCTAssertNil(EnrolmentPrompt.silent.spokenPhrase)
    }

    // MARK: - SpeechGate dedupe (speak-once-per-distinct-prompt)

    func test_gate_speaksFirstPrompt() {
        var gate = SpeechGate()
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly turn your head to the left")),
                       .speak("Slowly turn your head to the left."))
    }

    func test_gate_doesNotRepeatSamePrompt() {
        var gate = SpeechGate()
        _ = gate.advance(.pose(onScreen: "Slowly turn your head to the left"))
        // The SAME pose held across frames must NOT re-speak — this is the no-per-frame-babble guarantee.
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly turn your head to the left")), .stay)
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly turn your head to the left")), .stay)
    }

    func test_gate_speaksOnChange_replacingPrior() {
        var gate = SpeechGate()
        _ = gate.advance(.pose(onScreen: "Slowly turn your head to the left"))
        // A NEW pose re-speaks (the coordinator cancels/replaces the prior utterance).
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly tip your head up")),
                       .speak("Slowly tip your head up."))
    }

    func test_gate_countdownTicksEachSpeak() {
        var gate = SpeechGate()
        XCTAssertEqual(gate.advance(.countdown(3)), .speak("Three."))
        XCTAssertEqual(gate.advance(.countdown(2)), .speak("Two."))
        XCTAssertEqual(gate.advance(.countdown(1)), .speak("One."))
        // A repeated tick (defensive) does not double-speak.
        XCTAssertEqual(gate.advance(.countdown(1)), .stay)
    }

    func test_gate_silenceResetsMemory_soRepeatSpeaksAfresh() {
        var gate = SpeechGate()
        _ = gate.advance(.pose(onScreen: "Slowly turn your head to the left"))
        // A quiet gap clears the memory...
        XCTAssertEqual(gate.advance(.silent), .stay)
        XCTAssertNil(gate.lastSpoken)
        // ...so the SAME phrase after the gap speaks again rather than being suppressed as a duplicate.
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly turn your head to the left")),
                       .speak("Slowly turn your head to the left."))
    }

    func test_gate_lockLostThenSamePose_reSpeaks() {
        // Realistic sweep: a pose, then the lock is lost (find-subject speaks), then the SAME pose returns —
        // it must re-speak because the find-subject line interrupted it.
        var gate = SpeechGate()
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly turn your head to the right")),
                       .speak("Slowly turn your head to the right."))
        XCTAssertEqual(gate.advance(.findSubject(name: "Mia")), .speak("Find Mia again."))
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly turn your head to the right")),
                       .speak("Slowly turn your head to the right."))
    }

    func test_gate_findSubject_nameChangeReSpeaks() {
        var gate = SpeechGate()
        XCTAssertEqual(gate.advance(.findSubject(name: "Mia")), .speak("Find Mia again."))
        // Same lost state, same name → no repeat.
        XCTAssertEqual(gate.advance(.findSubject(name: "Mia")), .stay)
        // A different person (rename / new sitting) → re-speaks.
        XCTAssertEqual(gate.advance(.findSubject(name: "Theo")), .speak("Find Theo again."))
    }

    func test_gate_resetForgetsLastSpoken() {
        var gate = SpeechGate()
        _ = gate.advance(.pose(onScreen: "Slowly turn your head to the left"))
        gate.reset()
        XCTAssertNil(gate.lastSpoken)
        // After reset the first prompt speaks again even if it matches the last one from before.
        XCTAssertEqual(gate.advance(.pose(onScreen: "Slowly turn your head to the left")),
                       .speak("Slowly turn your head to the left."))
    }

    // MARK: - Directed director (item C): announce each active target once on advance

    /// The voice-as-director (item C): as the directed cursor advances, the active target's nudge is written
    /// into `model.nudge`, resolving to a `.pose` prompt. The gate must speak each DISTINCT target exactly
    /// once (no per-frame re-speak while a target is held), and a subject-lock-lost interrupt must take
    /// precedence (find-subject speaks over the announcement), with the active target re-speaking on
    /// re-acquisition. This drives the same pure seam the model feeds via the published nudge stream.
    func test_directed_voiceAnnouncesEachTargetOnce() {
        var gate = SpeechGate()
        let straight = EnrolmentPose.straight.nudge
        let smile = EnrolmentPose.smile.nudge

        func resolvePose(_ nudge: String) -> EnrolmentPrompt {
            EnrolmentPrompt.resolve(countdown: nil, subjectLockLost: false, name: "Mia", nudge: nudge)
        }

        // Target 1 (straight) becomes active: spoken once.
        XCTAssertEqual(gate.advance(resolvePose(straight)),
                       .speak(EnrolmentPrompt.spokenPose(for: straight)))
        // Held across frames (the same active target): no re-speak.
        XCTAssertEqual(gate.advance(resolvePose(straight)), .stay)
        XCTAssertEqual(gate.advance(resolvePose(straight)), .stay)

        // Advance to target 2 (smile): spoken once.
        XCTAssertEqual(gate.advance(resolvePose(smile)),
                       .speak(EnrolmentPrompt.spokenPose(for: smile)))
        XCTAssertEqual(gate.advance(resolvePose(smile)), .stay)

        // Subject lock lost mid-target: find-subject INTERRUPTS the announcement (precedence in resolve).
        let lost = EnrolmentPrompt.resolve(countdown: nil, subjectLockLost: true, name: "Mia", nudge: smile)
        XCTAssertEqual(lost, .findSubject(name: "Mia"), "lock-lost beats the pose announcement")
        XCTAssertEqual(gate.advance(lost), .speak("Find Mia again."))

        // On re-acquisition the active target re-speaks (the interrupt cleared the gate's pose memory).
        XCTAssertEqual(gate.advance(resolvePose(smile)),
                       .speak(EnrolmentPrompt.spokenPose(for: smile)),
                       "the active target re-speaks once the subject is re-acquired")
    }
}
