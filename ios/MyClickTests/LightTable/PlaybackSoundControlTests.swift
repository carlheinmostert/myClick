import XCTest
@testable import MyClick

/// AN4 Part 2 — the three-state playback sound control's whole state machine.
///
/// `PlaybackSoundState.resolve` is a pure function of two inputs (does the asset carry audio, has the user
/// asked for sound), so the entire product behaviour of the control is checkable with no device, no
/// simulator, no audio hardware and no asset. Four surfaces read this one function — the film strip's control
/// band, the loupe's video transport, the loupe's Live key-photo scrub and the Stream — which is exactly why
/// it is worth pinning exhaustively: a drift here shows up as three surfaces disagreeing about one clip.
final class PlaybackSoundControlTests: XCTestCase {

    // MARK: - The exhaustive truth table

    /// Every combination of `hasAudio` (true / false / nil) against `userWantsSound` (true / false). Six
    /// cases, all six stated, no wildcards — the two INERT states are the ones a user will confuse, so none
    /// of them is left to be inferred from a rule.
    func test_resolve_coversEveryCombination() {
        // The clip has sound: the user's choice is what decides.
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: true, userWantsSound: true), .on)
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: true, userWantsSound: false), .mutedByUser)

        // The clip has NO sound: `noAudio` regardless of what the user last asked for. That is not a corner
        // case — the sound choice is remembered for the run of the app on EVERY surface (A79; it was the Light
        // Table alone under decision 5), so paging from a mic-on clip onto a silent one — or opening a silent
        // one in the Stream — arrives here with `userWantsSound == true` routinely.
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: false, userWantsSound: true), .noAudio)
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: false, userWantsSound: false), .noAudio)

        // The probe has not resolved: unknown, whatever the user wants. `isReady` is set synchronously by
        // `EmbeddedRenderMovieController.load` while this probe is still in flight, so the transport row is
        // already interactive during this window and the state genuinely occurs on screen.
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: nil, userWantsSound: true), .unknown)
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: nil, userWantsSound: false), .unknown)
    }

    /// Every surface STARTS MUTED (decision 2) — the shared `PlaybackSoundPreference` defaults to false — so
    /// this is the state that paints on the first sound-bearing clip of an app run. Pinned separately from the
    /// table above because it is a product promise, not an arithmetic consequence.
    ///
    /// IT USED TO STAND FOR MORE THAN THAT. Until A79 the Stream reset the choice on every clip, so "opens
    /// muted" was a per-CLIP promise there and a per-RUN one on the Light Table. Carl reversed that (AN4
    /// decision 5); what survives here is the launch default, which is unchanged. `StreamSoundPreferenceTests`
    /// pins the remembering that replaced the per-clip reset.
    func test_resolve_aSoundBearingClipOpensMuted() {
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: true, userWantsSound: false), .mutedByUser)
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: true, userWantsSound: false).glyphName,
                       "speaker.slash.fill")
    }

    // MARK: - The glyphs (SHAPE is the state signal, never colour)

    /// The three shapes Carl specified, spelled out. `noAudio` is a DIFFERENT SHAPE rather than a dimmed mute
    /// glyph on purpose: "you muted this" and "this clip has no sound" are precisely the two states a user
    /// will confuse, and dimming alone does not separate them.
    func test_glyphs_areTheSpecifiedShapes() {
        XCTAssertEqual(PlaybackSoundState.on.glyphName, "speaker.wave.2.fill")
        XCTAssertEqual(PlaybackSoundState.mutedByUser.glyphName, "speaker.slash.fill")
        XCTAssertEqual(PlaybackSoundState.noAudio.glyphName, "waveform.slash")
    }

    /// THE PIN THAT MATTERS MOST HERE. `unknown` must NOT borrow the `waveform.slash` shape.
    ///
    /// `waveform.slash` is a POSITIVE CLAIM that the clip has no sound. During the probe window we do not know
    /// that, and asserting it and then contradicting it a beat later is the exact flicker folding the probe
    /// into the duration load exists to avoid. A neutral speaker — no waves, no slash — makes no claim in
    /// either direction, which is the honest thing to show while the answer is still loading.
    func test_unknown_doesNotClaimTheClipHasNoSound() {
        XCTAssertNotEqual(PlaybackSoundState.unknown.glyphName, PlaybackSoundState.noAudio.glyphName)
        XCTAssertNotEqual(PlaybackSoundState.unknown.glyphName, "waveform.slash")
        XCTAssertFalse(PlaybackSoundState.unknown.glyphName.contains("slash"),
                       "a slashed glyph asserts an absence we have not established yet")
        XCTAssertEqual(PlaybackSoundState.unknown.glyphName, "speaker.fill")
    }

    /// All four shapes distinct: the state is carried by FORM. Monochrome throughout (house rule) — nothing
    /// here returns a colour, and there is no colour parameter to return one through.
    func test_glyphs_areAllDistinct() {
        let glyphs = [PlaybackSoundState.on, .mutedByUser, .noAudio, .unknown].map(\.glyphName)
        XCTAssertEqual(Set(glyphs).count, glyphs.count, "two states sharing a glyph is two states the user cannot tell apart")
    }

    // MARK: - Interactivity + dimming

    /// Only the two states with a real choice behind them are tappable. Offering an unmute that cannot sound
    /// — or that we cannot yet honestly promise will — is the fake-transport failure these surfaces' play
    /// controls have always refused.
    func test_onlyTheDecidedStatesAreInteractive() {
        XCTAssertTrue(PlaybackSoundState.on.isInteractive)
        XCTAssertTrue(PlaybackSoundState.mutedByUser.isInteractive)
        XCTAssertFalse(PlaybackSoundState.noAudio.isInteractive)
        XCTAssertFalse(PlaybackSoundState.unknown.isInteractive)
    }

    /// Dimming tracks interactivity exactly, so the look and the hit test can never disagree — a full-opacity
    /// glyph that does nothing, or a dimmed one that works, are both lies about the control.
    func test_dimmingTracksInteractivity() {
        for state in [PlaybackSoundState.on, .mutedByUser, .noAudio, .unknown] {
            XCTAssertEqual(state.glyphOpacity, state.isInteractive ? 1 : 0.5,
                           "\(state) dims inconsistently with whether it can be tapped")
        }
    }

    /// The inert states describe the CLIP rather than naming an action the control cannot perform. A
    /// VoiceOver user hearing "Unmute sound" on a silent clip is being offered something that does not exist.
    func test_accessibilityLabels_doNotOfferAnImpossibleAction() {
        XCTAssertEqual(PlaybackSoundState.on.accessibilityLabel, "Mute sound")
        XCTAssertEqual(PlaybackSoundState.mutedByUser.accessibilityLabel, "Unmute sound")
        XCTAssertEqual(PlaybackSoundState.noAudio.accessibilityLabel, "This clip has no sound")
        XCTAssertEqual(PlaybackSoundState.unknown.accessibilityLabel, "Checking for sound")
        for state in [PlaybackSoundState.noAudio, .unknown] {
            XCTAssertFalse(state.accessibilityLabel.lowercased().contains("unmute"),
                           "\(state) must not read as an offer to unmute")
        }
    }

    /// The two Light Table surfaces that still carry a sound glyph have DISTINCT accessibility identifiers, so a
    /// device test can tell the loupe's plain-video glyph from the Live scrub's. The strip's third identifier
    /// went with the band's transport row (C5).
    func test_identifiers_areDistinctPerSurface() {
        let ids = [PlaybackSoundControlIdentifier.strip,
                   PlaybackSoundControlIdentifier.loupeVideo,
                   PlaybackSoundControlIdentifier.loupeLive]
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertFalse(ids.contains(where: \.isEmpty))
    }

    /// A45 — THE FILMSTRIP'S GLYPH IS BACK, and under the name it had before. Two commits four hours apart on
    /// different worklines took it out between them: one deleted the band's transport row, the other had just
    /// mounted the glyph inside that row. Nothing in the state machine changed; only its host did.
    func test_theStripSurfaceHasAnIdentifierAgain() {
        XCTAssertEqual(PlaybackSoundControlIdentifier.strip, "strip.video.sound",
                       "the same string it carried before the deletion — device notes naming it still mean this")
    }

    // MARK: - A45: a probe that belongs to a DIFFERENT clip is not an answer about this one

    /// The strip's player is loaded asynchronously, so between paging onto a clip and its decrypt landing the
    /// surface still holds the PREVIOUS clip's asset — and its `hasAudioTrack`. Page from a mic-on clip onto a
    /// silent one and a naive read would say "you muted this" about a clip with no sound at all.
    func test_resolve_aProbeFromAnotherClipIsDiscarded_notBelieved() {
        for wantsSound in [true, false] {
            for probe in [true, false] {
                XCTAssertEqual(
                    PlaybackSoundState.resolve(hasAudio: probe, userWantsSound: wantsSound,
                                               probeBelongsToThisClip: false),
                    .unknown,
                    "a stale probe (hasAudio: \(probe)) must yield .unknown, never a claim about this clip")
            }
        }
    }

    /// THE MUTATION GUARD for the flag above: with the probe owned by this clip the overload must be the plain
    /// `resolve`, term for term. An implementation that ignored `probeBelongsToThisClip` would pass the test
    /// above only if it always returned `.unknown`, and this is what stops that.
    func test_resolve_anOwnedProbeBehavesExactlyLikeThePlainResolve() {
        for hasAudio in [true, false, nil] as [Bool?] {
            for wantsSound in [true, false] {
                XCTAssertEqual(
                    PlaybackSoundState.resolve(hasAudio: hasAudio, userWantsSound: wantsSound,
                                               probeBelongsToThisClip: true),
                    PlaybackSoundState.resolve(hasAudio: hasAudio, userWantsSound: wantsSound),
                    "owned probe (hasAudio: \(String(describing: hasAudio))) must not change the answer")
            }
        }
    }

    /// And the state a discarded probe lands in must be the INERT one. `.unknown` is dimmed and non-interactive
    /// on purpose — offering an unmute we cannot promise will sound is the fake-transport failure this control
    /// exists to refuse — and it must NOT borrow `.noAudio`'s shape, which is a positive claim.
    func test_aDiscardedProbeIsInert_andMakesNoClaimAboutTheClip() {
        let state = PlaybackSoundState.resolve(hasAudio: true, userWantsSound: true,
                                               probeBelongsToThisClip: false)
        XCTAssertFalse(state.isInteractive)
        XCTAssertNotEqual(state.glyphName, PlaybackSoundState.noAudio.glyphName,
                          "'not yet known' must never draw as 'this clip has no sound'")
    }
}
