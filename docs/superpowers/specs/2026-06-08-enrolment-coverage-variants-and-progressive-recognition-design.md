# Enrolment — the consolidated design spec

> **This is the single source of truth for myClick enrolment.** It consolidates and supersedes the earlier enrolment specs — *Guided enrolment* (2026-05-29) and *Capture-quality instrumentation* (2026-06-05) — and the design-approval gate on issues [#92](https://github.com/carlheinmostert/myClick/issues/92) (glasses), [#42](https://github.com/carlheinmostert/myClick/issues/42) (capture-quality enrolment) and [#86](https://github.com/carlheinmostert/myClick/issues/86) (auto-capture). Those documents are deprecated; everything load-bearing from them lives here. Don't go hunting reference docs for enrolment — it's all on this page. Date: 2026-06-08; **amended 2026-06-16** — the capture model is now **voice-led directed capture** (one active target at a time), which consciously **reverses** the #129 opportunistic continuous-harvest decision (§8).

## Table of contents

1. [What enrolment is, and what this decides](#1-what-enrolment-is-and-what-this-decides)
2. [How we got here (the lineage)](#2-how-we-got-here-the-lineage)
3. [Why now — what the bench showed](#3-why-now--what-the-bench-showed)
4. [The mental model: coverage is a grid](#4-the-mental-model-coverage-is-a-grid)
5. [Capture choreography: roll and orbit](#5-capture-choreography-roll-and-orbit)
6. [Pose detection — no depth sensor needed](#6-pose-detection--no-depth-sensor-needed)
7. [The capture-quality score](#7-the-capture-quality-score)
8. [The capture mechanic: voice-led directed capture](#8-the-capture-mechanic-voice-led-directed-capture)
9. [The enrolment screen: a spatial constellation](#9-the-enrolment-screen-a-spatial-constellation)
10. [Subject-only capture: blur everyone else](#10-subject-only-capture-blur-everyone-else)
11. [How matching works, and why coverage helps](#11-how-matching-works-and-why-coverage-helps)
12. [Fail closed past the reliable cone](#12-fail-closed-past-the-reliable-cone)
13. [The variant axis: bare, reading glasses, sunglasses](#13-the-variant-axis-bare-reading-glasses-sunglasses)
14. [Progressive enrolment: learning from corrections](#14-progressive-enrolment-learning-from-corrections)
15. [The consent boundary: only biometrics you own](#15-the-consent-boundary-only-biometrics-you-own)
16. [The data model](#16-the-data-model)
17. [The privacy posture](#17-the-privacy-posture)
18. [Set-level instruments and the Developer readout](#18-set-level-instruments-and-the-developer-readout)
19. [One scorer in RecognitionKit](#19-one-scorer-in-recognitionkit)
20. [What changes vs the previous harvester](#20-what-changes-vs-the-previous-harvester)
21. [Roadmap / phasing](#21-roadmap--phasing)
22. [Verification: the bench and the device-test plan](#22-verification-the-bench-and-the-device-test-plan)
23. [Components touched](#23-components-touched)
24. [Decision log](#24-decision-log)
25. [Decisions made / open questions](#25-decisions-made--open-questions)
26. [Follow-ups](#26-follow-ups)

---

## 1. What enrolment is, and what this decides

Enrolment is how myClick learns a person's face so it recognises them in real life and leaves everyone else obscured. **Recognition is only ever as good as enrolment** — the single most load-bearing input to the whole product. This spec covers the entire enrolment surface end to end:

- **Angular coverage** — a guided head-roll (adults) or parent-orbit (children) that walks one angle at a time, with captures laid out spatially so coverage gaps are visible.
- **The capture mechanic** — how a frame becomes a stored capture: **voice-led directed capture**, where the app names one target angle, accepts *only* a frame at that angle, captures it, and moves on — and the pose-aware quality score that drives it.
- **Subject isolation** — the background is blurred so you can enrol in a busy place without capturing bystanders, and so the pipeline only ever processes the one person you're enrolling.
- **Variants** — bare / reading-glasses / sunglasses as a second axis crossing angle, with sunglasses held to a stricter trust tier.
- **Progressive enrolment** — every wrongly-blurred face on the review screen is a one-tap chance to teach the profile, for the people whose biometrics you own.
- **The durable foundations** — the pose-aware composite score, the labelled `QualityCapture` data model, the in-memory-only privacy posture, the shared RecognitionKit scorer, and the Developer-only instrumentation.

---

## 2. How we got here (the lineage)

Enrolment has evolved through built generations; this spec is the latest. The history matters because the durable pieces carry forward and the dead ends shouldn't be re-walked.

1. **Slice 1 — embed-on-every-frame.** Captured six templates in a single blink → six near-identical frontal frames. Useless to the matcher. *Killed.*
2. **Guided enrolment (2026-05-29).** A pose-gated state machine: prompt one pose at a time (Straight, Left, Right, Up, Down, Smile), auto-snap when the head holds that pose, haptic, tick, advance. Fixed the near-duplicate problem by gating each capture on a genuinely different, known angle. *Folded into this spec (§6, §9).*
3. **Capture-quality instrumentation (2026-06-05, builds 74-77).** "Instrument first, gate later." Replaced auto-snap with **manual capture** + a live **pose-aware quality score** + **directional guidance**, kept captures in **session memory** for review/redo of any pose, and introduced the labelled **`QualityCapture`** model. *Folded into this spec (§7, §16, §17, §18, §19).*
4. **Continuous-harvest / best-of-window (builds 88-89, issue [#129](https://github.com/carlheinmostert/myClick/issues/129)).** Replaced the one-frame-per-pose snap with a continuous **opportunistic harvester**: every still-needed cell was live at once, and any frame that happened to satisfy *any* needed angle opened a half-second **best-of-window** and was harvested. The operator waved their head around and the app grabbed whatever angles drifted past. *Reversed by this spec (§8) — kept only as the per-cell best-of-window scoring mechanic underneath a directed target.*
5. **This spec (voice-led directed capture).** Replaces opportunistic harvest with a **directed, one-target-at-a-time** flow: the app names one target angle, accepts only a frame at *that* angle (no accidental off-angle fills), captures it, gives a success cue, and advances — with voice as the director and a pulsing active-target cell as the read-free guidance. It also generalises the cardinal-pose grid to **angle × variant** coverage, adds the **spatial-constellation UI**, **subject-only capture**, the **sunglasses tier**, and **progressive enrolment** — and fixes the regression the bench caught.

---

## 3. Why now — what the bench showed

A test-bench session on 2026-06-08 surfaced three things that this spec answers.

**1. The half-second window optimises the wrong target.** The best-of-window keeps the highest-scoring frame, but "best" is a **photo-quality** composite — `poseQuality × imageQuality` (see §7). It never looks at the *embedding*. Recognisability is assumed to ride along with photo quality, and usually it does — but the bench caught a case where it didn't: a re-enrolment whose frontal captures scored well on quality matched the subject's real frontal photos *worse* than the previous enrolment (0.47 → 0.37, dropping a frontal out of recognition). A second re-capture fixed it (0.54 / 0.61 / 0.66 — best ever), confirming the window simply crowned a weak frontal exemplar. **A green quality readout on the device does not guarantee the person will be recognised** — only the bench measures that.

**2. The six-slot grid has diagonal holes.** Enrolment aims at six *cardinal* looks. A face turned **and** tilted down at once (someone looking at a laptop) is a *diagonal* pose no cardinal capture covers, and the best-of matcher can't interpolate between a level left-profile and a straight-down look. Those shots sat stuck at ~0.33.

**3. Profiles have a ceiling.** The embedding model (MobileFaceNet) is frontal-biased: a strong side-on view genuinely carries less information. More coverage lifts profile scores, but a true 90° profile will always be the soft spot — and it's where different people resemble each other most, so it's where false matches concentrate.

---

## 4. The mental model: coverage is a grid

Stop thinking "six poses." Think of enrolment coverage as a small **grid with two axes**:

- **Angle** (yaw × pitch) — where the head is turned and tilted.
- **Variant** — bare face, reading glasses, sunglasses.

Each cell of that grid is **one thing wearing three hats**:

1. a **position in the UI** (where its thumbnail sits around the face),
2. a **coverage target** the matcher cares about, and
3. a **pruning bucket** that holds up to two captures for that angle-and-variant — the best sweep capture and the best deliberate correction, one seat per provenance class (§14).

One concept, three jobs. The UI layout *is* the data model. That unification is what keeps the feature simple as it grows.

<figure>
<svg viewBox="0 0 720 300" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Pose by variant coverage matrix" style="max-width:720px;width:100%;height:auto;font-family:-apple-system,Segoe UI,Roboto,sans-serif">
  <style>
    .lbl{font-size:13px;fill:#1f2328}
    .sub{font-size:11px;fill:#656d76}
    .cellfill{fill:#eef1f4;stroke:#d0d7de}
    .filled{fill:#1f2328}
    .needed{fill:none;stroke:#1f2328;stroke-dasharray:4 4}
    .lowtrust{fill:#eef1f4;stroke:#1f2328;stroke-dasharray:2 3}
  </style>
  <text x="20" y="28" class="lbl" style="font-weight:600">Coverage grid — angle × variant</text>
  <text x="250" y="64" class="lbl" text-anchor="middle">Bare</text>
  <text x="420" y="64" class="lbl" text-anchor="middle">Reading glasses</text>
  <text x="600" y="64" class="lbl" text-anchor="middle">Sunglasses</text>
  <text x="150" y="100" class="lbl" text-anchor="end">up-left  ·  up  ·  up-right</text>
  <text x="150" y="150" class="lbl" text-anchor="end">left  ·  straight  ·  right</text>
  <text x="150" y="200" class="lbl" text-anchor="end">dn-left  ·  down  ·  dn-right</text>
  <g transform="translate(210,80)">
    <rect class="cellfill filled" x="0" y="0" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="0" width="24" height="24" rx="4"/><rect class="cellfill filled" x="56" y="0" width="24" height="24" rx="4"/>
    <rect class="cellfill filled" x="0" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="56" y="40" width="24" height="24" rx="4"/>
    <rect class="cellfill needed" x="0" y="80" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="80" width="24" height="24" rx="4"/><rect class="cellfill needed" x="56" y="80" width="24" height="24" rx="4"/>
  </g>
  <g transform="translate(384,80)">
    <rect class="cellfill needed" x="0" y="0" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="0" width="24" height="24" rx="4"/><rect class="cellfill needed" x="56" y="0" width="24" height="24" rx="4"/>
    <rect class="cellfill filled" x="0" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="56" y="40" width="24" height="24" rx="4"/>
    <rect class="cellfill needed" x="0" y="80" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="80" width="24" height="24" rx="4"/><rect class="cellfill needed" x="56" y="80" width="24" height="24" rx="4"/>
  </g>
  <g transform="translate(564,80)">
    <rect class="cellfill lowtrust" x="0" y="0" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="28" y="0" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="56" y="0" width="24" height="24" rx="4"/>
    <rect class="cellfill lowtrust" x="0" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="40" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="56" y="40" width="24" height="24" rx="4"/>
    <rect class="cellfill lowtrust" x="0" y="80" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="28" y="80" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="56" y="80" width="24" height="24" rx="4"/>
  </g>
  <g transform="translate(210,250)">
    <rect class="cellfill filled" x="0" y="-12" width="16" height="16" rx="3"/><text x="22" y="0" class="sub">captured</text>
    <rect class="cellfill needed" x="120" y="-12" width="16" height="16" rx="3"/><text x="142" y="0" class="sub">gap — go get it</text>
    <rect class="cellfill lowtrust" x="300" y="-12" width="16" height="16" rx="3"/><text x="322" y="0" class="sub">low-trust tier (sunglasses)</text>
  </g>
</svg>
<figcaption><em>Mockup 1 — the coverage grid. Solid = captured; dashed = a gap the UI nudges you to fill; the sunglasses column lives in a stricter trust tier. The diagonal holes (dn-left / dn-right) are the bench's stuck-at-0.33 poses.</em></figcaption>
</figure>

---

## 5. Capture choreography: roll and orbit

**Who is being enrolled decides what you can capture.**

- **An adult enrolling themselves** is stuck in roughly a **45° cone**. A front-camera selfie-roll can't reach a true profile: past ~45° of turn you lose an eye to the camera, you can't see the on-screen guidance, and the *face detector and landmark alignment also degrade*, so the crop feeding the embedding is already compromised. The Face ID "roll your head in a circle" gesture is the right UX here, but its reach is Face ID's reach.
- **A child being enrolled** — myClick's main case — is the opposite. The *parent* holds the phone and points the **rear** camera at the child, and can **walk around** them, capturing genuine left/right profiles with the better camera while the child holds their gaze forward. The choreography does what a self-roll can't, with no 45° ceiling.

Both cameras are first-class (front default for self-enrolment; rear for enrolling someone you point the phone at). Pose detection is identical on both; the front camera is mirrored, which inverts apparent yaw, so the left/right test is **mirroring-aware** (sign flips on the front camera) — tuned on device.

> **Why we can borrow Face ID's gesture but not its results:** Face ID works because it captures *depth* — a 3D mesh, which is angle-invariant (a profile is just the shape rotated). myClick captures *2D embeddings*, which are frontal-biased. So a sweep buys **coverage**, not Face ID's **angle-invariance**. Matching Face ID would need a TrueDepth/LiDAR pipeline, which only works up close on a cooperative subject — useless for recognising a child across a playground, which is the actual job. **No TrueDepth/LiDAR is used or required anywhere in enrolment.**

---

## 6. Pose detection — no depth sensor needed

Head pose comes from **Vision** (`VNDetectFaceRectanglesRequest`), which estimates **yaw** (left/right), **pitch** (up/down) and **roll** (tilt) from the ordinary 2D image — front and rear cameras alike. `FaceBox` carries optional `yaw`/`pitch`/`roll` (radians); the matcher and embedder don't use pose. Targets and signs are constants tuned on device:

- Straight / Smile: `|yaw| < ~0.12` and `|pitch| < ~0.12`
- Left / Right: `yaw` beyond a magnitude, opposite signs (mirroring-aware)
- Up / Down: `pitch` beyond a magnitude, opposite signs
- Diagonals (this spec): a combined `(yaw, pitch)` target per diagonal cell

The exactly-one-face rule holds: a frame with zero or multiple faces never advances. (Subject-only capture, §10, makes "one face" the norm even in a crowd.)

---

## 7. The capture-quality score

There is **one headline number** the operator sees — the **pose-aware composite** — computed in RecognitionKit's `CaptureQualityScorer`:

```
headline      = poseQuality * imageQuality        // 0..1, shown as N/100 on device
poseQuality   = closeness of the measured head angle to THIS cell's target angle   // 0..1
imageQuality  = 0.5*sharpness + 0.3*luminance + 0.2*faceFraction                   // 0..1
```

- **`poseQuality`** measures how close the head's yaw/pitch is to *this cell's* target. A perfect Left scores high *on Left* and low *on straight*. This is what makes the number mean "you're doing the look I asked for."
- **`imageQuality`** blends **sharpness** (focus on the face region; variance-of-Laplacian, saturating ~3000), **luminance** (exposure), and **face fraction** (a small face is a weak embedding).
- They **multiply**, so the headline is high only when both are high — a sharp frame at the wrong angle scores low, and a perfectly-angled dark/blurry frame scores low.
- For the **smile** cell only, a `smileFactor` (`face.smile`) multiplies in; for every other cell the factor is `1.0`.

**Why not Apple's `faceCaptureQuality` as the headline.** We tried it; device testing showed it is **frontality-biased** — it rates a correct *angled* pose *lower* than a wrong near-frontal one, because Apple built it to rank "most usable head-on crop," not "closest to the angle I asked for." For guided multi-angle enrolment that's exactly the wrong bias, so Apple's value is demoted to a **debug-only reference** to compare our composite against. This is the *instrument-first* principle paying off: we shipped the instrumentation, looked at real captures, and changed the headline from real numbers, not a hunch.

**Directional guidance.** Instead of a static "now do Left," the screen computes the live angle delta to the target cell and tells the operator what to *do*: "lift your chin," "lower your head," "turn a touch left," or "hold it." Same yaw/pitch the score uses.

> **The bench caveat (from §3):** the composite measures *photo* quality, not *recognisability*. They usually track, but not always. The bench is the only place that measures recognisability; §14 (progressive enrolment) and §22 (verification) are how we cover the gap.

---

## 8. The capture mechanic: voice-led directed capture

Enrolment is **directed**, not opportunistic. The app picks **one** target angle at a time — the **active target** — names it out loud, accepts a capture *only* at that angle, and then moves to the next still-needed cell. You are never juggling nine live targets and hoping the right angle drifts past; you are told "now look up-and-left," you look up-and-left, the app takes the shot, and it tells you what's next. One target, one capture, advance.

**This consciously reverses [#129](https://github.com/carlheinmostert/myClick/issues/129)** — the continuous, opportunistic harvest that shipped in builds 88-89, where every still-needed cell was live simultaneously and *any* frame that happened to satisfy *any* needed angle was harvested. See [Why this reverses #129](#why-this-reverses-129) below for the full rationale; the short version is **deliberate capture beats lucky capture**: you get cleaner, more separated per-angle coverage and no accidental off-angle fills.

**Only the active target is accepted.** A frame is eligible to be captured only if its measured head angle matches the **currently named** target cell. A perfect left-profile that drifts past while the active target is "up" is **ignored**, not harvested — even though "left" is still an empty cell elsewhere on the grid. This is the load-bearing rule: it kills the accidental off-angle fill (a frame snapped at a half-committed angle while the operator was *on the way* to the asked-for pose) that the opportunistic harvester was prone to. Each cell therefore gets a frame the operator was *deliberately holding at that angle*, not one caught mid-turn.

**The active-target capture loop.** For the active target cell:

1. The app names the target — voice (§9) plus the **pulsing active-target cell** on the constellation, so the operator knows where to put their head without reading the screen.
2. A frame is eligible only while its measured yaw/pitch matches *this* target (the §6 pose test for this cell) **and** the composite clears the capture threshold (`defaultCaptureThreshold = 0.5`), with a short stability streak so one fluke frame can't fire.
3. When eligibility holds, a **best-of-window** opens *for this one cell*: the window runs for `captureWindow = 0.5s`, every further qualifying frame is scored with the same cheap composite, and the **best-scoring frame's pixels** are kept in memory, replaced only when strictly better. The window is now scoped to the single active target — it can no longer crown a frame meant for some *other* angle.
4. When the window elapses the winner is committed **once**: its embedding is extracted (the matcher crop) and the capture is stored with its score and raw yaw/pitch. **Embeddings are computed for the winning frame only**, never per live frame.
5. A **success cue** fires the instant the cell commits — a haptic and a voice confirmation — and the **next** still-needed cell becomes the active target. The operator can keep their eyes off the screen and just follow the voice.

So the best-of-window scoring mechanic from builds 88-89 is **kept**, but it now lives *underneath* a directed target: instead of nine windows that any drifting frame can open, there is one window, on the one cell the app is currently asking for.

**Gentle re-prompt and skip-after-timeout.** Real subjects — especially children — don't always hit the asked-for angle. If the active target isn't satisfied within a short interval, the app **re-prompts gently** (a softer restatement of the same instruction, never a nag), and if the angle still can't be reached after a longer timeout it **skips** that cell — moving the active target on to the next needed angle and leaving the skipped cell as a visible gap to come back to (by tap, §9). A stubborn straight-down look on a wriggling toddler must never deadlock the whole sitting; the flow always keeps moving. Skipped cells are exactly the angles progressive enrolment (§14) is built to backfill from real life.

**Manual fallback retained.** The enlarged shutter is still there for a marginal cell the directed loop won't auto-commit (the operator judges the angle good enough and taps), and tapping any captured thumbnail still re-opens that one cell for review and redo (§9). Manual capture was the right Phase-1 instrument (builds 74-77 — collect scores with the operator in control before trusting any auto-fire); directed auto-capture is now the default, fulfilling the auto-capture intent tracked as [#86](https://github.com/carlheinmostert/myClick/issues/86).

**Known refinement (from the bench):** because "best" within the window is photo-quality, the window can still crown an unrepresentative frame *for its cell*. The contested-cell two-seat rule (§14, 2026-06-11) already shields deliberate corrections from that proxy — a correction holds its own seat and can never be displaced by a prettier sweep frame. Window selection within the sweep seat is still an open option (§25): keep best-photo-per-seat, top-N, or add an embedding-agreement check at commit. Directing the target does not change this; it only guarantees the frame the window is choosing among was held at the *right* angle.

### Why this reverses #129

The continuous-harvest decision (#129) optimised for **operator effort** — wave your head about, let the app catch whatever angles go by. It worked, but the bench and on-device sittings exposed two costs that directed capture removes:

- **Accidental off-angle fills.** With every cell live at once, a frame caught *mid-turn* — on the way from one asked-for pose to another — could satisfy some intermediate cell's pose test and be harvested. The cell then held a half-committed, weakly-deliberate exemplar. Directed capture only ever accepts a frame at the **named** angle, so every stored capture is one the operator was deliberately holding.
- **Muddy per-angle separation.** Opportunistic harvest tended to crowd the easy frontal-ish angles (those drift past constantly) and starve the hard diagonals (you have to *mean* to hit them). Naming one target at a time forces even coverage: the app doesn't advance off a needed hard angle just because an easy one floated by, so the grid fills cleanly instead of lopsidedly.

The trade is a little more structure for the operator (do *this* angle now, not *any* angle) in exchange for **deliberate capture and cleaner per-angle coverage** — and recognition quality is enrolment quality, so that trade is the right one. The voice and the pulsing cell (§9) are what make the added structure feel like guidance, not work.

---

## 9. The enrolment screen: a spatial constellation

Captures are **not** an anonymous pile. Each thumbnail is **pinned to its position around the face**, where that angle actually is: left-profile sits left, the down capture sits below, a down-left diagonal sits down-and-left. A constellation ringing the live preview. It does three jobs at once:

- a **live coverage map** — an empty spot *is* an uncovered angle, so the diagonal holes become visible gaps the eye is drawn to fill;
- it gives the sitting **one goal at a time** — the **active target** (§8) — instead of "wave your head about";
- its positions *are* the angular cells from §4 — UI layout and data model are the same thing.

**Voice is the director; the pulsing cell is the read-free guidance.** Directed capture (§8) needs a way to tell the operator which single angle to do *now*, and the operator is usually looking at the *subject* (a child being orbited), not the screen. Two channels carry that, neither requiring the operator to read:

- **The active-target cell pulses.** The one cell the app is currently asking for **pulses** on the constellation, at its true geometric position. Glance down and you see *where* to put the head — top-left cell pulsing means "up and to the left." It is the only animated cell; every other cell is static (captured = solid thumbnail, still-needed = dashed gap).
- **Voice names the target.** myClick **speaks** the active target — "look up and to the left," "now turn right," "chin down a touch, hold it" — and speaks a short confirmation on each commit, so the operator can keep their eyes on the child and just follow the voice. The wording is the same yaw/pitch delta the directional-text guidance uses (below), spoken instead of (or alongside) read. Voice is a default-on setting for guided self-enrolment, respects the system mute switch, and **yields to VoiceOver** when VoiceOver is active so it never talks over the accessibility layer.

The on-screen **directional text** still renders the live delta to the active target ("tip your chin down and to the left," "hold it") for operators who are watching the screen, and is the visual twin of what the voice says. Together — pulse, voice, and text — the operator always knows the single thing to do next without hunting for it.

<figure>
<svg viewBox="0 0 360 560" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Enrolment constellation screen mockup" style="max-width:340px;width:100%;height:auto;font-family:-apple-system,Segoe UI,Roboto,sans-serif">
  <style>
    .phone{fill:#ffffff;stroke:#1f2328;stroke-width:2}
    .bar{font-size:15px;fill:#1f2328;font-weight:600}
    .hint{font-size:12px;fill:#656d76}
    .blur{fill:#c8ced6;opacity:.5}
    .head{fill:#eef1f4;stroke:#aab1ba;stroke-width:1.5}
    .thumbfill{fill:#1f2328}
    .need{fill:none;stroke:#1f2328;stroke-width:1.5;stroke-dasharray:4 4}
    .chip{fill:#ffffff;stroke:#1f2328}
    .chipon{fill:#1f2328}
    .chiponT{fill:#ffffff;font-size:11px}
    .chipT{fill:#1f2328;font-size:11px}
    .nameu{fill:none;stroke:#1f2328;stroke-width:1;stroke-dasharray:3 3}
  </style>
  <rect class="phone" x="10" y="10" width="340" height="540" rx="30"/>
  <text x="30" y="42" class="bar">Lauren</text>
  <line class="nameu" x1="30" y1="50" x2="96" y2="50"/>
  <text x="330" y="42" class="hint" text-anchor="end">7 / 9 looks</text>
  <g>
    <circle class="blur" cx="70" cy="150" r="26"/><circle class="blur" cx="300" cy="130" r="22"/>
    <circle class="blur" cx="290" cy="300" r="30"/><circle class="blur" cx="60" cy="330" r="24"/>
    <rect class="blur" x="40" y="64" width="280" height="300" rx="18" opacity=".16"/>
  </g>
  <g transform="translate(180,235)">
    <ellipse class="head" cx="0" cy="0" rx="52" ry="64"/>
    <circle cx="-18" cy="-8" r="4" fill="#6b7280"/><circle cx="18" cy="-8" r="4" fill="#6b7280"/>
    <path d="M-16 26 Q0 38 16 26" fill="none" stroke="#6b7280" stroke-width="2"/>
    <circle cx="0" cy="0" r="80" fill="none" stroke="#1f2328" stroke-width="1" opacity=".22"/>
  </g>
  <rect class="thumbfill" x="164" y="104" width="32" height="32" rx="6"/>
  <rect class="thumbfill" x="96" y="136" width="32" height="32" rx="6"/>
  <rect class="thumbfill" x="232" y="136" width="32" height="32" rx="6"/>
  <rect class="thumbfill" x="72" y="220" width="32" height="32" rx="6"/>
  <rect class="thumbfill" x="256" y="220" width="32" height="32" rx="6"/>
  <rect class="thumbfill" x="164" y="334" width="32" height="32" rx="6"/>
  <rect class="need" x="96" y="304" width="32" height="32" rx="6"/>
  <text x="112" y="325" text-anchor="middle" font-size="20" fill="#1f2328">+</text>
  <rect class="thumbfill" x="232" y="304" width="32" height="32" rx="6"/>
  <text x="180" y="400" class="hint" text-anchor="middle" style="font-size:13px;fill:#1f2328">Tip your chin down and to the left</text>
  <text x="180" y="418" class="hint" text-anchor="middle">88 / 100 · hold it</text>
  <g transform="translate(0,440)">
    <rect class="chipon" x="36" y="0" width="80" height="28" rx="14"/><text x="76" y="19" text-anchor="middle" class="chiponT">Bare</text>
    <rect class="chip" x="126" y="0" width="100" height="28" rx="14"/><text x="176" y="19" text-anchor="middle" class="chipT">Reading</text>
    <rect class="chip" x="236" y="0" width="92" height="28" rx="14"/><text x="282" y="19" text-anchor="middle" class="chipT">Sunglasses</text>
  </g>
  <circle cx="180" cy="500" r="22" fill="none" stroke="#1f2328" stroke-width="3"/>
  <circle cx="180" cy="500" r="15" fill="#1f2328"/>
  <circle cx="300" cy="500" r="15" fill="none" stroke="#1f2328" stroke-width="2"/>
  <path d="M293 500 a7 7 0 1 1 3 5" fill="none" stroke="#1f2328" stroke-width="2"/>
  <text x="180" y="540" class="hint" text-anchor="middle">Background blurred — only Lauren is captured</text>
</svg>
<figcaption><em>Mockup 2 — the enrolment screen. Create-first editable name (dashed underline, no Save). Two regions: a clean preview with the subject sharp and centred, background (and bystanders) blurred; below, the live score, directional guidance, variant chips, the enlarged shutter (manual fallback) and the flip icon. Captured looks ring the face at their true angle; the empty dashed cell is the diagonal still needed.</em></figcaption>
</figure>

Other UI rules carried forward from guided enrolment: **create-first naming** (the app bar shows the editable name itself — a unique default like "Member 57C6" under a dashed underline, tap to rename inline, **no Save button**; persistence is automatic); a **success cue** (haptic + voice) the instant a cell commits and the active target advances (so you can keep your eyes on the subject and follow the voice); **tap any captured thumbnail to review and redo** that one cell, and **tap a skipped/needed cell to make it the active target**; **unique names** enforced inline; a **"Next person"** action that saves the current person and resets without leaving the screen.

---

## 10. Subject-only capture: blur everyone else

Enrol in a noisy place — a school gate, a party — without a parade of strangers in frame. Two layers, and the second is the one that matters.

- **UX:** the live preview blurs everyone but the subject, so the screen is calm and you're not filming other people's children.
- **The guarantee (the real point):** the blur is the *visible face of a real promise* — during enrolment myClick only ever **detects and embeds the subject**, and background faces are **never processed or kept**. If we say "enrol anywhere, we capture no one but your person," the pipeline must honour it, not paint over it. No silent fallback. That's the whole brand in one screen.

**Technical note.** Standard person-segmentation (`VNGeneratePersonSegmentationRequest`) keeps *all* people sharp — it would leave bystanders visible. We specifically want **subject-only**: identify the dominant face (the one the directed capture loop is locked onto — largest / most central), keep a region around that person, and blur everything outside it, so other people are blurred *because* they are not the subject. This is "isolate one person," not "people vs background."

**The capture-trigger contract (2026-06-11).** Subject-only is enforced across *time*, not just per frame. A directed capture may commit only while all three hold (in addition to the active-target match of §8):

1. **Subject lock** — the capture subject is the same physical face that was selected when the active-target window armed, tracked by **geometric continuity only**: face-box overlap across consecutive frames (a face cannot teleport between frames). Losing the lock cancels any open capture window and silences the trigger until the locked subject is re-established as the clear dominant subject. Tracking never uses embeddings — bystanders are never embedded, not even to be rejected.
2. **Clear winner** — the existing relative dominance margin (currently 1.6×): clearly larger and more central than any other face.
3. **Dominance floor** — the subject must occupy at least a device-calibrated fraction of the frame (face-box fraction until person segmentation lands, person-mask fraction after), so background faces are structurally ineligible no matter how relatively dominant they are. (The percentage is an open dial, §25.)

And when the preview blur ships, the **same subject mask is applied to any retained review snapshot**, not only the live preview — no kept image may show a bystander's face the live preview would have blurred. Normative form: `myclick-protocol/PROTOCOL.md` §4.1.

**The b2 implementation contract (2026-06-11 — stack item 10, option B).** Slice 1 ships **box-based subject isolation**, not segmentation:

- **Region:** the subject region is the **locked subject's face box expanded by a margin dial** (`subjectRegionMargin`). No person-mask in slice 1.
- **Compositing:** a **full-frame blur** composited with the sharp subject region, joined by a **feathered edge** — never a hard cut.
- **Dials:** `blurRadius`, `subjectRegionMargin`, `edgeFeather` — all **device-tuned**. The on-device feel-loop sets them; no pre-committed numbers.
- **Named follow-up refinement:** **person-mask segmentation** (subject-only — isolate the locked person, per the technical note above) replaces the box region when it lands. The dials and compositing model stay.
- **One mask, three surfaces:** the SAME subject mask applies to (1) the live preview, (2) any retained review snapshot — closing finding 12 — and (3) the **persisted sidecar context crop**: the wider face-local context stored in a capture's sidecar is masked with this exact mask *before* sealing (§16/§17; normative form: `myclick-protocol/PROTOCOL.md` §4.8 as amended 2026-06-11).

---

## 11. How matching works, and why coverage helps

Recognition scores a probe face against a person's **set** of captures and takes the **maximum** cosine similarity (`RecognitionKit/Matcher.swift`), thresholded at **`Matcher.defaultThreshold = 0.40`** (calibrated on the labelled bench set: precision 1.00, recall 0.67; strangers ≤ ~0.32, genuine matches ≥ ~0.47).

> The earlier glasses issue ([#92](https://github.com/carlheinmostert/myClick/issues/92)) quoted `0.70`; that number is **stale** — re-calibrated to `0.40`. Principle unchanged, number fixed.

Two consequences fall straight out of "max-over-captures":

- **More coverage can only help recall.** Adding a capture is another chance to match; it can never lower an existing match. So the head-roll, the diagonal cells, and progressive backfill are all "free" in correctness terms — they only cost storage and a little match time.
- **Precision risk concentrates at the extremes.** Because matching takes the max, every capture you add can only *increase* what matches that person — including, if the capture is an ambiguous profile or a sunglasses shot, a *stranger* who sits near it. The captures that most help recall (hard profiles, sunglasses) are exactly where false-accept risk lives. So **the quality gate matters most precisely where coverage helps most**, and the `0.40` bar must not be lowered to chase a stubborn profile: strangers and even a glass-door reflection already score 0.25–0.35.

To bound growth, each `(angle, variant)` cell keeps at most **two** captures — the best sweep capture and the best deliberate correction, one seat per provenance class (§14) — so profiles never bloat and every match stays cheap.

---

## 12. Fail closed past the reliable cone

Capture as wide as the camera and detector stay reliable — the self-roll cone plus parent-orbit profiles — then let everything beyond it **fail closed: blur**. A side-on shot of your own child getting blurred is *annoying*; a stranger's profile getting *recognised* is *dangerous*. In myClick's model the unrecognised-profile blur is the **safe** failure, and we design toward it rather than straining to recognise every angle.

---

## 13. The variant axis: bare, reading glasses, sunglasses

People don't have one face — they have a bare one, a reading-glasses one, a sunglasses one. Each produces a meaningfully different embedding, so variant is a **second axis crossing angle** (the columns in Mockup 1).

**Settled:**

- **Additive passes.** Capture the full bare-face set first (cleanest geometry), then layer a short "glasses pass" on top — never instead-of. The flow asks once, "Do you regularly wear glasses?"
- **Tag every capture** with its variant, alongside the pose/yaw/pitch/score metadata already on `QualityCapture`.
- **Glare guidance** — soft, even light; no flash bouncing off the lenses (reflections tank the quality score).
- **Thin clear frames** are optional (a bare enrolment often still matches); **thick or tinted/transition frames** are strongly recommended to capture with glasses on (large embedding shift).

**Sunglasses are IN, on a stricter trust tier.** Earlier thinking scoped sunglasses *out*, for a sound reason: sunglasses occlude the eyes — the single most information-rich region — so a sunglasses capture matches its own enrolment poorly **and** is the template most likely to recognise the wrong person (the 90°-profile failure, amplified). Rather than exclude them, we model variant as a tagged axis where **each variant can carry its own confidence treatment**:

- **Bare** and **reading-glasses** matches use the normal `0.40` bar.
- A **sunglasses** match is allowed but held to a **stricter bar** (or surfaced as low-confidence), so myClick *can* recognise someone in sunglasses, but never trusts a sunglasses match enough to wave a stranger through.

Recall without buying the precision hole.

---

## 14. Progressive enrolment: learning from corrections

The strongest lever for the hard angles isn't a longer enrolment session — it's **real life**. Because you **fail closed**, you already have a review screen showing what got blurred. Make each wrongly-blurred face a **one-tap correction** that also *teaches* the profile.

This is the same gesture as the test bench's `approve / correct → ground-truth` loop — except where the bench records the correction to *measure* accuracy, production reuses it to *extend* the profile. Same tap; a biometric write instead of a label.

It has a lovely self-targeting property: the faces that get wrongly blurred are, by definition, the **hard poses** — the profiles and diagonals that miss. So the corrections you'd naturally make are exactly the captures the profile is starving for. **The failures become the training data.** (And they're perfectly in-distribution — real shots you'll take again — far better than a strained enrolment-session profile or a synthetic one.)

<figure>
<svg viewBox="0 0 720 240" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Progressive correction flow" style="max-width:720px;width:100%;height:auto;font-family:-apple-system,Segoe UI,Roboto,sans-serif">
  <style>
    .card{fill:#ffffff;stroke:#1f2328;stroke-width:1.5}
    .t{font-size:13px;fill:#1f2328}
    .s{font-size:11px;fill:#656d76}
    .pix{fill:#aab1ba}
    .arrow{stroke:#1f2328;stroke-width:1.5;fill:none;marker-end:url(#a)}
  </style>
  <defs><marker id="a" markerWidth="9" markerHeight="9" refX="7" refY="4" orient="auto"><path d="M0 0 L8 4 L0 8 z" fill="#1f2328"/></marker></defs>
  <g transform="translate(20,40)">
    <rect class="card" width="170" height="150" rx="10"/>
    <text x="12" y="24" class="t" style="font-weight:600">Review</text>
    <g transform="translate(60,60)">
      <rect class="pix" x="-26" y="-26" width="52" height="52" rx="6"/>
      <rect class="pix" x="-26" y="-26" width="16" height="16" opacity=".6"/>
      <rect class="pix" x="6" y="-10" width="16" height="16" opacity=".5"/>
      <rect class="pix" x="-10" y="8" width="16" height="16" opacity=".7"/>
    </g>
    <text x="85" y="130" class="s" text-anchor="middle">blurred as "stranger" (0.33)</text>
  </g>
  <g transform="translate(280,40)">
    <rect class="card" width="170" height="150" rx="10"/>
    <text x="12" y="24" class="t" style="font-weight:600">Tap → who is this?</text>
    <rect x="20" y="48" width="130" height="26" rx="13" fill="#1f2328"/>
    <text x="85" y="66" text-anchor="middle" fill="#fff" font-size="12">Lauren ✓</text>
    <rect x="20" y="84" width="130" height="22" rx="11" fill="none" stroke="#9aa2ab"/>
    <text x="85" y="99" text-anchor="middle" class="s">Carl</text>
    <text x="85" y="132" class="s" text-anchor="middle">correct — not "remember new"</text>
  </g>
  <g transform="translate(540,40)">
    <rect class="card" width="160" height="150" rx="10"/>
    <text x="12" y="24" class="t" style="font-weight:600">Learns</text>
    <text x="12" y="48" class="s">quality gate ✓</text>
    <text x="12" y="68" class="s">tag: down-left, bare</text>
    <text x="12" y="88" class="s">append to Lauren (owned)</text>
    <text x="12" y="108" class="s">takes the correction seat</text>
    <text x="12" y="132" class="s" style="font-style:italic">recognised next time</text>
  </g>
  <path class="arrow" d="M196 115 L274 115"/>
  <path class="arrow" d="M456 115 L534 115"/>
</svg>
<figcaption><em>Mockup 3 — progressive correction. A wrongly-blurred face on review is corrected to an existing roster member; if it clears the quality gate it's tagged and appended to that person's owned profile, where it takes the cell's correction seat (two seats per cell: best sweep + best correction, §14). The hard pose that just failed becomes a captured cell.</em></figcaption>
</figure>

**Guardrails (non-negotiable):**

- **Correction, never new enrolment.** The tap can only say "this is *someone already in your roster*," never "remember this new face." The moment it could mint a profile for an unknown face, it breaks *no persistent biometric for unconsented faces* — a load-bearing promise. Correcting among consented members is fine; remembering strangers is the line.
- **Proximity guard (2026-06-11).** A correction may only learn a face whose re-detected box **substantially overlaps the face the user tapped**. If reverse-detection cannot confirm the indicated face, the correction is refused with nothing learned — and the refusal says so honestly. A tap can never silently teach the system a different face than the one under the finger.
- **Occlusion inferred conservatively (2026-06-11).** Corrections carry occlusion state: if eye landmarks cannot be found on the corrected crop, the capture is stored **eyes-occluded** — which only ever *tightens* its matching bar (the sunglasses tier, §13). A mis-inference can over-restrict a capture; it can never loosen one.
- **Honest failure (2026-06-11).** A storage or persistence failure surfaces as a **storage failure**, never as a quality refusal — a failed write is not dressed up as a poor crop.
- **Quality-gated.** The same `CaptureQualityScorer` that runs the harvester gates the correction, so a blurry/ambiguous capture can't poison the profile (and, via max-matching, can't become a stranger-magnet).
- **Capped and seated (amended 2026-06-11).** Each (pose, variant) cell holds **two seats** — the best **sweep** capture (enrolment-session provenance) and the best **deliberate correction** (correction provenance). A correction never evicts a sweep capture and a sweep capture never evicts a correction; within each provenance class the best composite score wins its seat, so growth stays bounded at ≤ 2 captures per cell. The separation is the point: at teach time, every stored capture has just *failed* to clear the matching bar against the corrected face, so a deliberate correction is direct recognisability evidence that the photo-quality score — a proxy — must not silently discard. The second seat changes only the budget, not the matching composition: corrections retain the stricter corrected bar (protocol §7.1's tier mechanism, unchanged). The cell-protecting refinements carry over: the hard cap never evicts any seat-holder of an occupied cell (it binds only on surplus); legacy-migrated captures (sentinel pose) are exempt from per-cell collapse until a real sweep replaces them; and a scoped re-capture of one variant set replaces only that set's *sweep* captures — deliberate corrections survive and then compete for their correction seats as normal.

The mechanism reuses the review screen's existing pinch-zoom + tap-to-reverse-detect manual face capture; progressive enrolment is that capture wired back into the owning person's roster.

---

## 15. The consent boundary: only biometrics you own

Progressive enrolment writes biometric data, so it is bounded by **ownership**. In the data model, a person's face-vectors are owned by an account, encrypted under that account's key, and an account owns *its own* biometric plus the biometrics of *dependents it enrolled* (its children).

- **Your dependent (e.g. Lauren)** — you enrolled her, you own her templates → you **may** append corrected captures.
- **Another adult in the Click (e.g. Cat)** — that's *her* biometric, under *her* key. Your correction can't write into it; you don't own it and don't have her consent to extend it. Cat gets the benefit on *her* device when *she* corrects.

So progressive enrolment is for **"your dependents in the Click," plus yourself** — not everyone in the Click. (A correction *nudging* another adult's device to learn crosses the E2EE boundary and is a much larger feature — out of scope.)

---

## 16. The data model

Every capture is **labelled** — we know which look it is, how good it was, and (this spec) which variant and which cell it fills. The unlabelled six-embedding bag is gone.

```
EnrolledPerson { id: UUID, name: String, captures: [QualityCapture] }

QualityCapture {
  pose:       Pose        // Straight | Left | Right | Up | Down | Smile | diagonal cells
  variant:    Variant     // bare | readingGlasses | sunglasses        (this spec)
  embedding:  Embedding   // 512-d, L2-normalised (2048-byte blob) — the only biometric used for matching
  score:      Double      // pose-aware composite (poseQuality * imageQuality), 0..1, at capture time
  yaw:        Double      // radians, at capture time
  pitch:      Double      // radians, at capture time
  source:     Source      // enrolledInSession | correctedFromReview  (this spec — provenance)
  capturedAt: Date        // metadata, not biometric — staleness visible per capture   (2026-06-11)
  sidecar:    SidecarRef? // encrypted sidecar image on disk, 1:1 (ADR-0007): subject-masked
                          // context crop + matcherRect locating the aligned matcher crop
                          // within it; legacy form = bare tight matcher crop (protocol §4.8)
}
```

**One image per capture, encrypted, on-device** — alongside the labels, the embedding, the score and the two angles, each owned capture may carry exactly one stored image, sealed in the encrypted sidecar (§17, [ADR-0007](../../adr/0007-encrypted-face-crop-sidecar.md)): the **subject-masked context crop** — the wider face-local context with every region outside the subject's area masked *before* persistence (the §10 mask) — plus a **`matcherRect`** locating the tight aligned matcher crop it was embedded from within it (`myclick-protocol/PROTOCOL.md` §4.8 as amended 2026-06-11). Sidecars written before the b2 wave hold the bare tight matcher crop; those **legacy tight-crop sidecars remain valid and renderable** (equivalent to a `matcherRect` spanning the whole image). This is the durable on-device answer to "how well is this person enrolled?" — now auditable by eye, not just by score — and the data the bench correlates against real recognition outcomes. The `variant` and `source` fields are this spec's additions; `capturedAt` and `sidecar` are the 2026-06-11 wave's; the roster migration is cheap now while rosters are throwaway test data.

---

## 17. The privacy posture

Transient enrolment frames still never persist — and **the only stored image is the per-capture encrypted sidecar image** (revised 2026-06-11; [ADR-0007](../../adr/0007-encrypted-face-crop-sidecar.md)): the subject-masked context crop, or the bare matcher crop where no mask is available.

- Captured frames (the best-of-window winner, and any held for review/redo) live in **session memory only**, for the duration of the sitting, so the operator can tap any cell to review and redo it.
- All retained frames are **zeroed at the session boundary**: on save, on auto-save when leaving enrolment, on starting the next person, on leaving the screen, and on a per-cell retake. No raw frame is ever written to disk, and no image is ever written in the clear.
- **The sidecar is the one persisted image.** Each confirmed capture stores its **subject-masked context crop** — the wider face-local context with every region outside the subject's area blurred/masked **before** persistence (the §10 mask), plus **`matcherRect`** metadata locating the tight aligned matcher crop the embedding was computed from — falling back to the **bare tight aligned matcher crop** when no mask is available. The **unmasked context is never persisted**; never the full frame. (Legacy tight-crop sidecars from before the b2 wave remain valid and renderable.) Encrypted AES-GCM under a per-file content key wrapped by a Secure-Enclave-protected key, `NSFileProtectionComplete`, excluded from all backups, never exported, synced, or transmitted. It is decrypted only for (a) on-screen display to the capture's owner in the roster/enrolment UI and (b) local re-embedding when the embedding model is upgraded (a named use — re-embedding reads the `matcherRect` region). It is **crypto-shredded** the moment its capture is pruned, evicted, retaken, or its person deleted — 1:1 lifecycle, no orphans, with launch-time reconciliation. Owned biometrics only; default-on. Normative form: `myclick-protocol/PROTOCOL.md` §4.8 as amended 2026-06-11.
- The persisted biometric artefacts are therefore the **embedding** (the only biometric used for matching, and the only one that ever leaves the device — E2EE) and its **encrypted sidecar crop** (device-only). The frames remain transient.
- There is **no debug escape hatch that persists frames** — not in release, not in debug. Image-vs-score calibration that genuinely needs full pictures happens on the **test bench**, against a corpus where photos legitimately exist.
- **Auto-save on leaving** (back-swipe) persists captured cells without an explicit Save; a **partial** enrolment (one or more cells) is saved — the house rule is never to make the operator save manually.

The formal lifecycle records are [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md) (transient session-memory frames) and [ADR-0007](../../adr/0007-encrypted-face-crop-sidecar.md) (the encrypted sidecar; normative protocol form `myclick-protocol/PROTOCOL.md` §4.8); this section is the self-contained summary — you don't need to open the ADRs to build from this spec.

---

## 18. Set-level instruments and the Developer readout

From the persisted embeddings and angles we compute three **set-level** numbers, shown in the Developer readout only — instruments, not gates (Phase 1 acts on none of them):

1. **Consistency** — does each cell's embedding match the *other* cells' above the recognition threshold? An outlier is a subtly bad capture the per-frame score missed (e.g. a half-occluded but sharp face).
2. **Spread** — are the captures *not* near-identical? All-identical is the original six-frontal-frames failure; this is the standing check the fix holds.
3. **Coverage** — did the captured yaw/pitch actually span the target cells, or did the operator under-rotate?

The **Developer readout** is a default-OFF toggle in Settings → "Developer", **compiled out of App Store release builds** (present only in Debug/TestFlight). It governs only engineer-facing material: the per-frame sub-signal breakdown (poseQuality + pose error + raw yaw/pitch; imageQuality + sharpness + luminance + face fraction; Apple's `faceCaptureQuality` as a reference) and the set-level summary. The **headline score and the capture/review/redo controls are always-on product** — never behind a toggle. A privacy product must not ship a screen exposing capture internals to end users; those internals leave the binary entirely at release.

---

## 19. One scorer in RecognitionKit

The quality scorer — headline composite, sub-signals, and set-level computations — lives in **`RecognitionKit`**, the shared package the live app and the test bench both depend on. The app and the bench therefore compute the **identical** number for the same input: if the bench says a capture scores 0.62, the viewfinder says 0.62, because it's the same code. Any divergence would make the bench's correlations meaningless.

---

## 20. What changes vs the previous harvester

| Previously (continuous-harvest, build 89, [#129](https://github.com/carlheinmostert/myClick/issues/129)) | This spec |
|---|---|
| Six **cardinal** target slots | Denser **angle × variant** grid, diagonals included |
| **Opportunistic harvest** — all needed cells live at once; *any* qualifying frame harvested | **Directed capture** — one named **active target** at a time; only that angle is accepted (no off-angle fills) |
| Operator "waves head about"; the app catches what drifts past | App names one target; **voice + pulsing active-target cell** direct the operator (read-free) |
| A stuck angle has no escape — the cell just stays empty | **Gentle re-prompt + skip-after-timeout** keeps a wriggling child moving; skips backfill via §14 |
| Best-of-window picks best **photo** across whatever satisfied a cell | Same window, now **scoped to the active target**; recognisability still backfilled by **corrections**; consider top-N / embedding check |
| Captures shown in fixed slot positions | Captures **pinned at their true angle** — a coverage map |
| Background visible in preview | **Subject-only**: background + bystanders blurred, never processed |
| Bare face only | **Variants** axis (bare / reading / sunglasses-low-trust) |
| Enrolment is one session | **Progressive**: review-screen corrections extend owned profiles |
| One threshold for all | Per-variant trust tiers (sunglasses stricter) |
| `QualityCapture { pose, embedding, score, yaw, pitch }` | + `variant`, + `source` (provenance) |

The best-of-window scoring mechanic, the `CaptureQualityScorer`, the `QualityCapture` record and the in-memory posture are all reused — this puts the window *under a directed target* instead of a free-for-all, adds the voice/pulse direction, widens the target grid, adds a variant tag and a blur stage, and wires the review screen back into enrolment.

---

## 21. Roadmap / phasing

- **Shipped (builds 74-89):** guided pose state machine; pose-aware composite score; directional guidance; manual capture then continuous best-of-window harvest (the opportunistic model, #129); session-memory review/redo; auto-save partial enrolments; labelled `QualityCapture`; Developer readout; scorer in RecognitionKit.
- **This spec, sliced:** (a) denser angle grid + spatial-constellation UI; (b) **voice-led directed capture** — one active target at a time, only-the-active-target accepted, voice + pulsing active-target cell, gentle re-prompt + skip-after-timeout (reverses the #129 opportunistic harvest); (c) subject-only capture / background blur; (d) variant axis + sunglasses tier; (e) progressive enrolment via review correction.
- **Sequencing constraint:** progressive enrolment is a biometric **data-flow** change → its write path must land in the public `PROTOCOL.md` before it is built (§26).
- **Empirical, parallel:** the **Smile** cell doesn't verify a smile today (it fires on a centred neutral face); whether it earns its slot versus another angle is decided from the bench's quality data, not by gut.

---

## 22. Verification: the bench and the device-test plan

**On the bench** (everything here is measurable):

- **Angular coverage** — enrol with the roll/orbit, probe diagonal shots; watch the stuck-at-0.33 poses climb.
- **Variants** — enrol one condition, probe the other (the with/without-glasses pair); watch the match against `0.40`.
- **Sunglasses tier** — confirm a sunglasses probe of a *stranger* does not clear the stricter bar.
- **Progressive enrolment** — feed a corrected hard-pose capture into the roster, re-run, confirm the same shot now recognises **and** no stranger crept toward the line.
- **Regression guard** — the frontal-recovery case (0.54 / 0.61 / 0.66) becomes a fixture so a future change can't silently re-introduce the photo-quality-over-recognisability regression.

**On device** (the camera-dependent parts the simulator can only compile-check):

1. Open enrolment: the **live headline score** climbs as the angle/light/focus improve and **drops on a wrong angle even when sharp** (pose-aware, not frontality-biased).
2. **Directed target** — exactly one cell pulses as the active target, **voice names it**, and the on-screen directional text matches what you need to do to hit it; only when you hold *that* angle does it capture.
3. **Only the active target is accepted** — drift past a *different* needed angle (e.g. a clean left while the target is "up") and nothing is captured; the off-angle frame is ignored, not harvested.
4. **Re-prompt + skip** — sit on a hard angle without hitting it: the voice re-prompts gently, and after the timeout the active target advances, leaving the skipped cell a visible gap.
5. **Capture** lands in the right cell (directed best-of-window auto-commit, with the manual shutter as fallback), and a **success cue** (haptic + voice) fires on commit.
6. **Review/redo any cell** by tapping its thumbnail, any time in the sitting.
5. **Auto-save on leaving** persists captured cells, including a **partial** enrolment.
6. **No cleartext image on disk** — check Photos and app storage; only embeddings, scores, and the encrypted sidecar blobs (§17) exist — no raw frame, no cleartext crop.
7. **Developer readout** toggles the sub-signal breakdown + set-level summary on/off.
8. **Subject-only** — a bystander in frame is blurred and never appears as a second captured face.
9. End-to-end: a completed enrolment lands in the roster and a Mode A capture recognises the person (no regression to the capture pipeline, [#42](https://github.com/carlheinmostert/myClick/issues/42)).

(A release-build check that the Developer section is genuinely absent is a build-time verification, not a hands-on step.)

---

## 23. Components touched

- **`RecognitionKit`** — `CaptureQualityScorer` (headline composite + sub-signals + Apple's reference + set-level consistency/spread/coverage), shared app+bench; `FaceDetector` carries yaw/pitch/roll and the quality inputs (throttled live, full on the committed frame); `QualityCapture` gains `variant` + `source`; `Matcher` gains per-variant trust tiers.
- **`MyClick/Enrolment/EnrolmentModel`** — the directed-capture state machine over the angle×variant grid: a single **active target** (cursor) that advances one cell at a time, accept-only-the-active-target gating, best-of-window per active cell, gentle re-prompt + skip-after-timeout, directional guidance, voice-prompt stream, session-memory frames + review/redo, auto-save partial, variant pass, subject-only masking, zero-at-boundary.
- **`MyClick/Enrolment/EnrolmentVoice` + `EnrolmentSpeech`** — the speak-once-per-target coordinator (`AVSpeechSynthesizer`, audio session, system-mute respect, VoiceOver yield) over a pure phrasing map; default-on setting for guided self-enrolment.
- **`MyClick/Enrolment/EnrolmentView`** (+ `ConstellationOverlay`/cell) — two-region layout; the spatial constellation (thumbnails pinned at true angle, dashed gaps, **the active-target cell pulsing**); create-first editable name; variant chips; enlarged shutter + flip icon; gated Developer breakdown.
- **`MyClick/Camera/CameraSession`** — `switchCamera()` reused; subject-only blur stage in the preview path.
- **`MyClick/Review/*`** — the progressive-correction tap → quality gate → append-to-owned wiring (reusing pinch-zoom + reverse-detect manual capture).
- **`MyClick/Store/RosterStore`** — persist labelled captures with variant/source; append from corrections; prune to per-cell seats (best sweep + best correction); migration.
- **Settings** — the default-OFF "Developer" readout toggle, compiled out of release.
- **`ios/testbench`** — consume the shared scorer; correlate scores and the new variant/source against recognition outcomes; the regression-guard fixtures.
- **Untouched:** the embedder weights, the Mode A obscuring path, the viewfinder recognition overlay.

---

## 24. Decision log

Carried forward and merged from the folded specs, newest context last.

- **Instrument first, gate later.** Don't guess thresholds; measure, surface, let the operator decide, then calibrate gates from real numbers. (Born from a mis-set auto-advance gate.)
- **Pose-aware composite headline, not Apple's `faceCaptureQuality`.** Apple's metric is frontality-biased and can't tell a correct angled pose from a wrong frontal one; demoted to a debug reference.
- **Persist a labelled record (`QualityCapture`).** Durable on-device audit of enrolment quality; fuel for the bench's correlations; kills the unlabelled embedding bag.
- **Session-memory snapshots, never to disk in the clear, zeroed at the boundary; no debug escape hatch.** ([ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md); since 2026-06-11 the confirmed matcher crop persists only as the encrypted sidecar, [ADR-0007](../../adr/0007-encrypted-face-crop-sidecar.md).)
- **Auto-save partial enrolments.** House rule: never make the operator save manually.
- **One scorer in RecognitionKit.** App and bench compute the identical number, or the bench is meaningless.
- **Best-of-window over first-fit/manual** for the per-cell scoring, with a manual fallback retained — now scoped to a single directed target (next bullet).
- **Voice-led directed capture; reverses the #129 opportunistic harvest.** One named **active target** at a time; **only the active target is accepted** (no accidental off-angle fills); **voice as the director + the pulsing active-target cell** as read-free guidance; **gentle re-prompt then skip-after-timeout** so a stubborn angle can't deadlock a wriggling child. The best-of-window mechanic is kept *underneath* the directed target. Rationale: **deliberate capture beats lucky capture** — cleaner, more even per-angle coverage, and every stored frame was held at the asked-for angle. (this spec)
- **Coverage is angle × variant; cell = UI position = coverage target = capture-seat bucket.** (this spec)
- **Head-roll (adults) / parent-orbit (children); fail closed past the reliable cone.** (this spec)
- **Subject-only capture with a real no-background-processing guarantee.** (this spec)
- **Sunglasses IN, on a stricter trust tier** (was out-of-scope; reversed with the tier mechanism). (this spec)
- **Progressive enrolment via review-screen correction, for owned biometrics only, quality-gated, capped.** (this spec)
- **Threshold stays `0.40`; never lowered to chase a profile.** Corrects the stale `0.70` in #92. (this spec)
- **No TrueDepth/LiDAR.** 2D Vision pose throughout; depth would change the use case, not just the pipeline. (this spec)
- **Capture-trigger trio: subject lock + clear winner + dominance floor.** Lock by geometric continuity only (never embeddings — bystanders are never embedded, not even for rejection); loss of lock cancels the window and silences the trigger; the 1.6× margin stays; a device-calibrated floor makes background faces structurally ineligible. Preview subject mask extends to any retained review snapshot. (2026-06-11)
- **Encrypted face-crop sidecar, default-on.** Each owned capture stores its tight aligned matcher crop — AES-GCM, SE-wrapped per-file key, no backup, never leaves the device, crypto-shredded 1:1 with its capture; owner display and re-embed-on-model-upgrade are the only decrypt uses. Revises "embeddings are the only persisted biometric artefact." Plus `capturedAt` on every capture. ([ADR-0007](../../adr/0007-encrypted-face-crop-sidecar.md).) (2026-06-11)
- **Contested cells hold two seats — best sweep + best correction (Carl, 2026-06-11; evidence beats the photo-score proxy).** A (pose, variant) cell keeps the best sweep capture and the best deliberate correction, one seat per provenance class; neither evicts the other, the hard cap never evicts a seat-holder, growth stays bounded at ≤ 2 per cell, and corrections retain the stricter corrected bar. Protocol §4.7 amended in the same change.

---

## 25. Decisions made / open questions

**Decided:** everything in §24.

**Open (dials, not blockers):**

- **Grid density** — how fine the angular lattice is (six points → ring with diagonals → finer). Set on-device.
- **Sunglasses bar** — the exact stricter threshold (or low-confidence treatment) — calibrate on the bench.
- **Window selection** — within the sweep seat: keep best-photo-per-seat, top-N, or add an embedding-agreement check at commit. (The correction seat is already evidence-protected — §14.)
- **Dominance-floor percentage** — the device-calibrated minimum fraction of the frame the subject must occupy (face-box fraction until person segmentation lands, person-mask fraction after) — calibrate per device class on the bench.
- **Per-person cap size** — exact value from the bench; whatever the number, the cap never evicts any seat-holder of an occupied (pose, variant) cell (best sweep or best correction) — it binds only on surplus (§14).
- **Smile cell's fate** — earns its slot or yields to another angle; decided from bench data.
- **Roster migration shape** — migrate old unlabelled rosters vs discard (acceptable to discard test data).
- **Cross-account learning** — one member's correction nudging another adult's device. Deferred (E2EE boundary).

---

## 26. Follow-ups

- **Protocol-spec entry.** Progressive enrolment is a biometric **data-flow** change → by *protocol-spec-first*, the write path (correction → quality gate → append to owned, E2EE roster) must land in the public `myclick-protocol/PROTOCOL.md` before implementation.
- **ADR.** Record the depth-vs-2D and sunglasses-tier decisions as an ADR under `docs/adr/`. ([ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md) already covers the in-memory snapshot posture.)
- **Issue hygiene.** [#92](https://github.com/carlheinmostert/myClick/issues/92), [#42](https://github.com/carlheinmostert/myClick/issues/42) and [#86](https://github.com/carlheinmostert/myClick/issues/86) are folded into this spec — link and close. File implementation slices (§21) once the protocol entry lands.
