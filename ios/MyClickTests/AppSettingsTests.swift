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

    // The capture threshold seeds from its default on first run (an absent key must NOT read back as
    // 0.0, which would mean "capture every frame"). Not dev-gated: EnrolmentModel reads it in all builds.
    // DUPC-5: the default is IN LOCKSTEP with `EnrolmentModel.defaultCaptureThreshold` — the single
    // definition site of the quality-gate number — not a second literal pinned here.
    func test_captureThresholdDefaultsToConstant() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(s.captureThreshold, AppSettings.captureThresholdDefault, accuracy: 1e-9)
        XCTAssertEqual(AppSettings.captureThresholdDefault, EnrolmentModel.defaultCaptureThreshold,
                       accuracy: 1e-9)
    }

    // DUPC-5: `RosterStore.correctionQualityGate` deliberately re-declares the enrolment quality gate
    // rather than importing it (the at-rest store must not depend on the enrolment UI layer — its own
    // layering note says so). THIS TEST is the synchroniser: if either side moves alone, it fails here.
    func test_correctionQualityGate_lockstepWithEnrolmentDefault() {
        XCTAssertEqual(RosterStore.correctionQualityGate, EnrolmentModel.defaultCaptureThreshold,
                       accuracy: 1e-9,
                       "PROTOCOL §4.7 step 2: the correction gate must equal the enrolment accept threshold")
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

    // Show zoom pill DEFAULT ON (variant G): absent key must NOT read back as false.
    func test_showZoomPillDefaultsTrue() {
        XCTAssertTrue(AppSettings(defaults: suite()).showZoomPill)
        XCTAssertTrue(AppSettings.showZoomPillDefault)
        XCTAssertTrue(AppSettings.storedShowZoomPill(defaults: suite()))
    }

    func test_showZoomPillPersistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.showZoomPill = false
        XCTAssertFalse(AppSettings(defaults: d).showZoomPill)
        XCTAssertFalse(AppSettings.storedShowZoomPill(defaults: d))
        let b = AppSettings(defaults: d)
        b.showZoomPill = true
        XCTAssertTrue(AppSettings(defaults: d).showZoomPill)
        XCTAssertTrue(AppSettings.storedShowZoomPill(defaults: d))
    }

    #if MYCLICK_DEVELOPER
    // AF87 (single operating point): the dev-only threshold override seeds from the ONE canonical
    // operating point (`Matcher.defaultThreshold`, 0.47), NOT a separate dev stopgap — an absent key must
    // NOT read back as 0.0 (a nonsense threshold), and a fresh developer build starts exactly ON the
    // production cut-off. The old 0.50 `matchThresholdDevDefault` (the second home for the number) is
    // deleted; there is now ONE constant and the slider is a live deviation from it.
    func test_matchThresholdOverrideDefaultsToCanonicalOperatingPoint() {
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(AppSettings.matchThresholdDevSeed, Matcher.defaultThreshold, accuracy: 1e-9)
        XCTAssertEqual(s.matchThresholdOverride, Matcher.defaultThreshold, accuracy: 1e-9)
        XCTAssertEqual(s.effectiveMatchThreshold, Matcher.defaultThreshold, accuracy: 1e-9)
    }

    // AF87: the recognition operating point is a SINGLE number, 0.47 — the measured genuine-match floor
    // Carl chose as the one cut-off stills AND video both read. This is the tripwire AF87 was meant to
    // trip: if it ever moves, that must be a deliberate decision (bench-calibrated), not a silent drift.
    func test_canonicalOperatingPointIs047() {
        XCTAssertEqual(Matcher.defaultThreshold, 0.47, accuracy: 1e-9,
                       "the single recognition operating point must be 0.47 (AF87)")
        // The dev seed IS the constant now — no separate, higher stopgap. One number.
        XCTAssertEqual(AppSettings.matchThresholdDevSeed, Matcher.defaultThreshold, accuracy: 1e-9,
                       "the dev slider seed must be the SAME constant — there is no second home for the number")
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

    // AF87: the construction-time static reader falls back to the SAME canonical operating point when unset
    // (the pipeline built before an AppSettings instance exists must run at the one cut-off, not 0.0).
    func test_storedEffectiveMatchThresholdDefaultsToOperatingPointWhenUnset() {
        XCTAssertEqual(AppSettings.storedEffectiveMatchThreshold(defaults: suite()),
                       Matcher.defaultThreshold, accuracy: 1e-9)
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

    // DUPC-7: `operatingMatchThreshold` is THE one resolution site for the operating match threshold —
    // the former per-call-site flag branches (ViewfinderModel.currentThreshold, ViewfinderView.
    // rosterMatchThreshold, RingNavShell.ringRosterMatchThreshold) all route through it now. Dev-flag
    // branch parity: it must agree with the construction-time reader for a seeded suite (override set)
    // and an unset suite (the canonical seed), and the instance delegate the SwiftUI consumers read must
    // agree with both it and the dev-gated `effectiveMatchThreshold` the views used to read directly.
    func test_operatingMatchThreshold_parityWithStoredResolver() {
        // Seeded override: the resolver returns the persisted slider value.
        let d = suite()
        let a = AppSettings(defaults: d)
        a.matchThresholdOverride = 0.61
        XCTAssertEqual(AppSettings.operatingMatchThreshold(defaults: d),
                       AppSettings.storedEffectiveMatchThreshold(defaults: d), accuracy: 1e-9)
        XCTAssertEqual(AppSettings.operatingMatchThreshold(defaults: d), 0.61, accuracy: 1e-9)
        // The instance delegate reads the SAME suite the static resolver does, and stays value-equal to
        // the dev-gated `effectiveMatchThreshold` (AF87: one live number, wherever it is read from).
        XCTAssertEqual(a.operatingMatchThreshold, AppSettings.operatingMatchThreshold(defaults: d),
                       accuracy: 1e-9)
        XCTAssertEqual(a.operatingMatchThreshold, a.effectiveMatchThreshold, accuracy: 1e-9)
        // Unset suite: the resolver seeds the single canonical operating point, never 0.0.
        XCTAssertEqual(AppSettings.operatingMatchThreshold(defaults: suite()),
                       AppSettings.matchThresholdDevSeed, accuracy: 1e-9)
    }
    #endif

    #if !MYCLICK_DEVELOPER
    // DUPC-7 (flagless builds): the resolver symbol exists in EVERY build; without MYCLICK_DEVELOPER it
    // must collapse to the calibrated constant unconditionally. KNOWN LIMIT: no current build config
    // compiles without the flag (both app configs and the test target define it), so this branch is owed
    // a run when a flagless App Store config first exists — it is written now so that config inherits
    // coverage for free.
    func test_operatingMatchThreshold_isTheCalibratedConstant_withoutDevFlag() {
        XCTAssertEqual(AppSettings.operatingMatchThreshold(defaults: suite()),
                       RecognitionConfig.default.matchThreshold, accuracy: 1e-9)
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

    // MARK: - Feel values (AF80) — Settings > Developer > Feel
    //
    // These write through to PROCESS-GLOBAL tuning singletons, so every test here restores them afterwards:
    // a leaked 12.0 blur would be invisible here and confusing three test files away.

    private func restoreFeelDefaults() {
        GlazeTuning.shared.blur = GlazeTuning.defaultBlur
        GlazeTuning.shared.dim = GlazeTuning.defaultDim
        SpineHandleTuning.shared.width = SpineHandleTuning.defaultWidth
        SpineHandleTuning.shared.fill = SpineHandleTuning.defaultFill
        SpineHandleTuning.shared.rim = SpineHandleTuning.defaultRim
        SpineHandleTuning.shared.gloss = SpineHandleTuning.defaultGloss
        SpineHandleTuning.shared.shadow = SpineHandleTuning.defaultShadow
    }

    /// A fresh install renders the SHIPPED values. This is the whole safety claim of AF80: exposing the dials
    /// changed no default, so an untuned install is bit-identical to before.
    func test_feelValuesDefaultToTheShippedConstants() {
        defer { restoreFeelDefaults() }
        let s = AppSettings(defaults: suite())
        XCTAssertEqual(s.glazeBlur, Double(GlazeTuning.defaultBlur))
        XCTAssertEqual(s.glazeDim, GlazeTuning.defaultDim)
        XCTAssertEqual(s.spineHandleWidth, Double(SpineHandleTuning.defaultWidth))
        XCTAssertEqual(s.spineHandleFill, SpineHandleTuning.defaultFill)
        XCTAssertEqual(s.spineHandleRim, Double(SpineHandleTuning.defaultRim))
        XCTAssertEqual(s.spineHandleGloss, SpineHandleTuning.defaultGloss)
        XCTAssertEqual(s.spineHandleShadow, SpineHandleTuning.defaultShadow)
    }

    /// The point of persisting rather than holding rig state: a feel value's real question is "can I live with
    /// it?", which a force-quit must not erase.
    func test_feelValuesPersistAcrossInstances() {
        defer { restoreFeelDefaults() }
        let d = suite()
        let a = AppSettings(defaults: d)
        a.glazeBlur = 7.5
        a.glazeDim = 0.33
        a.spineHandleWidth = 42
        a.spineHandleFill = 0.44
        a.spineHandleRim = 2.5
        a.spineHandleGloss = 0.66
        a.spineHandleShadow = 0.77
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.glazeBlur, 7.5)
        XCTAssertEqual(b.glazeDim, 0.33)
        XCTAssertEqual(b.spineHandleWidth, 42)
        XCTAssertEqual(b.spineHandleFill, 0.44)
        XCTAssertEqual(b.spineHandleRim, 2.5)
        XCTAssertEqual(b.spineHandleGloss, 0.66)
        XCTAssertEqual(b.spineHandleShadow, 0.77)
    }

    /// Moving a slider must reach the LIVE render with no re-open — the observables are what the real
    /// `PublishBandRack` / `ScrubberHandle` draw from.
    func test_feelValuesWriteThroughToTheLiveObservables() {
        defer { restoreFeelDefaults() }
        let s = AppSettings(defaults: suite())
        s.glazeBlur = 11
        s.glazeDim = 0.5
        s.spineHandleWidth = 30
        s.spineHandleFill = 0.6
        s.spineHandleRim = 3
        s.spineHandleGloss = 0.7
        s.spineHandleShadow = 0.8
        XCTAssertEqual(GlazeTuning.shared.blur, 11)
        XCTAssertEqual(GlazeTuning.shared.dim, 0.5)
        XCTAssertEqual(SpineHandleTuning.shared.width, 30)
        XCTAssertEqual(SpineHandleTuning.shared.fill, 0.6)
        XCTAssertEqual(SpineHandleTuning.shared.rim, 3)
        XCTAssertEqual(SpineHandleTuning.shared.gloss, 0.7)
        XCTAssertEqual(SpineHandleTuning.shared.shadow, 0.8)
    }

    /// A tuned value must survive the relaunch it was persisted for: `init` seeds the live observables, because
    /// `didSet` does not fire during init.
    func test_feelValuesSeedTheLiveObservablesOnInit() {
        defer { restoreFeelDefaults() }
        let d = suite()
        let a = AppSettings(defaults: d)
        a.glazeBlur = 9
        a.spineHandleWidth = 24
        restoreFeelDefaults()   // simulate a fresh process: the singletons start at their in-code defaults
        _ = AppSettings(defaults: d)
        XCTAssertEqual(GlazeTuning.shared.blur, 9)
        XCTAssertEqual(SpineHandleTuning.shared.width, 24)
    }

    /// The missing-key trap: `UserDefaults.double(forKey:)` returns 0.0 for an absent key, which for these
    /// dials is a live value (a 0 handle width is an invisible scrubber). Absence must read as the default.
    func test_feelValuesTreatAnAbsentKeyAsDefaultNotZero() {
        defer { restoreFeelDefaults() }
        let s = AppSettings(defaults: suite())
        XCTAssertNotEqual(s.spineHandleWidth, 0)
        XCTAssertNotEqual(s.glazeBlur, 0)
        XCTAssertEqual(SpineHandleTuning.shared.width, SpineHandleTuning.defaultWidth)
    }

    /// A real stored ZERO is not absence and must round-trip — the flip side of the trap above. Dim, gloss and
    /// shadow all have 0 as a legitimate, reachable slider position.
    ///
    /// GLOSS IS THE VEHICLE BECAUSE ITS DEFAULT IS NON-ZERO (0.22). Glaze dim used to carry this test and no
    /// longer can: `GlazeTuning.defaultDim` is itself 0 as of build 1907, so a dim that reads 0 proves nothing —
    /// an absent key would read 0 too and the assertion would hold even with the seeding logic broken. The dim
    /// assertions stay as a plain regression guard; gloss is what makes this test able to fail.
    func test_feelValueOfZeroRoundTripsRatherThanRereadingAsDefault() {
        defer { restoreFeelDefaults() }
        let d = suite()
        let a = AppSettings(defaults: d)
        a.spineHandleGloss = 0
        a.glazeDim = 0
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.spineHandleGloss, 0)
        XCTAssertEqual(SpineHandleTuning.shared.gloss, 0)
        XCTAssertEqual(b.glazeDim, 0)
        XCTAssertEqual(GlazeTuning.shared.dim, 0)
    }
}
