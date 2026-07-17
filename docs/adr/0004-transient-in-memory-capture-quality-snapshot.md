# ADR 0004 — Transient in-memory snapshot for capture-quality calibration: no image retention (even in debug), debug readout compiled out of release (AMENDED 2026-07-17 — the readout ships in production; see §5)

*Status: Accepted (2026-06-05; refined 2026-06-06 during device testing). **Superseded in part by [ADR-0047](0047-developer-section-ships-in-production.md) (2026-07-17):** the compile-out clause of §2 (the Developer section must be compiled out of shipped releases behind `MYCLICK_DEVELOPER`) is reversed — that section now ships in production, always; the no-image-retention core below is untouched and remains in force. The reversal is recorded inline in §5 of this ADR and formalized as the standalone superseding ADR-0047. **Amended 2026-07-17 (founder decision, Carl) — the Settings > Developer section SHIPS in production, always. The `MYCLICK_DEVELOPER` compile condition is no longer the gate; hiding the menu becomes a RUNTIME concern whose mechanism is deliberately NOT YET DECIDED. The finding that forced the amendment: the compile-out posture recorded below was never implemented — not once — and was read as accomplished fact in live source comments and in a PR merged the same day. See [section 5](#5-amendment-2026-07-17--the-developer-section-ships-in-production). The no-image-retention core of this ADR — no frame on disk, in any build, ever — is UNCHANGED and remains fully in force.** Records the privacy posture for the capture-quality instrumentation design ([2026-06-05-capture-quality-instrumentation-design.md](../superpowers/specs/2026-06-05-capture-quality-instrumentation-design.md)). Refs #42.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)
5. [Amendment 2026-07-17 — the Developer section ships in production](#5-amendment-2026-07-17--the-developer-section-ships-in-production)

## 1. Context

myClick's recognition quality depends on enrolment quality, and we want to score and qualify each enrolment capture. The natural way to make a quality score trustworthy to a human is to show them the image the score came from — "this is the frame that scored 0.4" — so they can calibrate their judgement and decide whether to keep or redo the capture.

But myClick keeps no photos. Privacy is the product, and the standing guarantee is that originals never touch disk: the Mode A post-shutter review already shows an in-memory frame and discards it; embeddings, not images, are the only biometric artefact ever persisted. So showing the operator a scored frame collides directly with "retain nothing."

There is a second, narrower temptation aimed at engineers: a debug build that *persists* the scored frames so we can sit down later and eyeball score-vs-image correlation. That is exactly the kind of "just for debugging" escape hatch that becomes a leak of children's faces in git history, in a TestFlight build, or in a device backup. For a children's-privacy brand that is existential, and it sits squarely against CLAUDE.md's "no embarrassing hacks" and "fail-closed" posture.

We need a way to let a human see the frame behind a score — and review and redo any pose's capture during a sitting — **without ever writing the frame to disk** and **without a debug exception** to the no-disk-retention rule.

## 2. Decision

The scored frames are **transient, in-memory-only snapshots**, retained for the duration of the enrolment **session** and never written to disk:

- During enrolment, the operator captures each pose manually. Each captured snapshot is **held in memory** so the operator can **tap any captured pose's icon to review it** and choose to **retake** it. The captures stay in memory for the whole session, not just for a single confirm screen — this is the refinement Carl approved during device testing (2026-06-06): a **broader retention window** (session, not per-accept) of the **same** no-retention-on-disk guarantee.
- The snapshots are held **in memory only**. They are **never written to disk and never written to Photos**, and **never leave the device**.
- **All retained snapshots are zeroed when the session ends.** Concretely, the in-memory frames are zeroed on every session boundary: on **explicit save**, on **auto-save when leaving enrolment**, on **starting the next person** (reset), on **leaving the screen** (stop), and on a **per-pose retake** (the replaced frame is zeroed as the new one is captured).
- The **only persisted biometric artefact remains the embedding.** The snapshots are **transient session memory**; the labelled `QualityCapture` records (pose, embedding, score, angles — *numbers*, never images) are what persist. No image is ever written to disk.
- **No image is persisted in any build configuration.** There is explicitly **no debug escape hatch** that writes frames to disk — not in Debug, not in TestFlight, not in release. The rule is uniform across build configurations.
- The **engineer-facing debug readout** (per-frame sub-signals and the set-level summary — *numbers*, never images) lives behind a **default-OFF toggle in a Settings "Developer" section that is compiled out of App Store release builds**. The **headline score and the manual capture/review/retake controls are always-on product** and ship in release; only the breakdown is build-gated.
- **Calibration that genuinely needs images alongside scores happens on the test bench**, against a corpus where photos legitimately exist (it is a controlled test corpus, not end-user children's faces captured in the field). The shared scorer lives in `RecognitionKit`, so the number the bench computes against a stored image is the identical number the live app shows on its transient frame.

In short: the operator (and, in debug, an engineer) can see "the frame that scored 0.4" for any pose at any point in the sitting, and redo it, with **zero on-disk retention and no asterisks** — the frames live in session memory and die at the session boundary.

## 3. Alternatives considered

- **Persist the scored frame in debug builds only**, to eyeball score-vs-image correlation offline. **Rejected.** A "debug-only" image of a child's face is still a child's face on disk, one TestFlight invite or device backup away from leaking, and contradicts "no embarrassing hacks, no secrets in git history" and "fail-closed." The legitimate need it serves — correlating scores against images — is fully met on the bench corpus, where images are supposed to exist.
- **Show only the number, never the frame.** Rejected: it leaves the score uncalibrated for the human. The operator cannot tell whether a 40/100 means "fix the lighting" or "the model is being harsh," so they cannot make a good keep-or-redo decision. The reviewable in-memory snapshot is what makes the score actionable, and it costs us no on-disk retention.
- **Ship the debug breakdown in release behind a hidden toggle.** Rejected: a privacy product must not ship a screen that exposes capture internals (raw pose, sharpness, the matcher's consistency view) to end users, hidden or not. Compiling the Developer section out of release is the honest posture.

## 4. Consequences

- The operator gets the calibration they need to judge a capture **and** the ability to review and redo any pose's shot during the sitting, while we keep the no-disk-retention guarantee intact and explainable in one sentence — nothing is ever written to disk; the snapshots live in session memory and are zeroed at the session boundary.
- Retention is **scoped to the enrolment session**: the captured frames stay in memory so any pose can be reviewed and retaken, and they are zeroed on every session boundary — explicit save, auto-save on leaving enrolment, starting the next person (reset), leaving the screen (stop), and per-pose retake. This is a **refinement of the original posture** (a broader retention window — session vs per-accept) of the **same** no-retention-on-disk guarantee, made with **Carl's explicit approval during device testing (2026-06-06)**. The narrower "zeroed the instant the operator accepts/retakes" lifecycle is superseded by this session-scoped one.
- The only **persisted** biometric artefact is still the embedding (inside the labelled `QualityCapture` record). The snapshots remain transient session memory; no image is persisted, in any build.
- The "no persisted-frame debug escape hatch" is a **standing constraint**, not a one-off: any future capture-debugging feature that is tempted to write a frame to disk must be redirected to the bench corpus instead. This ADR is the record to point at. The session-memory refinement does **not** loosen this — it widens *when* the in-memory frame is allowed to live, never *where* it is allowed to live (never disk, never Photos, never off-device).
- Image-vs-score calibration moves to the bench, which is the right home for it anyway — a repeatable corpus beats ad-hoc field captures, and the shared `RecognitionKit` scorer guarantees the bench and the live app agree on the number.
- Release builds are smaller and leak-proof by construction: the Developer section and the sub-signal breakdown are not in the binary at all, so there is no runtime path — hidden or otherwise — to expose capture internals to an end user.
- A build-time verification is added to the release checklist: confirm the Developer section is absent from a release configuration. **(Retired 2026-07-17 — see [section 5](#5-amendment-2026-07-17--the-developer-section-ships-in-production). This check was written but never performed, and there is now nothing to check: the Developer section ships on purpose.)**

## 5. Amendment 2026-07-17 — the Developer section ships in production

### 5.1 The decision

Carl, 2026-07-17:

> "I want all these developer settings to be available in production always. We'll find a way to hide that menu properly."

So: the Settings > Developer section **ships in production**. The `MYCLICK_DEVELOPER` compile condition is **no longer the gate** — it stops being a distribution boundary and goes back to being what it always actually was, a plain build flag. Keeping the tools in the shipped binary is what lets Carl tune a threshold, flip a toggle, or read a breakdown **on the phone that actually took the bad photo**, which is where the tuning questions genuinely arise. The 2026-06-05 posture assumed the readout was a leak; six weeks of shipping it — unintentionally, as §5.2 explains — say it is the instrument.

Hiding the menu is now a **runtime** concern. **The mechanism is deliberately not decided here.** We are recording the reversal, not inventing a replacement gate — picking one on the way past would be exactly the kind of stated-intention-treated-as-done that §5.2 is about. What exists **today**, and what the decision therefore ratifies as the interim state rather than as a considered answer, is a triple-tap on the Build row that reveals the tools and re-collapses on every reopen of Settings (`SettingsView.swift`). Whether that is enough, and what "properly" means, is open and owed.

### 5.2 The finding: the posture was never implemented

**This is the part worth reading.** ADR-0004 §2 said the Developer section is "compiled out of App Store release builds." **That never happened. Not once.** It was true on paper from the day it was written and false in the binary from the same day.

- **The flag is ON in the shipped configuration.** `ios/project.yml` sets `SWIFT_ACTIVE_COMPILATION_CONDITIONS: "MYCLICK_DEVELOPER"` for the **Release** config — and Release is what TestFlight ships. There is no separate App Store configuration that omits it; the file has only Debug and Release (plus, on `staging`, a Staging config that also carries the flag). The project file even says so out loud, two lines up: the flag "is set for BOTH current configs."
- **The intention was filed as future work and read as history.** The comment immediately above that setting is marked **`FUTURE:`** — "the public App Store configuration MUST OMIT MYCLICK_DEVELOPER so the readout and the Developer section are compiled out of a shipped release (privacy posture, ADR-0004)." A `FUTURE:` note is a promise to build something. This one cited the ADR as its authority, and the ADR then cited the posture as settled. Nobody built the thing in between.
- **The unbuilt promise was then treated as accomplished fact at least three times**, in comments and process artefacts that are live today and false:
  1. **The match-threshold comments** in `ios/MyClick/Review/AppSettings.swift`, which say of the dev seed "it is compiled out of release via MYCLICK_DEVELOPER", of the override property "PRODUCTION NEVER READS THIS — the whole property is compiled out of release via MYCLICK_DEVELOPER", and of `effectiveMatchThreshold` "in release builds this symbol does not exist and call sites fall back to the `Matcher.defaultThreshold` constant directly." All three are false. The symbol exists in release, production does read it, and no call site falls back.
  2. **The `minFaceRatioInTile` comment** in the same file: "PRODUCTION NEVER READS THIS — the whole property is compiled out of release via MYCLICK_DEVELOPER, so the public build always uses the constant." Also false, identically.
  3. **A pull request merged the same day as this amendment** ([#838](https://github.com/carlheinmostert/myClick/pull/838)), which cleared the Help-contract impact check on one domain with the exemption "its two changes are both inside `#if MYCLICK_DEVELOPER` … which is compiled out of the App Store build (ADR-0004) and sits behind a triple-tap reveal. No shipped behaviour changed." The new Settings > Developer > Feel group **is** in the App Store build, so shipped behaviour **did** change, and the exemption rests on a false premise. The Help contract was skipped on the strength of a promise nobody kept.

  Two more, found while verifying the three: the `matchThresholdOverride` comment carries its own "PRODUCTION NEVER READS THIS", and the Developer section's on-screen footer tells the user "**Internal builds only.**" — a false sentence we ship to end users.

The pattern is the lesson, and it is bigger than this ADR: **a `FUTURE:` comment that names an ADR will be read as that ADR's guarantee.** Each author was reasonable — they read the flag's stated purpose and believed it. The doc described a world nobody built, and then a run of downstream comments and one merged PR relied on the description instead of the world. That is how a privacy claim becomes decorative without anyone deciding to weaken it. The honest posture is the one Carl just took: ship it deliberately and hide it for real, rather than keep a compile flag that documents a boundary it does not enforce.

### 5.3 The trap this decision removes

Here is the strongest argument in this record, and the reason the amendment is a **safety** improvement rather than a concession.

Because the flag is on in Release, shipped builds read the developer **match-threshold slider**, which seeds at **0.50** — *not* the "official" constant `Matcher.defaultThreshold`, which is **0.40**. And 0.40 is **known bad**: in the IMG_3260 incident a stranger's child scored cosine **0.456**, cleared the 0.40 cut, and was **wrongly kept as recognised** — a stranger's child left unobscured in a photo, the exact failure this product exists to prevent. The 0.50 seed is a fail-closed stopgap raised in response, and it is honestly labelled in the source as a stopgap, not a calibrated number.

Follow that through. **The unimplemented posture was accidentally protecting users.** The compile flag nobody wired up is the only reason shipped recognition runs at the stricter 0.50 instead of the number we know lets strangers through.

Which means the obvious tidy-up was a live trap. Anyone who "fixed" ADR-0004 by making the doc true — stripping `MYCLICK_DEVELOPER` from Release, exactly as the `FUTURE:` comment instructs and exactly as a diligent reader of §2 would do — would have **silently dropped shipped recognition to the known-bad 0.40 and started showing strangers' children**. No test would have failed. No reviewer would have blinked; they would have been *closing* a privacy gap, with an ADR to cite. The comments would still have read "PRODUCTION NEVER READS THIS", and they would finally have been true — which is what makes it so dangerous. **Carl's decision defuses it.** The trap needed dismantling either way; the amendment is what makes that safe to do deliberately instead of discovering it in the field.

The 0.40 constant still needs a principled, measured replacement. That is a separate, owed task, and it is now unblocked rather than urgent: nothing is one careless diff away from the bad number.

### 5.4 What does NOT change

**The no-image-retention core of this ADR is untouched and remains in force.** This amendment reverses exactly one limb — where the *engineer-facing numeric readout* may be distributed. It says nothing about images, and nothing about it loosens any of the following:

- Scored frames are still **transient, in-memory-only** snapshots, zeroed at every session boundary.
- **No image is persisted in any build configuration.** There is still **no debug escape hatch** that writes a frame to disk — not in Debug, not in TestFlight, not in release. §4's "standing constraint" against a persisted-frame debug hatch stands, and this amendment strengthens the case for it: the flag was never a wall, so any future posture that leans on "it's only in dev builds" is leaning on nothing.
- The only persisted biometric artefact is still the **embedding**.
- Image-vs-score calibration still belongs on the **bench corpus**.

Note the asymmetry that makes this consistent: the readout is **numbers** — thresholds, sharpness, pose angles. Shipping numbers to a user who triple-taps a build stamp is a product-surface question. Writing a child's face to disk is a privacy question. ADR-0004 bundled the two, and §2's third alternative ("ship the debug breakdown in release behind a hidden toggle" — rejected as dishonest) is the piece that is now reversed: a hidden toggle in a shipped build is precisely what we have had all along, and it is what we now choose on purpose. The rejection reasoning was sound about images and overreached to numbers.

### 5.5 What is owed

Recorded, not resolved:

- **Correct the false comments.** The `AppSettings.swift` claims in §5.2 and the "Internal builds only." footer are wrong today and must track the code — the code wins, the comment is the finding. Owned by a separate change; not touched here.
- **Decide the runtime hiding mechanism.** Carl's "properly" is unspecified. The current triple-tap-plus-recollapse is the de-facto interim, not a decision. This ADR is the record to point at when it is made.
- **Re-examine PR [#838](https://github.com/carlheinmostert/myClick/pull/838)'s Help exemption**, which was granted on the false premise. Under this amendment the Feel group is a shipped surface, so the Help contract question it waved through is live again.
- **The measured 0.40 replacement**, per §5.3 — the pre-existing task, now safe to schedule rather than a landmine.
