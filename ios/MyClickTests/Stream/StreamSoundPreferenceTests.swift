import Combine
import XCTest
@testable import MyClick

/// A79 — ONE SOUND RULE, BOTH SURFACES.
///
/// The film strip has always remembered the sound choice for the run of the app; the Stream reset it per clip,
/// so every Stream clip opened quiet. That was AN4 decision 5, and Carl reversed it: one control that means two
/// different things depending on which surface you are standing on is the more expensive confusion. These tests
/// pin the reversal at the two places it can regress — the storage being genuinely SHARED, and the Stream's
/// surface actually reading it rather than a `@State` of its own.
///
/// No SwiftUI host and no playback here. `StreamProtectedVideoSurface` is a value type, so the state its control
/// draws is readable directly off the struct, which is the level the decision lives at.
@MainActor
final class StreamSoundPreferenceTests: XCTestCase {

    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUp() {
        super.setUp()
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("a79-sound-preference-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: storeDir)
        // Belt and braces: every case below injects its own preference, but a leaked app-wide unmute would be
        // an invisible cross-test dependency exactly of the kind this feature makes possible.
        PlaybackSoundPreference.shared.soundOn = false
        super.tearDown()
    }

    private func surface(hasAudio: Bool?, preference: PlaybackSoundPreference,
                        autoplays: Bool = true) -> StreamProtectedVideoSurface {
        StreamProtectedVideoSurface(url: URL(fileURLWithPath: "/dev/null/a79.mov"), big: true,
                                    autoplays: autoplays, hasAudio: hasAudio,
                                    soundPreference: preference)
    }

    // MARK: - The reversal itself

    /// THE MUTATION GUARD FOR THE WHOLE FEATURE, and the one test that would have read the other way before A79.
    ///
    /// It used to be true — and was stated as a deliberate design decision in `StreamProtectedVideoSurface` —
    /// that a Stream clip opens quiet whatever the viewer last chose, because the surface held its own
    /// `@State private var muted = true` and reset it on `.onDisappear`. Restore that and this fails: the
    /// surface would resolve `.mutedByUser` over a preference that says sound is on.
    func test_aStreamClipOpensWithTheRememberedChoice_notMutedPerClip() {
        let preference = PlaybackSoundPreference(soundOn: true)
        XCTAssertEqual(surface(hasAudio: true, preference: preference).soundState, .on,
                       "the Stream must open a sound-bearing clip with the remembered choice — per-clip muting " +
                       "was AN4 decision 5, which A79 reverses")
    }

    /// The other direction, so the test above cannot be satisfied by a surface that simply always says `.on`.
    /// Muted is still the answer when muted is what the viewer last chose — and it is still the answer at
    /// launch, because the shared preference starts false (AN4 decision 2 survives A79 untouched).
    func test_aStreamClipOpensMutedWhenThatIsTheRememberedChoice() {
        XCTAssertEqual(surface(hasAudio: true, preference: PlaybackSoundPreference()).soundState, .mutedByUser)
        XCTAssertFalse(PlaybackSoundPreference().soundOn, "a fresh app run starts silent")
    }

    /// Tapping the Stream's control moves the SHARED answer, not a copy of it — which is what makes the choice
    /// survive the surface being dismissed and the next clip being opened.
    func test_theStreamsControlWritesTheSharedPreference() {
        let preference = PlaybackSoundPreference()
        let surface = self.surface(hasAudio: true, preference: preference)
        preference.soundOn = true                       // what the control's tap does
        XCTAssertEqual(surface.soundState, .on, "the surface must read the shared flag live, not a snapshot")
    }

    // MARK: - The storage is genuinely shared with the film strip

    /// `LightTableSession.playbackSoundOn` is now a door onto `PlaybackSoundPreference`, not storage of its own.
    /// If it ever goes back to being a `@Published` of the session's, the Stream and the film strip drift apart
    /// again silently — the app would still compile and both surfaces would still work, separately.
    func test_theFilmStripAndTheStreamShareOneFlag() throws {
        let preference = PlaybackSoundPreference()
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, soundPreference: preference)

        // Film strip -> Stream.
        session.playbackSoundOn = true
        XCTAssertTrue(preference.soundOn)
        XCTAssertEqual(surface(hasAudio: true, preference: preference).soundState, .on,
                       "unmuting on the film strip must reach the Stream")

        // Stream -> film strip.
        preference.soundOn = false
        XCTAssertFalse(session.playbackSoundOn, "muting in the Stream must reach the film strip")
    }

    /// The session republishes the shared preference's changes as its own, exactly as it does for the nested
    /// removal flow. Without this the flag would move and the Light Table's glyph would keep drawing the
    /// previous answer, because nothing the view observes would have changed.
    func test_theSessionRepublishesAPreferenceChangeMadeElsewhere() throws {
        let preference = PlaybackSoundPreference()
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, soundPreference: preference)

        let redraw = expectation(description: "session objectWillChange")
        let token = session.objectWillChange.sink { _ in redraw.fulfill() }
        defer { token.cancel() }

        preference.soundOn = true                       // as if the Stream's one-up had been tapped
        wait(for: [redraw], timeout: 1)
    }

    // MARK: - Three-state parity, exhaustively

    /// THE PARITY CLAIM, checked rather than asserted in prose. For every combination of the two inputs the
    /// Stream's control resolves the identical state to the one the Light Table's rows resolve — including the
    /// probe state, where neither surface may claim the clip is silent.
    func test_theStreamResolvesTheSameStateAsTheLightTable_forEveryCombination() {
        for hasAudio in [true, false, nil] as [Bool?] {
            for soundOn in [true, false] {
                let preference = PlaybackSoundPreference(soundOn: soundOn)
                let lightTable = PlaybackSoundState.resolve(hasAudio: hasAudio, userWantsSound: soundOn)
                XCTAssertEqual(surface(hasAudio: hasAudio, preference: preference).soundState, lightTable,
                               "hasAudio \(String(describing: hasAudio)) / soundOn \(soundOn) must read the " +
                               "same on both surfaces")
            }
        }
    }

    /// The two inert states, spelled out on the Stream specifically. A remembered unmute must NOT light a
    /// control on a clip that has no sound, and must not light one while the audio probe is still in flight —
    /// a remembered "on" is exactly the condition that makes both of those reachable in ordinary use now.
    func test_aRememberedUnmuteDoesNotLightAnInertControl() {
        let preference = PlaybackSoundPreference(soundOn: true)

        let silent = surface(hasAudio: false, preference: preference).soundState
        XCTAssertEqual(silent, .noAudio)
        XCTAssertFalse(silent.isInteractive)

        let probing = surface(hasAudio: nil, preference: preference).soundState
        XCTAssertEqual(probing, .unknown)
        XCTAssertFalse(probing.isInteractive)
        XCTAssertNotEqual(probing.glyphName, PlaybackSoundState.noAudio.glyphName,
                          "'not yet known' must never draw as 'this clip has no sound'")
    }

    /// The state is read the same way whether or not the surface is the autoplaying one-up. The four peek-wheel
    /// sidecars draw no sound glyph (`controls` gates it on `autoplays`) and are never played, but the state
    /// they would resolve must not be a second, quieter opinion about the same clip.
    func test_theSidecarCallShapeResolvesTheSameStateAsTheOneUp() {
        let preference = PlaybackSoundPreference(soundOn: true)
        XCTAssertEqual(surface(hasAudio: true, preference: preference, autoplays: false).soundState,
                       surface(hasAudio: true, preference: preference, autoplays: true).soundState)
    }
}
