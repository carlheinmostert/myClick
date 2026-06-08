# Enrolment coverage, variants & progressive recognition — design spec

> Status: **design approved** (supersedes the design-approval gate on [#92](https://github.com/carlheinmostert/myClick/issues/92)). Date: 2026-06-08. Author: Carl + Claude, from a test-bench session.

## Table of contents

1. [What this spec decides](#what-this-spec-decides)
2. [Why now — what the bench showed](#why-now--what-the-bench-showed)
3. [The mental model: coverage is a grid](#the-mental-model-coverage-is-a-grid)
4. [Capture choreography: roll and orbit](#capture-choreography-roll-and-orbit)
5. [The enrolment screen: a spatial constellation](#the-enrolment-screen-a-spatial-constellation)
6. [Subject-only capture: blur everyone else](#subject-only-capture-blur-everyone-else)
7. [How matching actually works, and why coverage helps](#how-matching-actually-works-and-why-coverage-helps)
8. [Fail closed past the reliable cone](#fail-closed-past-the-reliable-cone)
9. [The variant axis: bare, reading glasses, sunglasses](#the-variant-axis-bare-reading-glasses-sunglasses)
10. [Progressive enrolment: learning from corrections](#progressive-enrolment-learning-from-corrections)
11. [The consent boundary: only biometrics you own](#the-consent-boundary-only-biometrics-you-own)
12. [What changes vs the current harvester](#what-changes-vs-the-current-harvester)
13. [Verification on the bench](#verification-on-the-bench)
14. [Relationship to other issues and specs](#relationship-to-other-issues-and-specs)
15. [Decisions made / open questions](#decisions-made--open-questions)
16. [Follow-ups](#follow-ups)

---

## What this spec decides

How myClick enrols a person so it recognises them reliably in real life — across **angles** they turn their head to, and across the **variants** of how they actually appear (bare face, reading glasses, sunglasses). It pulls four threads into one coherent picture:

- **Angular coverage** — a continuous head-roll (adults) or parent-orbit (children) instead of six discrete posed snapshots, with the captures laid out spatially so coverage gaps are visible.
- **Subject isolation** — the background is blurred so you can enrol in a busy place without capturing bystanders, and so the pipeline only ever processes the one person you're enrolling.
- **Variants** — bare / reading-glasses / sunglasses as a second axis crossing angle, with sunglasses held to a stricter trust tier because the eyes carry most of the signal.
- **Progressive enrolment** — every wrongly-blurred face on the review screen is a one-tap chance to teach the profile, for the people whose biometrics you own.

It supersedes the `awaiting-design-approval` gate on [#92 (glasses-aware enrolment)](https://github.com/carlheinmostert/myClick/issues/92) and layers on the guided-enrolment and capture-quality work already specced.

---

## Why now — what the bench showed

A test-bench session on 2026-06-08 surfaced three things that this spec answers.

**1. The half-second window optimises the wrong target.** Enrolment today opens a `0.5s` best-of-window when a pose is satisfied and keeps the highest-scoring frame. But "best" is a **photo-quality** composite — `poseQuality × imageQuality` (sharpness, brightness, how much of the frame the face fills). It never looks at the *embedding*. Recognisability is assumed to ride along with photo quality, and usually it does — but the bench caught a case where it didn't: a re-enrolment whose frontal captures scored well on quality matched the subject's real frontal photos *worse* than the previous enrolment (0.47 → 0.37, dropping a frontal out of recognition). A second re-capture fixed it (0.54 / 0.61 / 0.66 — best ever), confirming the window simply crowned a weak frontal exemplar. The lesson: **a green quality readout on the device does not mean the person will be recognised.** Only the bench measures the latter.

**2. The six-slot grid has diagonal holes.** Enrolment aims at six *cardinal* looks — straight, left, right, up, down, smile. But a face turned **and** tilted down at the same time (e.g. someone looking at a laptop) is a *diagonal* pose that no cardinal capture covers, and the best-of matcher can't interpolate between a level left-profile and a straight-down look. Those shots sat stuck at ~0.33 regardless of how clean the capture was.

**3. Profiles have a ceiling.** The embedding model (MobileFaceNet) is frontal-biased: a strong side-on view genuinely carries less of the information it was trained on. More coverage lifts profile scores, but a true 90° profile will always be the soft spot — and it is also where different people resemble each other most, so it is where false matches are most likely.

---

## The mental model: coverage is a grid

Stop thinking "six poses." Think of enrolment coverage as a small **grid with two axes**:

- **Angle** (yaw × pitch) — where the head is turned and tilted.
- **Variant** — bare face, reading glasses, sunglasses.

Each cell of that grid is **one thing wearing three hats**:

1. a **position in the UI** (where its thumbnail sits around the face),
2. a **coverage target** the matcher cares about, and
3. a **pruning bucket** that holds the single best capture for that angle-and-variant.

One concept, three jobs. The UI layout *is* the data model. That unification is what keeps the whole feature simple as it grows.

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
  <!-- column headers (variants) -->
  <text x="250" y="64" class="lbl" text-anchor="middle">Bare</text>
  <text x="420" y="64" class="lbl" text-anchor="middle">Reading glasses</text>
  <text x="600" y="64" class="lbl" text-anchor="middle">Sunglasses</text>
  <!-- row labels (angles) -->
  <text x="150" y="100" class="lbl" text-anchor="end">up-left  ·  up  ·  up-right</text>
  <text x="150" y="150" class="lbl" text-anchor="end">left  ·  straight  ·  right</text>
  <text x="150" y="200" class="lbl" text-anchor="end">dn-left  ·  down  ·  dn-right</text>
  <!-- a 3x3 mini-grid per variant column -->
  <!-- BARE: all filled -->
  <g transform="translate(210,80)">
    <rect class="cellfill filled" x="0" y="0" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="0" width="24" height="24" rx="4"/><rect class="cellfill filled" x="56" y="0" width="24" height="24" rx="4"/>
    <rect class="cellfill filled" x="0" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="56" y="40" width="24" height="24" rx="4"/>
    <rect class="cellfill needed" x="0" y="80" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="80" width="24" height="24" rx="4"/><rect class="cellfill needed" x="56" y="80" width="24" height="24" rx="4"/>
  </g>
  <!-- READING: partly filled -->
  <g transform="translate(384,80)">
    <rect class="cellfill needed" x="0" y="0" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="0" width="24" height="24" rx="4"/><rect class="cellfill needed" x="56" y="0" width="24" height="24" rx="4"/>
    <rect class="cellfill filled" x="0" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="56" y="40" width="24" height="24" rx="4"/>
    <rect class="cellfill needed" x="0" y="80" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="80" width="24" height="24" rx="4"/><rect class="cellfill needed" x="56" y="80" width="24" height="24" rx="4"/>
  </g>
  <!-- SUNGLASSES: low-trust tier, sparse -->
  <g transform="translate(564,80)">
    <rect class="cellfill lowtrust" x="0" y="0" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="28" y="0" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="56" y="0" width="24" height="24" rx="4"/>
    <rect class="cellfill lowtrust" x="0" y="40" width="24" height="24" rx="4"/><rect class="cellfill filled" x="28" y="40" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="56" y="40" width="24" height="24" rx="4"/>
    <rect class="cellfill lowtrust" x="0" y="80" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="28" y="80" width="24" height="24" rx="4"/><rect class="cellfill lowtrust" x="56" y="80" width="24" height="24" rx="4"/>
  </g>
  <!-- legend -->
  <g transform="translate(210,250)">
    <rect class="cellfill filled" x="0" y="-12" width="16" height="16" rx="3"/><text x="22" y="0" class="sub">captured</text>
    <rect class="cellfill needed" x="120" y="-12" width="16" height="16" rx="3"/><text x="142" y="0" class="sub">gap — go get it</text>
    <rect class="cellfill lowtrust" x="300" y="-12" width="16" height="16" rx="3"/><text x="322" y="0" class="sub">low-trust tier (sunglasses)</text>
  </g>
</svg>
<figcaption><em>Mockup 1 — the coverage grid. Solid = captured; dashed = a gap the UI nudges you to fill; the sunglasses column lives in a stricter trust tier. The diagonal holes (dn-left / dn-right) are the bench's stuck-at-0.33 poses.</em></figcaption>
</figure>

---

## Capture choreography: roll and orbit

**Who is being enrolled decides what you can capture.**

- **An adult enrolling themselves** is stuck in roughly a **45° cone**. A front-camera selfie-roll can't reach a true profile: past ~45° of turn you lose an eye to the camera, you can't see the on-screen guidance, and — quietly important — the *face detector and landmark alignment also degrade*, so the crop feeding the embedding is already compromised. The Face ID "roll your head in a circle" gesture is the right UX here, but its reach is Face ID's reach.
- **A child being enrolled** — myClick's main case — is the opposite. The *parent* holds the phone and points the **rear** camera at the child, and can simply **walk around** them, capturing genuine left/right profiles with the better camera while the child holds their gaze forward. The choreography does what a self-roll can't, with no 45° ceiling.

> **Why we can borrow Face ID's gesture but not its results:** Face ID works because it captures *depth* — a 3D mesh, which is angle-invariant (a profile is just the shape rotated). myClick captures *2D embeddings*, which are frontal-biased. So a sweep buys **coverage**, not Face ID's **angle-invariance**. Matching Face ID would need a TrueDepth/LiDAR pipeline, which only works up close on a cooperative subject — useless for recognising a child across a playground, which is the actual job.

---

## The enrolment screen: a spatial constellation

The roll/orbit harvests continuously, but captures are **not** an anonymous pile. Each thumbnail is **pinned to its position around the face**, where that angle actually is: left-profile sits left, the down capture sits below, a down-left diagonal sits down-and-left. A little constellation ringing the live preview.

This is more than decoration — it does three jobs at once:

- It is a **live coverage map**: an empty spot *is* an uncovered angle, so the diagonal holes become visible gaps the eye is drawn to fill.
- It gives the roll **goals** instead of a vague "wave your head about."
- Its positions *are* the angular cells from the grid above — UI layout and data model are the same thing.

<figure>
<svg viewBox="0 0 360 560" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Enrolment constellation screen mockup" style="max-width:340px;width:100%;height:auto;font-family:-apple-system,Segoe UI,Roboto,sans-serif">
  <style>
    .phone{fill:#ffffff;stroke:#1f2328;stroke-width:2}
    .bar{font-size:15px;fill:#1f2328;font-weight:600}
    .hint{font-size:12px;fill:#656d76}
    .blur{fill:#c8ced6;opacity:.5}
    .head{fill:#eef1f4;stroke:#aab1ba;stroke-width:1.5}
    .thumb{fill:#eef1f4;stroke:#9aa2ab}
    .thumbfill{fill:#1f2328}
    .need{fill:none;stroke:#1f2328;stroke-width:1.5;stroke-dasharray:4 4}
    .chip{fill:#ffffff;stroke:#1f2328}
    .chipon{fill:#1f2328}
    .chiponT{fill:#ffffff;font-size:11px}
    .chipT{fill:#1f2328;font-size:11px}
  </style>
  <!-- phone -->
  <rect class="phone" x="10" y="10" width="340" height="540" rx="30"/>
  <text x="30" y="44" class="bar">Enrol Lauren</text>
  <text x="330" y="44" class="hint" text-anchor="end">7 / 9</text>
  <!-- blurred background suggestion (bystanders softened) -->
  <g>
    <circle class="blur" cx="70" cy="150" r="26"/>
    <circle class="blur" cx="300" cy="130" r="22"/>
    <circle class="blur" cx="290" cy="300" r="30"/>
    <circle class="blur" cx="60" cy="330" r="24"/>
    <rect class="blur" x="40" y="60" width="280" height="430" rx="18" opacity=".18"/>
  </g>
  <!-- subject head, centred & sharp -->
  <g transform="translate(180,250)">
    <ellipse class="head" cx="0" cy="0" rx="52" ry="64"/>
    <circle cx="-18" cy="-8" r="4" fill="#6b7280"/>
    <circle cx="18" cy="-8" r="4" fill="#6b7280"/>
    <path d="M-16 26 Q0 38 16 26" fill="none" stroke="#6b7280" stroke-width="2"/>
    <circle cx="0" cy="0" r="78" fill="none" stroke="#1f2328" stroke-width="1" opacity=".25"/>
  </g>
  <!-- constellation thumbnails around the head, at compass + diagonal positions -->
  <!-- up -->
  <rect class="thumbfill" x="164" y="120" width="32" height="32" rx="6"/>
  <!-- up-left / up-right -->
  <rect class="thumbfill" x="96" y="150" width="32" height="32" rx="6"/>
  <rect class="thumbfill" x="232" y="150" width="32" height="32" rx="6"/>
  <!-- left / right (profiles) -->
  <rect class="thumbfill" x="74" y="234" width="32" height="32" rx="6"/>
  <rect class="thumbfill" x="254" y="234" width="32" height="32" rx="6"/>
  <!-- down -->
  <rect class="thumbfill" x="164" y="348" width="32" height="32" rx="6"/>
  <!-- down-left = NEEDED (the diagonal hole) -->
  <rect class="need" x="96" y="318" width="32" height="32" rx="6"/>
  <text x="112" y="338" text-anchor="middle" font-size="20" fill="#1f2328">+</text>
  <!-- down-right captured -->
  <rect class="thumbfill" x="232" y="318" width="32" height="32" rx="6"/>
  <!-- guidance line -->
  <text x="180" y="430" class="hint" text-anchor="middle">Tip your chin down and to the left to fill the last look</text>
  <!-- variant chips -->
  <g transform="translate(0,470)">
    <rect class="chipon" x="36" y="0" width="80" height="30" rx="15"/>
    <text x="76" y="20" text-anchor="middle" class="chiponT">Bare</text>
    <rect class="chip" x="126" y="0" width="100" height="30" rx="15"/>
    <text x="176" y="20" text-anchor="middle" class="chipT">Reading</text>
    <rect class="chip" x="236" y="0" width="92" height="30" rx="15"/>
    <text x="282" y="20" text-anchor="middle" class="chipT">Sunglasses</text>
  </g>
  <text x="180" y="525" class="hint" text-anchor="middle">Background blurred — only Lauren is captured</text>
</svg>
<figcaption><em>Mockup 2 — the enrolment screen. The subject sits sharp and centred; the background (and any bystanders) is blurred. Captured looks ring the face at their true angle; the empty dashed cell is the diagonal the system still needs. Variant chips switch which layer you're filling.</em></figcaption>
</figure>

---

## Subject-only capture: blur everyone else

Enrol in a noisy place — a school gate, a party — without a parade of strangers in frame. Two layers, and the second is the one that matters.

- **UX:** the live preview blurs everyone but the subject, so the screen is calm and you're not filming other people's children.
- **The guarantee (the real point):** the blur is the *visible face of a real promise* — during enrolment myClick only ever **detects and embeds the subject**, and background faces are **never processed or kept**. If we say "enrol anywhere, we capture no one but your person," the pipeline must honour it, not paint over it. No silent fallback. That is the whole brand in one screen.

**Technical note.** Standard person-segmentation keeps *all* people sharp — it would leave the bystanders visible. We specifically want **subject-only**: identify the dominant face (the one the harvester is locked onto — largest / most central), keep a region around that person, and blur everything outside it, so other people are blurred *because* they are not the subject. This is "isolate one person," not "people vs background."

---

## How matching actually works, and why coverage helps

Recognition scores a probe face against a person's **set** of enrolled captures and takes the **maximum** cosine similarity (`RecognitionKit/Matcher.swift`), thresholded at **`Matcher.defaultThreshold = 0.40`**.

> Note: [#92](https://github.com/carlheinmostert/myClick/issues/92) quotes the threshold as `0.70`. That number is **stale** — it was re-calibrated to `0.40` on the labelled bench set (precision 1.00, recall 0.67; strangers ≤ ~0.32, genuine matches ≥ ~0.47). The *principle* in #92 holds; the number is updated here.

Two consequences fall straight out of "max-over-captures":

- **More coverage can only help recall.** Adding a capture is another chance to match; it can never lower an existing match. So a head-roll, the diagonal cells, and progressive backfill are all "free" in correctness terms — they only cost storage and a little match time.
- **Precision risk concentrates at the extremes.** Because matching takes the max, every capture you add can only *increase* what matches that person — including, if the capture is an ambiguous profile or a sunglasses shot, a *stranger* who happens to sit near it. The captures that most help recall (hard profiles, sunglasses) are exactly where false-accept risk lives. So **the quality gate matters most precisely where coverage helps most**, and the `0.40` bar must not be lowered to chase a stubborn profile: strangers and even a glass-door reflection already score 0.25–0.35.

To bound growth, each `(angle, variant)` cell keeps only its **best** capture (prune-to-best-per-cell), so profiles never bloat and every match stays cheap.

---

## Fail closed past the reliable cone

Capture as wide as the camera and detector stay reliable — the self-roll cone plus parent-orbit profiles — and then let everything beyond it **fail closed: blur**. A side-on shot of your own child getting blurred is *annoying*; a stranger's profile getting *recognised* is *dangerous*. In myClick's model the unrecognised-profile blur is the **safe** failure, and we design toward it rather than straining to recognise every angle.

---

## The variant axis: bare, reading glasses, sunglasses

People don't have one face — they have a bare one, a reading-glasses one, a sunglasses one. Each produces a meaningfully different embedding, so variant is a **second axis crossing angle** (the columns in Mockup 1). Most of the shape was already settled in [#92](https://github.com/carlheinmostert/myClick/issues/92); this spec keeps it and resolves the one open question.

**Settled (from #92):**

- **Additive passes.** Capture the full bare-face set first (cleanest geometry), then layer a short "glasses pass" on top — never instead-of.
- **Tag every capture** with its variant, alongside the pose/yaw/pitch/score metadata already stored on `QualityCapture`.
- **Glare guidance** — soft, even light; no flash bouncing off the lenses (reflections tank the quality score).

**Resolved here — sunglasses are IN, on a stricter trust tier.** #92 originally scoped sunglasses *out*, for a sound reason: sunglasses occlude the eyes, the single most information-rich region, so a sunglasses capture matches its own enrolment poorly **and** is the template most likely to recognise the wrong person — the same failure shape as a 90° profile, amplified. Rather than exclude them, we model variant as a tagged axis where **each variant can carry its own confidence treatment**:

- **Bare** and **reading-glasses** matches use the normal `0.40` bar.
- A **sunglasses** match is allowed but held to a **stricter bar** (or surfaced as low-confidence), so myClick *can* recognise Lauren in sunglasses, but never trusts a sunglasses match enough to wave a stranger through.

This integrates the concept you asked for while respecting the physics: recall without buying the precision hole.

---

## Progressive enrolment: learning from corrections

The strongest lever for the hard angles isn't a longer enrolment session — it's **real life**. Because you **fail closed**, you already have a review screen showing what got blurred. Make each wrongly-blurred face a **one-tap correction** that also *teaches* the profile.

This is the same gesture as the test bench's `approve / correct → ground-truth` loop — except where the bench records the correction to *measure* accuracy, production reuses it to *extend* the profile. Same tap; a biometric write instead of a label.

It has a lovely self-targeting property: the faces that get wrongly blurred are, by definition, the **hard poses** — the profiles and diagonals that miss. So the corrections you'd naturally make are exactly the captures the profile is starving for. **The failures become the training data.**

<figure>
<svg viewBox="0 0 720 240" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Progressive correction flow" style="max-width:720px;width:100%;height:auto;font-family:-apple-system,Segoe UI,Roboto,sans-serif">
  <style>
    .card{fill:#ffffff;stroke:#1f2328;stroke-width:1.5}
    .t{font-size:13px;fill:#1f2328}
    .s{font-size:11px;fill:#656d76}
    .head{fill:#eef1f4;stroke:#aab1ba}
    .pix{fill:#aab1ba}
    .arrow{stroke:#1f2328;stroke-width:1.5;fill:none;marker-end:url(#a)}
  </style>
  <defs><marker id="a" markerWidth="9" markerHeight="9" refX="7" refY="4" orient="auto"><path d="M0 0 L8 4 L0 8 z" fill="#1f2328"/></marker></defs>
  <!-- step 1: review shows blurred face -->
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
  <!-- step 2: tap -> that's Lauren -->
  <g transform="translate(280,40)">
    <rect class="card" width="170" height="150" rx="10"/>
    <text x="12" y="24" class="t" style="font-weight:600">Tap → who is this?</text>
    <rect x="20" y="48" width="130" height="26" rx="13" fill="#1f2328"/>
    <text x="85" y="66" text-anchor="middle" fill="#fff" font-size="12">Lauren ✓</text>
    <rect x="20" y="84" width="130" height="22" rx="11" fill="none" stroke="#9aa2ab"/>
    <text x="85" y="99" text-anchor="middle" class="s">Carl</text>
    <text x="85" y="132" class="s" text-anchor="middle">correct — not "remember new"</text>
  </g>
  <!-- step 3: quality gate -> profile -->
  <g transform="translate(540,40)">
    <rect class="card" width="160" height="150" rx="10"/>
    <text x="12" y="24" class="t" style="font-weight:600">Learns</text>
    <text x="12" y="48" class="s">quality gate ✓</text>
    <text x="12" y="68" class="s">tag: down-left, bare</text>
    <text x="12" y="88" class="s">append to Lauren</text>
    <text x="12" y="108" class="s">(prune to best-per-cell)</text>
    <text x="12" y="132" class="s" style="font-style:italic">she's recognised next time</text>
  </g>
  <path class="arrow" d="M196 115 L274 115"/>
  <path class="arrow" d="M456 115 L534 115"/>
</svg>
<figcaption><em>Mockup 3 — progressive correction. A wrongly-blurred face on review is corrected to an existing roster member; if it clears the quality gate it's tagged and appended to that person's owned profile, then pruned to best-per-cell. The hard pose that just failed becomes a captured cell.</em></figcaption>
</figure>

**Guardrails (non-negotiable):**

- **Correction, never new enrolment.** The tap can only say "this is *someone already in your roster*," never "remember this new face." The moment it could mint a profile for an unknown face, it breaks *no persistent biometric for unconsented faces* — a load-bearing promise. Correcting among consented members is fine; remembering strangers is the line.
- **Quality-gated.** The same `CaptureQualityScorer` that runs the harvester gates the correction, so a blurry/ambiguous capture can't poison the profile (and, via max-matching, can't become a stranger-magnet).
- **Capped and pruned.** Best-per-cell, bounded template count.

---

## The consent boundary: only biometrics you own

Progressive enrolment writes biometric data, so it is bounded by **ownership**. In the data model, a person's face-vectors are owned by an account, encrypted under that account's key, and an account owns *its own* biometric plus the biometrics of *dependents it enrolled* (its children).

- **Your dependent (e.g. Lauren)** — you enrolled her, you own her templates → you **may** append corrected captures.
- **Another adult in the Click (e.g. Cat)** — that is *her* biometric, under *her* key. Your correction can't write into it; you don't own it and don't have her consent to extend it. Cat gets the benefit on *her* device when *she* corrects.

So progressive enrolment is for **"your dependents in the Click," plus yourself** — not everyone in the Click. (A correction *nudging* another adult's device to learn is a real idea, but it crosses the E2EE boundary and is a much larger feature — out of scope here.)

---

## What changes vs the current harvester

| Today (continuous-harvest, build 89) | This spec |
|---|---|
| Six **cardinal** target slots | Denser **angle × variant** grid, diagonals included |
| Best-of-window picks best **photo** | Same window, but recognisability backfilled by **corrections**; consider top-N-per-cell |
| Captures shown in fixed slot positions | Captures **pinned at their true angle** — a coverage map |
| Background visible in preview | **Subject-only**: background + bystanders blurred, never processed |
| Bare face only | **Variants** axis (bare / reading / sunglasses-low-trust) |
| Enrolment is one session | **Progressive**: review-screen corrections extend owned profiles |
| One threshold for all | Per-variant trust tiers (sunglasses stricter) |

The continuous-harvest machinery, the `CaptureQualityScorer`, and the `QualityCapture` metadata are all reused — this widens the target grid, adds a variant tag and a blur stage, and wires the review screen back into enrolment.

---

## Verification on the bench

Everything here is measurable with the existing bench (`docs` → "How myClick sees faces"; the workbench skill):

- **Angular coverage** — enrol with the roll/orbit, then probe diagonal shots; watch the stuck-at-0.33 poses climb.
- **Variants** — enrol one condition, probe the other (the with/without-glasses pair from #92); watch the match against `0.40`.
- **Sunglasses tier** — confirm a sunglasses probe of a stranger does **not** clear the stricter bar.
- **Progressive enrolment** — feed a corrected hard-pose capture into the roster, re-run, confirm the same shot now recognises **and** no stranger crept toward the line.
- **Regression guard** — the frontal-recovery case (0.54 / 0.61 / 0.66) becomes a fixture so a future change can't silently re-introduce the photo-quality-over-recognisability regression.

---

## Relationship to other issues and specs

- **[#92 Glasses-aware enrolment](https://github.com/carlheinmostert/myClick/issues/92)** — *subsumed*. This spec is its design approval; the variant axis here is #92 plus the sunglasses-tier resolution and the `0.70 → 0.40` correction. #92 should be linked to this spec and moved out of `awaiting-design-approval`.
- **#42 Guided / capture-quality enrolment** — the foundation this layers on (`CaptureQualityScorer`, `QualityCapture` metadata, the harvest flow).
- **[#127 face false-positives](https://github.com/carlheinmostert/myClick/issues/127) / #146 small-face floor / #51 / #130** — the *detection* side (precision vs recall). This spec is the *recognition* side; the two meet at the `0.40` line and the fail-closed posture.
- **Existing specs** — *Guided enrolment*, *Rigorous capture pipeline*, *Capture-quality instrumentation*, *Review screen*, *Manual face capture* — all in the Library under "Specs & plans"; this consolidates the enrolment philosophy across them.

---

## Decisions made / open questions

**Decided:**

- Coverage is an `angle × variant` grid; cell = UI position = coverage target = best-capture bucket.
- Head-roll (adults) / parent-orbit (children); fail closed past the reliable cone.
- Spatial-constellation enrolment UI with visible coverage gaps.
- Subject-only capture with a real no-background-processing guarantee.
- Sunglasses **in**, on a stricter trust tier.
- Progressive enrolment via review-screen correction, for owned biometrics only, quality-gated, capped.
- Threshold stays `0.40`; never lowered to chase a profile.

**Open:**

- **Grid density** — how fine the angular lattice is (six points → ring with diagonals → finer). A dial to set with Carl on-device.
- **Sunglasses bar** — the exact stricter threshold (or a low-confidence treatment) — calibrate on the bench.
- **Window selection** — whether to keep best-photo-per-cell, top-N-per-cell, or add an embedding-agreement check at commit.
- **Cross-account learning** — letting one member's correction nudge another adult's device. Deferred.

---

## Follow-ups

- **Protocol spec entry.** Progressive enrolment is a biometric **data-flow** change → by *protocol-spec-first*, the write path (correction → quality gate → append to owned, E2EE roster) must land in the public `myclick-protocol/PROTOCOL.md` before implementation.
- **ADR.** Record the depth-vs-2D reasoning and the sunglasses-tier decision as an ADR under `docs/adr/`.
- **Issue hygiene.** Link #92 to this spec; file implementation slices (grid + constellation UI; subject-only blur; variant tier; progressive correction) once the protocol entry lands.
