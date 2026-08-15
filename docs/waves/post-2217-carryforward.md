# Wave A carry-forward — dossiers for the next wave

Written 2026-08-15 at the close of wave A (`feat/video-audio-capture`, post-2217-wave row A,
closed with every device test Pass on build 2593, integ tip `5d50f833`). This is not a handover:
nothing here is unfinished work to resume. It is the evidence, the measured designs, and the
recommendations the wave produced for work it deliberately did not take on, written down while
everything was still known, so the next wave chooses from a menu instead of excavating a dead
session. Each dossier states what is proven, what remains open, and where the artifacts live.

## Table of contents

1. [The video recognition programme](#1-the-video-recognition-programme)
2. [A94 — adaptive marker smoothing, design measured and ready](#2-a94--adaptive-marker-smoothing-design-measured-and-ready)
3. [A96 — the loupe identity menu on mid-clip tracks](#3-a96--the-loupe-identity-menu-on-mid-clip-tracks)
4. [A97 — the -11800 session-reconfigure family](#4-a97--the--11800-session-reconfigure-family)
5. [Declared out of scope, with reasons](#5-declared-out-of-scope-with-reasons)
6. [The TestFlight round](#6-the-testflight-round)
7. [Where the evidence lives](#7-where-the-evidence-lives)

---

## 1. The video recognition programme

**One programme, four stack items: A93 + A70 + A52 + A74. Make video recognition fast, whole,
and nameable.** These are one problem measured from different ends and should be scoped together;
fixing any one alone moves cost into the others.

### A93 — an enrolled person can go whole-clip unrecognised (device-proven)

Carl recorded a two-person clip on his own phone (2026-08-14, build 2418, 4K portrait 2160x3840,
359 frames) and BOTH people rendered obscured, including Carl — enrolled, on his own device. The
render diag convicts precisely:

- `tracks=5 handoffs=3 medGap=11 expiredTracks=5` for TWO people — the tracker shattered them
  into five fragments with ~11-frame holes.
- `A87[demoted=0]` — zero demotions means **no track was ever promoted at all**. Carl was not
  demoted by the corroboration floor; he was never recognised in the first place.
- Faces peak at ~242px on the 4K frame (the two-person framing), at distance, moving.

Two candidate causes the bench must separate:

1. **Sub-bar similarity** — every observation may score under the 0.47 match bar at that face
   size and motion, so no track collects the two matches promotion needs.
2. **Fragmentation dilution** — promotion needs `minPromotionMatches = 2` on ONE track. Five
   fragments each start their count from zero; Carl may have matched several times across the
   clip with no single fragment reaching two.

Discriminating them needs the identity-progression dump (DEBUG-gated — a Debug build can dump the
already-sealed timeline of that exact clip, which survives reinstalls) or the labelled bench.
Guessing thresholds without the bench is forbidden by the bench discipline, which is why this was
declared rather than patched.

**The interaction that must not be forgotten:** the speed remedy everyone remembers —
`feat/video-develop-sampled-recognition`, sampled recognition, sitting UNMERGED in its own
worktree — makes A93 WORSE when it lands: sampling means fewer observations per track, and the
promotion floor counts observations. The two-match floor, the fragmentation, and the sampling
branch have to be reconciled together.

### A70 — the tracker is not the tracker the protocol specifies (58 on the stack)

The association/occlusion-handoff defect family. PROTOCOL §8.15 still promises body-segmentation
association; the shipped tracker is IoU-continuity only. The probe (`VideoAssociationProbe`) is
built and runs on device. Spec fork first: add a cut-don't-guess rule and sweep before writing
tracker code. A93's fragmentation is this item's fingerprint at the promotion layer; A95's
marker-hold fix (shipped this wave) is its fingerprint at the display layer, already healed.

### A52 + A74 — the cost, measured on the floor device

Pass 1 recognition runs **526–1054 ms per frame on the iPhone 12 mini, on every frame** — the
per-frame thorough path is `recognizeStill` (the full 5x5 tiled grid + rotation passes) at the
clip's full resolution. A 56-second clip spends ~21 minutes in analysis; a 2-minute clip measured
33 minutes. Pass 2 obscuring is separately unstable: 63–554 ms/frame across runs of the same
device (an 8x swing — a code path doing different amounts of work run to run, or thermal
throttling; worth knowing before anyone optimises the wrong half). A74's lane 1 is
verdict-neutral and ready: collapse Pass 2's four rasterisations into one, ~15% of clip wall.

### A34 — naming a person on video (65)

Three intent questions listed on the stack. Blocked behind the tracker being whole enough that a
name attaches to a person rather than to a fragment.

---

## 2. A94 — adaptive marker smoothing, design measured and ready

**Carl's ask, on glass at floor 1.25:** full smoothing when a head is basically still; none when
somebody walks fast past the camera — the drag "looks very unprofessional". The naive speed
channel was removed for cause this wave (device-measured: sealed-box shimmer moves at motion
speed, ~27–50px per sample, so a speed channel reads noise as motion and drowns the floor dial).
The discriminator has to be TREND, not instantaneous velocity: shimmer is zero-mean, a walk
integrates.

**The investigation agent measured the answer (2026-08-14). Recommended design, exact values:**

Keep `ScalarOneEuro`; re-arm the speed channel as a trend-velocity channel with a deadband:

    cutoff = minCutoff + beta * max(0, |edx| - velocityFloor)

- `dCutoff = 0.5 Hz` (the derivative low-pass drops so `edx` becomes ~0.3s trend velocity —
  zero-mean shimmer averages out of it, a sustained walk survives)
- `beta = 3.6 / w  Hz per (w/s)` and `velocityFloor = 0.667 * w  per second`, width-normalised
  in code (`w` = the track's raw box width, clamp w >= ~40px). At the measured 300px face these
  are beta 0.012, floor 200 px/s.
- **The deadband is load-bearing, not optional.** Below 0.667 w/s of trend speed the term is
  exactly zero, so the at-rest path is bit-identical to the shipped pure low-pass — the Feel
  dial and Carl's locked 1.25 survive untouched (measured: identical at-rest rows at every floor
  0.05–2.5, zero deadband openings across 5 seeds). The agent re-verified that the plain
  trend-velocity form WITHOUT the deadband re-kills the dial's low end.

Measured wins (same traces and seeds, excess lag = drag beyond what the sparse observation
cadence itself forces): walk at 1200 px/s steady excess 0.37w -> **0.00w** dense, 0.44w ->
**0.03w** sparse; at 2000 px/s 0.71w -> **0.01w**; worst transient 0.46w -> 0.09w. Runner-up
(deviation-triggered opening with hysteresis) lost on rest false-triggers under the real sparse
cadence, limit-cycling during sustained walks, and needing a new stepper with six parameters
against a one-term change.

**Code change shape:** `OneEuroParams` gains `velocityFloor: CGFloat = 0` (default 0 keeps the
viewfinder bit-identical); one line in `ScalarOneEuro.filtered`; `TrackMarkerSmoothing.params`
becomes `params(width:)` fed from `advance` with the raw box width. One params set still serves
all four rect components — width/height velocities rarely exceed the deadband, so the outline
keeps riding the floor (the shipped "outline smoothed harder" property survives; a face rushing
the camera opens the width channel, which is wanted). The comment block declaring "beta is zero
for replay" must be rewritten with the trend + deadband argument in the same edit.

**Device pass must answer (the reason this was not built in-wave):** (a) does shimmer amplitude
scale with face width? — the normalisation assumes it; extend `marker-diag.txt` with mean box
width beside `rawStep` and judge one close-up clip; if shimmer is absolute-px, keep the shape
with absolute constants (beta 0.012, floor 200 px/s). (b) The sparse-cadence attack transient
(~0.13–0.17w for under a second at walk onset) — if it reads as drag on glass, drop the floor to
0.5 w/s. (c) The post-stop leak (cutoff stays partly open ~0.5–0.7s after a subject halts,
1.3–1.7x rest wobble dense) — lever is dCutoff up, traded against the floor. (d) Direction
reversals and the loupe's big-face clip at rest, where any deadband breach shows first.

The sweep harness pattern (a standalone Swift mirror of `ScalarOneEuro` with deterministic LCG
traces — still + run-shimmer, walk, onset, stop, sparse cadence with 11-frame gaps) is cheap to
rebuild and was the decisive tool three times this wave; the numbers above are its output.

---

## 3. A96 — the loupe identity menu on mid-clip tracks

**Device symptom:** on the two-person clip, only one of two face markers responded to a tap in
the loupe; the other gave nothing at all — no menu, no side effect (Carl pauses via the
transport; loupe glass taps are contractually inert on a miss).

**Convicted in code, no rig needed** (`LightTableInspectEditor`, the track-tap branch): the loupe
identity menu resolves the tapped track against the poster-frame face set and a track first
observed MID-CLIP "highlights and opens nothing" — by recorded design, written for legacy
sidecars before fragmentation was common. A93's five-fragment clips make that the SECOND PERSON
on any fragmented clip: their at-that-frame fragment started mid-clip, has no poster entry, and
taps to silent nothing. The strip already handles this correctly — `StripFaceMenuState.resolve`
falls back to the hit and the menu acts on the bare track id ("a track first observed mid-clip
... its menu still acts on the timeline by track id").

**Fix shape (95 on the stack):** loupe-to-strip parity — the video show/blur menu keyed by track
id with no poster-entry requirement, in the loupe's `TrackMarkerTapRouter` branch. The stills
identity path (which genuinely teaches from the poster entry) is untouched. Workaround
meanwhile: the strip's marker menu works on every track, and with A95's held markers it is
tappable throughout the blur.

---

## 4. A97 — the -11800 session-reconfigure family

**What is proven** (`capture-audio-diag.txt`, device): two `AVFoundationErrorDomain -11800`
session faults on 2026-08-15, `preset=Photo running=1 audioInputAttached=0` — the same measured
signature the AN4 probe caught, the fault-prone audio-graph reconfigure wounding a RUNNING
session. Downstream the same morning, a real record start sealed `videoArrivals=0
previewFrames=0 recordCapable=1`: running-but-dead, the readiness posture never checking
delivery. One-shot per occurrence (relaunch cleared it; re-toggling did not reproduce); best
condition hypothesis is the first reconfigure after a long background/overnight resume.

**What shipped in-wave as mitigation (build 2593):** the record gate — a record tap reads the
arrival stamp (the one witness that cannot lie about delivery) and bounces the session ONCE,
announced, when the pipeline is silent; plus the frameless watchdog — a recording still at zero
arrivals at 2.5s stops itself through the ordinary stop path so the honest zero-frame error
surfaces in seconds. Both verified by Carl (A-T81 Pass). The camera contract's honest-limits was
updated with the new boundary: running-but-silent is caught at the record tap, not at a frozen
preview.

**What the next wave owes:** the ROOT — why the audio-graph reconfigure faults a running session
at all. The hunt starts at the resume + reconfigure path with a long-background repro attempt,
and the diag file grows a line whenever it happens again.

---

## 5. Declared out of scope, with reasons

- **A4 / A75** — board and CI tooling (A75: the help gate conflates "this area changed" with
  "this fact changed"). Not app work; they queue for a tooling pass.
- **A80** — the simulator no longer measures what the device does for camera formats; simulator
  law work, next to the bench.
- **A41** — the shared toolbar law. Carl may argue it back in; it bit him on a mic tap.
- **A46** — the long-render trap (pause/cancel/estimate). Carl's call 2026-08-14: real, but a
  design job, not a finish-the-lap job. Much of its trap was already dismantled (pause exists
  and frees the worker; resume keeps the head start); what remains is discoverability and the
  in-memory pause registry being silently re-drained on cold start.
- **A44** — 1080p60 "Better" capture fail; attended-only test, needs its own session.
- **A29** — the enrol-somebody prompt on app open (25 on the stack; intent questions open).
- **A27** — protocol amendment drafted, at 95, from the solo gate analyses; lands with the next
  crypto/data-flow change per spec-first.
- **A85** — detector double-report (85): a false-positive class, bench-gated.
- **A86** — reveal-travels (80): aim the expensive pass with a human tap; device-proven need
  (Carl revealed Lauren, touched her shoulder, the track broke, the reveal did not travel).

## 6. The TestFlight round

Three tests need a second phone and fold into the next TestFlight distribution (they were never
this wave's to run): **A-T11** (publish a mic-on clip to Stream; plays on the other phone, not
truncated, audio in sync), **A-T14** (mic-on clip publishes to a Click and plays back with
sound), **A-T32** (publish a clip from the A-T25 set; receiving phone plays upright). Recipes
verbatim on the board under row A.

## 7. Where the evidence lives

- **The board** (`docs/engineering/integration-wave-board.json`, row A of post-2217-wave): every
  test with its per-build verdict trail, the closing notes, and the pointer to this document.
- **On Carl's phone** (retrieval recipe unchanged — `xcrun devicectl device copy from
  --domain-type appDataContainer --domain-identifier camera.myclick.ios.dev --source
  "Library/Application Support/<name>"`):
  - `videorender-diag.txt` — the A93 clip's line (2026-08-14T15:42Z, 359 frames) and the whole
    per-render history, including the A89 reconcile's `hasPass1=false` re-renders.
  - `capture-audio-diag.txt` — the -11800 faults, the zero-arrival record, and every capture's
    delivery accounting.
  - `marker-diag.txt` — the A92 instrument (floor in force at draw time, seeds, rawStep, delta);
    it stays aboard and now doubles as A94's device-question instrument once box width is added.
- **The stack file** of the closed wave (`~/.claude/projects/-Users-chm-dev-myClick/stacks/`,
  keyed `feat_video-audio-capture`) — the full 96-item history with every confidence and gap as
  it stood at close. Local scratch, kept for archaeology, not a working input.
- **The identity-progression dump** — DEBUG-gated; a Debug build dumps the sealed timeline of
  any pocket clip, including the A93 clip, which survives reinstalls.
