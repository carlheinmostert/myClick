# ADR 0047 — The Settings > Developer section ships in production, always

*Status: Accepted (2026-07-17; founder decision, Carl). **Supersedes in part [ADR-0004](0004-transient-in-memory-capture-quality-snapshot.md):** it reverses exactly one clause of that ADR — the posture that the engineer-facing Developer/debug section must be **compiled out of shipped releases** behind the `MYCLICK_DEVELOPER` flag (ADR-0004 §2, and its §3 third alternative "ship the debug breakdown in release behind a hidden toggle", which ADR-0004 explicitly considered and rejected). That is exactly the option this ADR now chooses on purpose. The **no-image-retention core of ADR-0004** — no captured frame ever written to disk, in any build, ever — is **untouched and remains fully in force**; nothing here loosens it. The reversal was first recorded inline in ADR-0004 §5 the same day; this ADR is the standalone superseding record per the repo's superseding convention, because the reversal has its own subject matter, is a genuine reversal of a previously-rejected option, and the image-retention core must stay unambiguously separate and in force. A carve-out remains: the developer **account switcher** stays compiled out. Owes the false-comment corrections and the runtime hiding-mechanism decision listed in §5. Refs #42; relates to ADR-0004, ADR-0024, ADR-0045.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [What this reverses in ADR-0004, and what it does not](#3-what-this-reverses-in-adr-0004-and-what-it-does-not)
4. [The trap this decision removes](#4-the-trap-this-decision-removes)
5. [Consequences and what is owed](#5-consequences-and-what-is-owed)
6. [Relates to](#6-relates-to)

## 1. Context

myClick has a **Settings > Developer** section: the engineer-facing readouts and tuning controls — the per-frame recognition sub-signals, the set-level quality breakdown, the match-threshold slider, feel/animation toggles, and similar dials. [ADR-0004](0004-transient-in-memory-capture-quality-snapshot.md) set the posture for it in one plain clause: the Developer section is **compiled out of App Store release builds**, gated by the `MYCLICK_DEVELOPER` compile condition, so a shipped binary has no runtime path — hidden or otherwise — to expose capture internals to an end user. ADR-0004 §3 went further and explicitly **rejected** the alternative of shipping the debug breakdown in release behind a hidden toggle, calling compile-out "the honest posture".

Two things then happened that this ADR has to reckon with.

**First, the posture was never actually built.** Not once. `ios/project.yml` sets `SWIFT_ACTIVE_COMPILATION_CONDITIONS: "MYCLICK_DEVELOPER"` for the **Release** configuration — and Release is the configuration TestFlight ships. There is no separate App-Store configuration that omits the flag; the project file carries only Debug and Release (plus, on `staging`, a Staging config that also sets it). The comment directly above that setting is marked **`FUTURE:`** — a promise that the public App Store configuration *must* omit the flag so the section is compiled out "(privacy posture, ADR-0004)". A `FUTURE:` note is work not yet done. ADR-0004 described a world; nobody built it; the flag has been ON in every shipped build from the day the ADR was written. The privacy posture was an **intention, never an implemented boundary.**

**Second, the unbuilt intention was read as accomplished fact — roughly twenty-nine times** in live source comments and once in a merged PR's Help-contract exemption. Comments in `ios/MyClick/Review/AppSettings.swift` state "compiled out of release via MYCLICK_DEVELOPER" and "PRODUCTION NEVER READS THIS", the Developer section's on-screen footer tells the user "Internal builds only.", and PR #838 (merged the same day as this decision) waved through a Help-contract check on the premise that its changes "compiled out of the App Store build (ADR-0004)". Every one of those statements is false in the shipped binary. Each author was reasonable: they read the flag's stated purpose, saw an ADR cited, and believed it. That is the lesson worth keeping — **a `FUTURE:` comment that names an ADR gets read as that ADR's guarantee**, and a privacy claim quietly becomes decorative without anyone deciding to weaken it.

Carl's decision, 2026-07-17:

> "I want all these developer settings to be available in production always. We'll find a way to hide that menu properly."

Six weeks of (unintentionally) shipping the readout are the argument for keeping it: the tuning questions genuinely arise **on the phone that took the bad photo**, and that is exactly where the dials need to be. The honest move is to ship it deliberately and hide it for real — not to keep a compile flag that documents a boundary it does not enforce.

## 2. Decision

**The Settings > Developer section ships in production. Always.**

- The `MYCLICK_DEVELOPER` compile condition **stops being the distribution gate.** It goes back to being what it always actually was — a plain build flag — rather than a privacy boundary between "internal" and "shipped".
- **Hiding the menu becomes a runtime concern, and the mechanism is deliberately NOT decided here.** This ADR records the reversal; it does not invent a replacement gate. Choosing one in passing would repeat the very mistake §1 is about — a stated intention treated as done.
- The **interim mechanism, recorded as the de-facto state rather than as the considered answer**, is what already exists and already ships: a **triple-tap on the Build row** in `SettingsView.swift` reveals the tools and re-collapses on every reopen of Settings. Whether that is "properly" hidden, and what "properly" means, is open and owed (§5).
- This is an honest trade, stated plainly: a debug surface that a determined user can reveal in a production build is a real cost, accepted deliberately, in exchange for being able to diagnose and tune recognition on the exact device that misbehaved. The asymmetry that makes it acceptable: the Developer section shows **numbers** — thresholds, sharpness, pose angles — never images. Shipping numbers to a user who triple-taps a build stamp is a product-surface question; writing a child's face to disk is a privacy question, and that wall does not move (§3).

**Carve-out — the account switcher stays compiled out.** The developer **account switcher** (which changes authentication and deep-link behaviour) is **not** covered by this decision. It remains behind `MYCLICK_DEVELOPER` / out of shipped builds. "The Developer section ships" means the readouts and tuning dials, not every developer affordance. Read this ADR as "the numeric readout and tuning controls ship", not "everything under the dev flag ships".

## 3. What this reverses in ADR-0004, and what it does not

**Reversed (one clause only):** ADR-0004 §2's requirement that the Developer section be compiled out of App Store releases, and the §3 rejection of "ship the debug breakdown in release behind a hidden toggle". A hidden toggle in a shipped build is precisely what we have had all along; it is now the deliberate posture. ADR-0004's rejection reasoning was sound about *images* and overreached to *numbers* — it bundled a privacy question (images on disk) with a product-surface question (numbers behind a reveal), and only the latter is reversed.

**Unchanged, and restated so it cannot be read as loosened — the no-image-retention core of ADR-0004 stands in full:**

- Scored frames remain **transient, in-memory-only** snapshots, zeroed at every enrolment-session boundary.
- **No image is persisted in any build configuration.** There is still **no debug escape hatch** that writes a frame to disk — not in Debug, not in TestFlight, not in release. ADR-0004 §4's standing constraint against a persisted-frame debug hatch holds, and this decision *strengthens* the case for it: the flag was never a wall, so any future posture leaning on "it's only in dev builds" is leaning on nothing.
- The only persisted biometric artefact is still the **embedding**.
- Image-vs-score calibration still belongs on the **bench corpus**, where images legitimately exist.

Where ADR-0004's original text (its §2 compile-out clause and §3 rejection) contradicts this decision, **this ADR governs for that one clause**; everywhere else ADR-0004 remains authoritative and in force.

## 4. The trap this decision removes

This is the strongest line in the record, and the reason the decision is a **safety improvement**, not a concession.

Because `MYCLICK_DEVELOPER` is ON in Release, shipped builds read the developer **match-threshold slider**, which seeds strict — *not* the "official" constant `Matcher.defaultThreshold`, which is **0.40**. And **0.40 is known bad**: in the IMG_3260 incident a stranger's child scored cosine **0.456**, cleared the 0.40 cut, and was **wrongly kept as recognised** — a stranger's child left unobscured, the exact failure this product exists to prevent.

Follow that through. **The unimplemented posture was accidentally protecting users.** The compile flag nobody wired up is the only reason shipped recognition runs stricter than the number we *know* lets strangers through.

Which makes the obvious tidy-up a live trap. Anyone who "fixed" ADR-0004 by making the doc true — stripping `MYCLICK_DEVELOPER` from Release, exactly as the `FUTURE:` comment instructs and exactly as a diligent reader of §2 would do — would have **silently dropped shipped recognition to the known-bad 0.40 and started showing strangers' children.** No test would have failed. No reviewer would have blinked; they would have believed they were *closing* a privacy gap, with an ADR to cite, and the "PRODUCTION NEVER READS THIS" comments would finally have been true — which is what makes it so dangerous.

**Making the menu always-ship removes that cliff.** The stricter operating point is now a shipped, readable, deliberately-present control rather than an accident one careless diff away from the bad number. Separately, Carl is in the process of making **0.47** the single operating point for recognition (in progress; this ADR does not depend on it having landed). The principled, measured replacement of the 0.40 constant remains an owed task — now *unblocked and safe to schedule* rather than a landmine.

## 5. Consequences and what is owed

- The Developer tools are diagnosable **on the device that produced the symptom**, which is where recognition-tuning questions actually arise. That is the whole point of the reversal.
- The honest cost is on the record: a shipped build has a reveal-able debug surface. It exposes **numbers, never images**, and the account switcher stays out (§2). The mitigation ("hide it properly") is owed, not delivered.
- ADR-0004's release-checklist item "confirm the Developer section is absent from a release configuration" is **retired** — there is nothing to check; the section ships on purpose.

Recorded, not resolved:

- **Correct the false comments.** The `AppSettings.swift` "PRODUCTION NEVER READS THIS" / "compiled out of release" claims and the "Internal builds only." footer are wrong today and must track the code — the code wins, the comment is the finding. Owned by a separate change; not touched here.
- **Decide the runtime hiding mechanism.** "Properly" is unspecified. The triple-tap-plus-recollapse reveal is the de-facto interim, not a decision. This ADR is the record to point at when it is made.
- **Re-examine PR #838's Help-contract exemption**, granted on the false "compiled out of the App Store build" premise. Under this decision the shipped Feel group is a real surface, so the Help-contract question it waved through is live again.
- **The measured 0.40 → 0.47 replacement** (§4) — the pre-existing task, now safe to schedule rather than a landmine.

## 6. Relates to

- [ADR-0004 — Transient in-memory capture-quality snapshot](0004-transient-in-memory-capture-quality-snapshot.md) — superseded in part by this ADR (its compile-out clause only; the no-image-retention core stands).
- [ADR-0024 — Recognition crypto fix in place, not redesign](0024-recognition-crypto-fix-in-place-not-redesign.md) — same recognition-quality lineage.
- [ADR-0045 — Biometric identity validation on-device](0045-biometric-identity-validation-on-device.md) — the 0.40 recognition threshold this ADR references as the owed, bench-gated replacement.
