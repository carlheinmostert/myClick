// MyClickTests/AppSettingsTests.swift
import XCTest
@testable import MyClick
#if MYCLICK_DEVELOPER
import RecognitionKit
#endif

final class AppSettingsTests: XCTestCase {
    private func suite() -> UserDefaults {
        let d = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        return d
    }

    // Review standardises on Exposé (issue #71): the next-card-style setting was removed, so the
    // value is fixed rather than stored/selectable.
    func test_cardAdvanceStyleIsAlwaysExpose() {
        XCTAssertEqual(AppSettings(defaults: suite()).cardAdvanceStyle, .expose)
    }

    func test_shutterLatencyDefaultsOff() {
        XCTAssertFalse(AppSettings(defaults: suite()).showShutterLatency)
    }

    func test_shutterLatencyPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.showShutterLatency = true
        let b = AppSettings(defaults: d)
        XCTAssertTrue(b.showShutterLatency)
    }

    // The camera diagnostic gets its own toggle (issue #102), independent of the capture-quality readout.
    func test_cameraDiagnosticDefaultsOff() {
        XCTAssertFalse(AppSettings(defaults: suite()).showCameraDiagnostic)
    }

    func test_cameraDiagnosticPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.showCameraDiagnostic = true
        let b = AppSettings(defaults: d)
        XCTAssertTrue(b.showCameraDiagnostic)
    }

    // The capture threshold seeds from its 0.5 default on first run (an absent key must NOT read back as
    // 0.0, which would mean "capture every frame"). Not dev-gated: EnrolmentModel reads it in all builds.
    func test_captureThresholdDefaultsToConstant() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(s.captureThreshold, AppSettings.captureThresholdDefault, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.captureThresholdDefault, 0.5, accuracy: 1e-9)
    }

    func test_captureThresholdPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.captureThreshold = 0.62
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.captureThreshold, 0.62, accuracy: 1e-9)
    }

    // MARK: - Biometric-responsibility acknowledgment (feedback item 1)

    // A fresh install has acknowledged nothing (key absent -> 0), so the first enrol attempt must show the
    // gate against the current note version.
    func test_acknowledgedResponsibilityVersionDefaultsToZero() {
        XCTAssertEqual(AppSettings(defaults: suite()).acknowledgedResponsibilityVersion, 0)
        XCTAssertTrue(ResponsibilityGate.requiresAcknowledgment(
            acknowledgedVersion: AppSettings(defaults: suite()).acknowledgedResponsibilityVersion,
            currentVersion: ResponsibilityNote.version))
    }

    func test_acknowledgedResponsibilityVersionPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.acknowledgedResponsibilityVersion = ResponsibilityNote.version
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.acknowledgedResponsibilityVersion, ResponsibilityNote.version)
    }

    // The gate fires when the acknowledged version is older than the current note version...
    func test_gateRequiresAcknowledgmentWhenAcknowledgedIsOlder() {
        XCTAssertTrue(ResponsibilityGate.requiresAcknowledgment(acknowledgedVersion: 0, currentVersion: 1))
        XCTAssertTrue(ResponsibilityGate.requiresAcknowledgment(acknowledgedVersion: 1, currentVersion: 2))
    }

    // ...and does NOT fire when the user has already acknowledged the current version (proceed straight to
    // enrolment, no sheet).
    func test_gateProceedsWithoutSheetWhenAcknowledgedEqualsCurrent() {
        XCTAssertFalse(ResponsibilityGate.requiresAcknowledgment(acknowledgedVersion: 1, currentVersion: 1))
        // Defensive: a stored value ahead of the current note (e.g. a downgrade) must not re-fire.
        XCTAssertFalse(ResponsibilityGate.requiresAcknowledgment(acknowledgedVersion: 2, currentVersion: 1))
    }

    // Acknowledging records the current version, after which the gate no longer fires at that version.
    func test_acknowledgingSetsAcknowledgedToCurrentAndClearsGate() {
        let s = AppSettings(defaults: suite())
        XCTAssertTrue(ResponsibilityGate.requiresAcknowledgment(
            acknowledgedVersion: s.acknowledgedResponsibilityVersion))
        // Simulate the "I understand" action.
        s.acknowledgedResponsibilityVersion = ResponsibilityNote.version
        XCTAssertEqual(s.acknowledgedResponsibilityVersion, ResponsibilityNote.version)
        XCTAssertFalse(ResponsibilityGate.requiresAcknowledgment(
            acknowledgedVersion: s.acknowledgedResponsibilityVersion))
    }

    // Bumping the note version re-triggers the gate for a user who acknowledged the previous wording.
    func test_bumpingNoteVersionReTriggersGate() {
        let alreadyAcknowledged = ResponsibilityNote.version
        // A future wording change bumps the version; the previously-acknowledged user is now stale.
        let bumpedVersion = ResponsibilityNote.version + 1
        XCTAssertFalse(ResponsibilityGate.requiresAcknowledgment(
            acknowledgedVersion: alreadyAcknowledged, currentVersion: ResponsibilityNote.version))
        XCTAssertTrue(ResponsibilityGate.requiresAcknowledgment(
            acknowledgedVersion: alreadyAcknowledged, currentVersion: bumpedVersion))
    }

    // MARK: - Pause detection during burst (wave-suspend-detect — the rapid-fire MEMORY lever)

    // The lever DEFAULTS ON: it is the intended fix, so a fresh install must ship with it enabled. An absent
    // UserDefaults key must NOT read back as false (UserDefaults.bool's default), which would ship it off.
    func test_pauseDetectionDuringBurstDefaultsTrue() {
        XCTAssertTrue(AppSettings(defaults: suite()).pauseDetectionDuringBurst)
        XCTAssertTrue(AppSettings.pauseDetectionDuringBurstDefault)
    }

    // The static reader (used by the camera at open, with no AppSettings instance in hand) also defaults to
    // TRUE when the key is unset, matching the instance.
    func test_storedPauseDetectionDuringBurstDefaultsTrueWhenUnset() {
        XCTAssertTrue(AppSettings.storedPauseDetectionDuringBurst(defaults: suite()))
    }

    // Flipping the lever persists across instances, and the static reader sees the same persisted value the
    // instance does (the camera re-sources via the static reader at open).
    func test_pauseDetectionDuringBurstPersistsAndStaticReaderMatches() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.pauseDetectionDuringBurst = false              // turn the lever OFF (the A/B baseline)
        let b = AppSettings(defaults: d)
        XCTAssertFalse(b.pauseDetectionDuringBurst)
        XCTAssertFalse(AppSettings.storedPauseDetectionDuringBurst(defaults: d))
        // ...and back on.
        b.pauseDetectionDuringBurst = true
        XCTAssertTrue(AppSettings.storedPauseDetectionDuringBurst(defaults: d))
    }

    // Spoken pose prompts DEFAULT ON: the voice is most needed exactly where the screen is useless
    // (front-camera self-enrolment), so a fresh install ships with it enabled. An absent UserDefaults key
    // must NOT read back as false (UserDefaults.bool's default), which would ship the voice off.
    func test_spokenPosePromptsDefaultsTrue() {
        XCTAssertTrue(AppSettings(defaults: suite()).spokenPosePrompts)
        XCTAssertTrue(AppSettings.spokenPosePromptsDefault)
    }

    // The toggle persists across instances (UserDefaults-backed), so a flip survives relaunch.
    func test_spokenPosePromptsPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.spokenPosePrompts = false
        XCTAssertFalse(AppSettings(defaults: d).spokenPosePrompts)
        let b = AppSettings(defaults: d)
        b.spokenPosePrompts = true
        XCTAssertTrue(AppSettings(defaults: d).spokenPosePrompts)
    }

    #if MYCLICK_DEVELOPER
    // AI3 (fail-closed): the dev-only threshold override seeds from the 0.50 fail-closed dev STOPGAP
    // (`matchThresholdDevDefault`), NOT the 0.40 constant, on first run — an absent key must NOT read back
    // as 0.0 (a nonsense threshold), AND a fresh developer build must run stricter after the IMG_3260
    // stranger-child false-accept (cosine 0.456 > 0.40). `effectiveMatchThreshold` mirrors it.
    func test_matchThresholdOverrideDefaultsToDevStopgap() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(AppSettings.matchThresholdDevDefault, 0.5, accuracy: 1e-9)
        XCTAssertEqual(s.matchThresholdOverride, AppSettings.matchThresholdDevDefault, accuracy: 1e-9)
        XCTAssertEqual(s.effectiveMatchThreshold, AppSettings.matchThresholdDevDefault, accuracy: 1e-9)
    }

    // AI3: the dev stopgap moves only the DEV seed — the canonical calibrated constant the release/production
    // path reads (`Matcher.defaultThreshold`) is untouched at 0.40, and the two are deliberately DIFFERENT
    // numbers with the dev seed STRICTER (higher). If they ever coincide again, either the stopgap was
    // silently reverted or the production constant was moved — both are changes that must be deliberate.
    func test_devStopgapDivergesFromReleaseConstantWhichStays040() {
        XCTAssertEqual(Matcher.defaultThreshold, 0.40, accuracy: 1e-9,
                       "the release/production match constant must stay the calibrated 0.40")
        XCTAssertGreaterThan(AppSettings.matchThresholdDevDefault, Matcher.defaultThreshold,
                             "the dev stopgap must be STRICTER (higher) than the shipped 0.40 constant — fail-closed")
    }

    func test_matchThresholdOverridePersistsAndStaticReaderMatches() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.matchThresholdOverride = 0.55
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.matchThresholdOverride, 0.55, accuracy: 1e-9)
        // The construction-time static reader sees the same persisted value the instance does.
        XCTAssertEqual(AppSettings.storedEffectiveMatchThreshold(defaults: d), 0.55, accuracy: 1e-9)
    }

    // AI3: the construction-time static reader also falls back to the 0.50 dev stopgap when unset (the
    // pipeline built before an AppSettings instance exists must run at the same stricter dev seed).
    func test_storedEffectiveMatchThresholdDefaultsToDevStopgapWhenUnset() {
        XCTAssertEqual(AppSettings.storedEffectiveMatchThreshold(defaults: suite()),
                       AppSettings.matchThresholdDevDefault, accuracy: 1e-9)
    }

    // The dev-only tiled-detector floor override (#130 / closing #51) seeds from the calibrated 0.06
    // constant on first run (an absent key must NOT read back as 0.0, which would accept every in-tile
    // detection). Symmetric to the match-threshold override.
    func test_minFaceRatioOverrideDefaultsToConstant() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(s.minFaceRatioOverride, TiledFaceDetector.defaultMinFaceRatioInTile, accuracy: 1e-9)
        XCTAssertEqual(TiledFaceDetector.defaultMinFaceRatioInTile, 0.06, accuracy: 1e-9)
    }

    func test_minFaceRatioOverridePersistsAndStaticReaderMatches() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.minFaceRatioOverride = 0.09
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.minFaceRatioOverride, 0.09, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.storedEffectiveMinFaceRatio(defaults: d), 0.09, accuracy: 1e-9)
    }

    func test_storedEffectiveMinFaceRatioDefaultsToConstantWhenUnset() {
        XCTAssertEqual(AppSettings.storedEffectiveMinFaceRatio(defaults: suite()),
                       TiledFaceDetector.defaultMinFaceRatioInTile, accuracy: 1e-9)
    }
    #endif

    // MARK: - Active Click store (Slice 1 — the current recognition context + idempotency stamp)

    // A fresh install has no active Click for any account: an absent key / missing entry reads back
    // as nil (NOT a zero UUID), which is exactly the "create one" signal the provisioner keys on.
    func test_homeClickIDDefaultsToNilWhenUnset() {
        XCTAssertNil(AppSettings.storedHomeClickID(forAccount: UUID(), defaults: suite()))
    }

    // Storing and reading back the active Click round-trips for the same account, and survives a
    // fresh read from the same defaults (UserDefaults-backed → survives relaunch).
    func test_homeClickIDPersistsForAccount() {
        let d = suite()
        let account = UUID()
        let click = UUID()
        XCTAssertNil(AppSettings.storedHomeClickID(forAccount: account, defaults: d))
        AppSettings.storeHomeClickID(click, forAccount: account, defaults: d)
        XCTAssertEqual(AppSettings.storedHomeClickID(forAccount: account, defaults: d), click)
    }

    // The stamp is keyed PER ACCOUNT: storing one account's active Click must not leak to another
    // account (so a sign-out + sign-in as a different person can never read the wrong context).
    func test_homeClickIDIsPerAccount() {
        let d = suite()
        let accountA = UUID(), accountB = UUID()
        let clickA = UUID()
        AppSettings.storeHomeClickID(clickA, forAccount: accountA, defaults: d)
        XCTAssertEqual(AppSettings.storedHomeClickID(forAccount: accountA, defaults: d), clickA)
        XCTAssertNil(AppSettings.storedHomeClickID(forAccount: accountB, defaults: d),
                     "account B must not see account A's active Click")
    }

    // MARK: - Local-roster import-done stamp (Slice 4 — one-time legacy import)

    // A fresh install has imported nothing for any account: an absent key / missing entry reads back
    // as false (NOT crashing), which is exactly the "the import affordance may still show" signal.
    func test_localRosterImportedDefaultsToFalseWhenUnset() {
        XCTAssertFalse(AppSettings.hasImportedLocalRoster(forAccount: UUID(), defaults: suite()))
    }

    // Stamping and reading back the import-done flag round-trips for the same account, and survives a
    // fresh read from the same defaults (UserDefaults-backed → survives relaunch).
    func test_localRosterImportedPersistsForAccount() {
        let d = suite()
        let account = UUID()
        XCTAssertFalse(AppSettings.hasImportedLocalRoster(forAccount: account, defaults: d))
        AppSettings.markLocalRosterImported(forAccount: account, defaults: d)
        XCTAssertTrue(AppSettings.hasImportedLocalRoster(forAccount: account, defaults: d))
    }

    // The stamp is keyed PER ACCOUNT: marking one account imported must not leak to another account
    // (so a sign-out + sign-in as a different person still gets the one-time import offered).
    func test_localRosterImportedIsPerAccount() {
        let d = suite()
        let accountA = UUID(), accountB = UUID()
        AppSettings.markLocalRosterImported(forAccount: accountA, defaults: d)
        XCTAssertTrue(AppSettings.hasImportedLocalRoster(forAccount: accountA, defaults: d))
        XCTAssertFalse(AppSettings.hasImportedLocalRoster(forAccount: accountB, defaults: d),
                       "account B must not inherit account A's import-done stamp")
    }

    // Marking is idempotent — re-marking the same account stays true (a retried/duplicate set is a no-op).
    func test_localRosterImportedMarkIsIdempotent() {
        let d = suite()
        let account = UUID()
        AppSettings.markLocalRosterImported(forAccount: account, defaults: d)
        AppSettings.markLocalRosterImported(forAccount: account, defaults: d)
        XCTAssertTrue(AppSettings.hasImportedLocalRoster(forAccount: account, defaults: d))
    }

    func test_micDefaultsToMuted() {
        // A fresh install must never seize the audio channel: muted by default.
        XCTAssertFalse(AppSettings(defaults: suite()).micEnabled)
    }

    func test_micPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.micEnabled = true
        let b = AppSettings(defaults: d)
        XCTAssertTrue(b.micEnabled)
    }
}
