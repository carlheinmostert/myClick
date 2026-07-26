# Video audio — capture the track, and control it on playback

Workline AN4. Two features that only make sense together: myClick records video with **no
audio track at all**, and none of its three playback surfaces has an honest sound control.
Shipping the first without the second gives you clips that play sound you cannot silence.

Written 2026-07-26 against `integ/post-2217-wave` at `a6835a63` / build 2217 / version 0.2.
Design decisions in section 7 were taken by Carl in session on 2026-07-26 — decisions 1 to 6
before the confidence-gate analysis, 7 to 11 after it surfaced four more product calls.
Sections 2, 4, 5 and 10 were corrected by that analysis; where it contradicted the first draft,
the correction is marked in place rather than quietly overwritten.

## Table of contents

1. [What is actually missing](#1-what-is-actually-missing)
2. [What is already built — do not rebuild it](#2-what-is-already-built--do-not-rebuild-it)
3. [The stranded prototype — reference, not a merge source](#3-the-stranded-prototype--reference-not-a-merge-source)
4. [Part 1 — capture the audio track](#4-part-1--capture-the-audio-track)
5. [Part 2 — the three-state playback sound control](#5-part-2--the-three-state-playback-sound-control)
6. [One audio session, one owner](#6-one-audio-session-one-owner)
7. [Decisions taken](#7-decisions-taken)
8. [Honesty and copy](#8-honesty-and-copy)
9. [Verification](#9-verification)
10. [Blast radius](#10-blast-radius)

---

## 1. What is actually missing

Video and Live Photo capture write a video track and nothing else. The gap is precisely one
thing: **the capture session has no microphone on it.** There is no audio
`AVCaptureDeviceInput` and no `AVCaptureAudioDataOutput` anywhere in the app, and the recorder
says so outright — `VideoSampleRecorder` in `CameraSession.swift` carries a standing
`VIDEO-ONLY … TODO: record audio track`.

Everything downstream of that is waiting for a track that never arrives. That is why this
workline is much smaller than it first looks, and why its risk sits almost entirely in the
second half.

The second gap is on the other side of the product. Because no clip has ever had sound, no
playback surface needed a sound control, and two of the three do not have one. The moment
Part 1 lands, a mic-on clip plays audio in the Light Table loupe with no way to silence it.

## 2. What is already built — do not rebuild it

The system was plumbed for audio in anticipation. Re-implementing any of this would regress
working code.

**The render worker already passes audio through.** `VideoRenderWorker.swift` has a complete
audio leg: `loadFirstAudioTrack`, a second `AVAssetReader` run after the video pass, a
passthrough writer input (nil output settings, so samples are copied not re-encoded), and the
X63 bounded-stall fail-loud guard mirrored for the audio path so a wedged writer errors instead
of spinning. This is Pass 2 of the two-pass obscure engine, and it is where the obscured render
inherits the original's sound.

**The protocol already specifies the behaviour.** `PROTOCOL.md` §8.18 is normative and matches
this design exactly: a muted capture records no audio track so other apps' audio keeps playing;
a mic-on capture records a microphone track into the sealed pocket original; Pass 2 remuxes that
track into the obscured render unchanged, never analysing, stripping, or rewriting samples; and
audio is stated as an honest limit, because myClick obscures faces and not voices. §8.14 says
the same about Pass 2. **No protocol change is owed by this workline** — only the copy check in
section 8.

**The Stream wire already carries an audio capability bit.** `StreamVideoWire` writes `hasAudio`
into the video manifest (field 8) and `StreamVideoTrimmer` copies the audio track against the
same trim window so A and V stay aligned. The round trip is covered by
`StreamEnvelopeCryptoTests` and `StreamVideoWireTests`. **No UI reads `hasAudio` anywhere** — it
is dangling plumbing built for exactly the control this spec adds.

Corrected after the gate analysis: the bit is *written*, but it is not readable as things stand.
`decodeVideoComponentMovie` pattern-matches CBOR key 8 purely as a type check and returns movie
bytes only, discarding the value. Part 2 therefore needs a **decode change**, not just a read —
this spec's earlier claim that Stream's third state came for free was wrong. Note also that the
write side uses `try?`, so an asset-load failure stamps `hasAudio: false` on a clip that does
have sound; the receiver must treat the bit as a hint, not a guarantee.

**The mic toggle and its permission string already exist.** `AppSettings.micEnabled` is
persisted and toggled from the Format sheet for video and Live only;
`CameraSession.setMicrophoneEnabled` and `applyAudioSession` switch the audio-session category
on it. `NSMicrophoneUsageDescription` is declared in `ios/project.yml` and reads honestly:
"MyClick uses the microphone only when you switch the mic on to record sound with a video. With
the mic muted (the default), other apps' audio keeps playing while the camera is open."

**The mute default is a product posture, not an accident.** Default is muted, and the audio
session uses a mixing category that claims no microphone, so music and podcasts keep playing
while the camera is open. Claiming the mic unconditionally would be a user-hostile regression.
Preserve it: the mic is claimed only when the user has switched it on for a video or Live capture.

## 3. The stranded prototype — reference, not a merge source

`origin/feat/video-audio-o2` (`3169c2b9`) holds a worked prototype of the capture half in its
top three commits: mic-on capture plus render passthrough, matching the AAC sample rate to the
mic, and unsticking the mic-on render via a composition mux.

**Do not merge it.** Its merge-base is `48c8930d` (2026-07-08); the wave base is 704 commits
ahead and the branch is 17, so a merge would be a reconstruction. Worse, its other 14 commits
are the original video and Live Photo spine, which **already shipped by a different route** —
`VideoRenderWorker` exists and is live, and `CameraSession` carries the video plumbing. Relanding
that half would regress working code.

Read the three audio commits closely, then re-implement on this base. Two of their three scars
are still live lessons:

- **Matching the AAC sample rate to the mic.** A hardcoded encoder sample rate the hardware does
  not agree to produces broken or empty audio. The framework answer is
  `AVCaptureAudioDataOutput.recommendedAudioSettingsForAssetWriter(writingTo:)` rather than
  hand-rolled numbers.
- **Failing loud on empty audio.** An empty audio track is an error, never a silent pass.
- **Unsticking the mic-on render via a composition mux.** This one is probably already solved.
  The prototype's render path stuck with the mic on; today's `VideoRenderWorker` has a real
  passthrough leg with the X63 bounded-stall guard, which is a better fix than a composition
  mux. Treat this as **verify, not implement** — the first mic-on clip through the render worker
  is the test that settles it.

## 4. Part 1 — capture the audio track

**One implementation covers video and Live Photos.** Live's paired clip is not an OS-owned movie
output. `ViewfinderModel.captureLivePhoto` records through the same `AVAssetWriter` recorder fed
from `AVCaptureVideoDataOutput`, because the session deliberately has no
`AVCaptureMovieFileOutput` at all. A single audio path in `VideoSampleRecorder` therefore lands
both modes at once.

1. **Claim the mic, only when asked.** Add an audio device input and an
   `AVCaptureAudioDataOutput` to the session inside `setMicrophoneEnabled`, alongside the
   existing `applyAudioSession()`. Added on mic-on and **removed** on mic-off — the polite
   default only holds if the app genuinely holds no mic input while muted. Keep
   `automaticallyConfiguresApplicationAudioSession = false`; AVFoundation must not configure the
   session for us.
2. **Write an AAC track.** A second `AVAssetWriterInput` in `VideoSampleRecorder`, configured
   from `recommendedAudioSettingsForAssetWriter`. The writer session currently starts at the
   first *video* buffer's presentation timestamp; audio buffers that arrive before it must be
   dropped by an explicit guard rather than by accident.
3. **Fail loud on silence — but keep the clip.** A mic-on recording that seals a silent file
   *without saying so* is the failure mode to design against; the silence itself is not. The
   recorder asserts the audio track exists and carries samples, and when it does not, the clip is
   still sealed and a plain sentence says the sound did not record (decision 7). The loud part is
   the warning, not the destruction of footage.
4. **Ask for the microphone explicitly.** There is no `requestAccess(for: .audio)` anywhere in
   the app today — the permission prompt is an implicit side effect of activating a
   record-capable audio session. That works but leaves no way to handle a **denial** loudly. On
   mic-on, request access explicitly; on denial, return the toggle to muted, say so in one plain
   sentence, and record silent (section 7, decision 5).
5. **Toggling mid-recording is inert.** The toggle takes effect on the next clip. Reconfiguring a
   running capture session mid-write is where wedges live, and splicing audio into or out of a
   file mid-recording is not a behaviour worth having.

## 5. Part 2 — the three-state playback sound control

Three surfaces, three different starting points.

**Stream — has two states, needs the third.** `StreamView` already draws a sound glyph beside
the transport, opens muted, and keeps sound and transport as two controls on purpose (folding
them into one glyph always loses a transition, and re-muting a looping clip without pausing it
is a real transition). What it lacks is the unavailable state, so today it offers to unmute
clips that contain no audio. Its source of truth is `hasAudio` on the video manifest (section 2) —
no asset probing on the receiver, but the decoder currently throws the value away, so exposing it
is part of Part 2's work rather than a free read.

**Light Table loupe and Film Strip — no sound control at all.**
`EmbeddedRenderMovieController` never touches `isMuted`, so it takes `AVPlayer`'s default, which
is *unmuted*. This is the surface most in need of the control and the one furthest from having
it. Its source of truth is an audio-track query folded into the existing asynchronous
`AVAsset.load(.duration)` call, so the control renders already-correct on first appearance
instead of flickering from unavailable to available. Both surfaces share this one controller, so
they are one piece of work.

**Two neighbouring players are hardcoded in opposite directions.** `LivePhotoStripPeek` forces
mute; `LivePhotoAperturePlayback` forces unmute. Neither is user-controllable. The strip peek
should stay muted (it is an idle auto-peek, not a play). The aperture long-press loop is out of
scope for this workline by decision 1 in section 7, but its hardcoded unmute becomes visible the
moment clips have sound, so it is named here rather than left to be discovered.

**The three states.** Derived, never stored:

| State | Meaning | Glyph |
| --- | --- | --- |
| Sound on | The user asked for sound; the clip has it | `speaker.wave.2.fill` |
| Muted | The clip has sound; the user silenced it | `speaker.slash.fill` |
| No sound | This clip has no audio track | `waveform.slash`, dimmed, non-interactive |

The third state uses a different **shape**, not a dimmed version of the mute glyph, because "you
muted this" and "this clip has no sound" are precisely the two states a user will confuse, and
dimming alone does not separate them. Monochrome throughout, per the house rule — the distinction
is carried by form, never by colour.

The state machine is a pure function of two inputs (does the asset have an audio track, has the
user asked for sound) and is unit-testable without a device or a simulator. Write those tests.

## 6. One audio session, one owner

This is the part that decides whether the feature works or works *most of the time*.

`applyAudioSession()` lives on `CameraSession` and is keyed off `microphoneEnabled` alone. Once a
playback surface can also want sound, two components need the same audio session — and the Light
Table is reachable while the camera is alive. If the Light Table sets a playback category while
the camera wants a record-capable one, whoever runs last wins, **silently**. That is a no-silent-
fallback violation waiting to happen.

The correct shape is a single owner that takes the **union** of the two demands — "the camera
wants the microphone" and "a playback surface wants sound" — and derives one category from it.
Not two callers each setting a category. This is a small refactor and it belongs to this
workline, because this workline is what creates the second caller.

It also carries decision 3: an explicit unmute must sound even when the hardware silent switch is
on. The polite muted default uses `.ambient`, which the silent switch silences — so unmuting a
clip on a silenced phone would do nothing, with no explanation on screen, and read as a bug.
Apple Photos sounds on silent. An explicit unmute switches to `.playback` and the polite
`.ambient` session is restored on mute or teardown.

## 7. Decisions taken

Carl, in session, 2026-07-26:

1. **"The light table loop" means the loupe.** The loupe and the Film Strip share one player, so
   both are in scope. The Live Photo long-press aperture loop is a separate player and is **not**
   in scope for this workline (its hardcoded unmute is noted in section 5).
2. **The playback control is part of this feature, not a follow-up.** Recording the track and
   being able to silence it on playback ship together.
3. **An explicit unmute sounds even on silent.** Switch to `.playback`; restore `.ambient` on
   mute or teardown.
4. **Mute stickiness is per-surface, opening muted.** Stream keeps its current posture — each
   clip opens muted, because a swipe wheel that blasts audio is hostile. The Light Table
   remembers the choice for the session, so reviewing a batch does not mean unmuting every clip.
   Not persisted across launches, and not one app-wide setting.
5. **A denied microphone permission returns the toggle to muted** with one plain-English line,
   and recording continues silent. Blocking the recording entirely would punish the user for a
   permission they can grant later.
6. **Toggling the mic mid-recording is inert**, taking effect on the next clip.

Taken after the confidence-gate analysis surfaced four more product calls, same session:

7. **A mic-on recording that captured no sound keeps the clip and warns loudly.** The writer
   finishes, the clip is sealed, and a plain sentence says the sound did not record. It does
   **not** cancel the writer and destroy the footage, which is what section 4 originally
   specified and what the prototype did. This still satisfies no-silent-fallbacks, because the
   failure is announced rather than swallowed; and it does not conflict with §8.18, which governs
   pass-through and the honesty limit, not clip disposal. Losing a moment the photographer cannot
   retake is the worse failure.
8. **Mic-on interrupts other apps' audio, like Apple Camera.** `.mixWithOthers` is dropped from
   the `.playAndRecord` branch only. Leaving it on meant music stayed audible through the speaker
   *and* was recorded into the clip. The polite muted `.ambient` default — the posture the product
   actually promises — is untouched.
9. **The record start/stop cue is suppressed when the mic is on.** `playRecordingCue` fires a
   system sound through the speaker at the instant recording starts, so with a live mic it lands
   in the first fraction of every Video clip. Video already has the elapsed-timer HUD and haptics
   as feedback. The comment asserting these cues "are never mixed into the sealed movie" was free
   until now and is corrected with this change.
10. **The two unbounded writer spins are bounded in this workline.** `LivePhotoPairing.copySamples`
    and `StreamVideoTrimmer` both spin on `isReadyForMoreMediaData` with no timeout and no
    `writer.status` check. They are dormant only because no clip has ever carried a second track;
    Part 1 makes them two-input writers, which is the exact shape that wedged the prototype on
    device. `LivePhotoPairing` sits on the develop-to-Photos path, so a wedge there hangs a
    develop with no escape. This workline creates the hazard, so per the house rule it owns the
    fix, copying `VideoRenderWorker`'s existing bounded-stall pattern.
11. **The microphone is requested only on an explicit toggle, never at camera open.**
    `applyMicrophone` has two call sites and one is `onAppear` with the persisted setting, so an
    install that already had the mic on would otherwise get an unasked microphone prompt just for
    opening the camera. On open, `.notDetermined` is treated as not-granted and reverts to muted.
    This is a bug-avoidance, not a product choice.

## 8. Honesty and copy

`PROTOCOL.md` §8.18 states that audio is passed through unchanged and that "a bystander's voice, a
name spoken aloud, or other identifying sound in the recording is **not** removed", and requires
that "the product copy says so plainly rather than implying the clip is fully anonymised."

Until now that claim cost nothing, because no clip had sound. **This feature makes it real.** A
stranger's voice, or a child's name spoken aloud, survives into a published clip — past a face
obscure that worked perfectly. Per the house rule that a feature ships its own brand and protocol
updates, the honest line lands **with this workline**: one sentence at the mic toggle, in the
founder voice, saying that myClick obscures faces and does not remove sound.

Voice is biometric data under POPIA and GDPR. The mitigation myClick actually has is that the
photographer chooses, per capture, whether to record any sound at all, and the default is off.
The copy should reflect that rather than overclaim.

## 9. Verification

**Device only**, and both phones matter. Phone A is "iPhone CHM" (iPhone 17 Pro, CoreDevice
`6674E9EC-4824-575C-B891-6366AA311FB7`) on the dev TestFlight; phone B is the iPhone 12 mini
(`4FB1283C-6154-5ABF-8F80-00BC69DDF6A7`) on a Debug install. `#if DEBUG` code only runs on B.
Video capture on this project has a history of device-only failure modes — a pinned 48MP capture
format once wedged `mediaserverd` invisibly on the simulator — so assume audio behaves differently
on device.

1. Mic **off**, record video: the clip is silent, and other apps' audio was never interrupted.
2. Mic **on**, record video: the **developed, obscured** output has audible sound in sync. The
   obscured render is the assertion, not the raw capture — that is the regression the prototype's
   composition mux existed to fix.
3. Mic **on**, record a Live Photo: the paired clip carries sound through the same path.
4. Mic **on**, permission **denied**: the toggle returns to muted, one plain line explains it,
   recording continues silent.
5. A mic-on clip on the Light Table loupe and Film Strip: the sound control shows muted, unmutes,
   and is audible **with the phone's silent switch on**.
6. A mic-off clip on the same surfaces: the control shows the no-sound state, dimmed and
   non-interactive.
7. A mic-on clip in Stream: opens muted, unmutes, and re-mutes without pausing.
8. A pre-existing clip recorded before this workline: shows the no-sound state everywhere, never
   an unmute that does nothing.

## 10. Blast radius

The prototype touched four files and they are still the likely core, plus the playback surfaces:

Widened after the gate analysis — the original list missed the permission-revert wire, the copy
home, and both writer-spin hazards.

**Part 1:**

- `ios/MyClick/Camera/CameraSession.swift` — audio input and output, `syncAudioCaptureGraph()` on
  the camera queue, the recorder's audio track and empty-audio warning, the resolved recommended
  audio settings, and the mic-on audio-session change. Its `THREADING CONTRACT` doc and the
  `VIDEO-ONLY … TODO: record audio track` comment both become false and are rewritten.
- `ios/MyClick/Viewfinder/ViewfinderModel.swift` — `applyMicrophone(enabled:userInitiated:)`, the
  audio-permission switch, the revert-to-muted callback, and the suppressed record cue. Its doc
  comment currently states the opposite of decision 5.
- `ios/MyClick/Viewfinder/ViewfinderView.swift` — pass `userInitiated` from both call sites and
  consume the revert so `AppSettings.micEnabled` returns to false on denial.
- `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift` — the honesty sentence lives in
  `ToggleSpec.mic.onMeaning`, which today reads "Microphone live". No new UI.
- `ios/MyClick/Review/LivePhotoPairing.swift` and
  `ios/MyClick/StreamingUI/Crypto/StreamVideoTrimmer.swift` — bound the writer spins, and make
  their silent audio drops and truncations loud (decision 10).
- `ios/MyClick/Camera/VideoRenderWorker.swift` — **no structural change**, but two fail-loud holes
  in its existing audio leg close here: a `canAdd` refusal loses the audio with no log and no
  throw, and a rejected audio append is discarded while the video path throws on the identical
  condition.
- `ios/MyClickTests/Video/VideoRenderWorkerTests.swift` — an `includeAudio:` option on the shared
  synthetic-clip helper, proving an audio-bearing clip survives `renderOne` and a muted one does
  not gain a track. `VideoSampleRecorder` is `private` inside `CameraSession.swift`, so the
  empty-audio path is device-only-verified; do not widen its visibility for a test.
- `ios/project.yml` and `PROTOCOL.md` — **nothing**. The usage string and §8.18 are already right.

**Part 2:**

- `ios/MyClick/Review/LightTable/EmbeddedRenderMovieSurface.swift` — audio-track probe folded into
  the existing async duration load, and the three-state control for loupe and Film Strip.
- `ios/MyClick/StreamingUI/Stream/StreamView.swift` — the third state.
- `ios/MyClick/StreamingUI/Crypto/StreamVideoWire.swift` — expose the decoded `hasAudio` (see
  section 2's correction).
- A new test for the three-state control's pure state machine — two inputs, no device needed.

**Consequences to expect rather than discover on a phone.** An audio track lengthens
`AVAsset.duration`, which is the maximum across tracks, and AAC encoders flush a trailing frame —
so a clip that measured 10.00s yesterday can now exceed the 10-second distribution cap. It gates
gracefully as an over-duration rejection rather than crashing, but it is a new rejection at the
boundary. The Live aggregate byte budget in `EncryptedPocketStore` gates still-plus-movie against
one envelope ceiling and is documented fail-closed with no downgrade-to-fit; AAC adds only about
80 to 160KB, but a pair already near the edge now fails where it passed. And the mic toggle is
reachable from the Light Table pill while the only `onChange` that applies it lives in
`ViewfinderView` — harmless while the toggle merely swaps an audio-session category, but once it
attaches and detaches a hardware input the two can drift out of step.
