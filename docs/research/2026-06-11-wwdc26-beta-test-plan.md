# WWDC26 beta-cycle test plan (iOS 27)

## Table of Contents

1. [Why this plan](#why-this-plan)
2. [Timeline anchors](#timeline-anchors)
3. [Ground rules](#ground-rules)
4. [Workstreams](#workstreams)
   - [W1 — Camera launch and capture-delivery semantics](#w1--camera-launch-and-capture-delivery-semantics)
   - [W2 — Core AI next-embedder prototype + sidecar re-embed rehearsal](#w2--core-ai-next-embedder-prototype--sidecar-re-embed-rehearsal)
   - [W3 — Tap-to-segment quality pass](#w3--tap-to-segment-quality-pass)
   - [W4 — Flow B disk-posture audit on iOS 27](#w4--flow-b-disk-posture-audit-on-ios-27)
   - [W5 — Xcode 27 / Liquid Glass UI audit](#w5--xcode-27--liquid-glass-ui-audit)
   - [W6 — Child-safety and age APIs design note](#w6--child-safety-and-age-apis-design-note)
5. [Phases](#phases)
6. [Decision points for Carl](#decision-points-for-carl)
7. [What we deliberately ignore](#what-we-deliberately-ignore)
8. [Sources](#sources)

---

## Why this plan

Companion to [WWDC 2026 — impact on myClick's face pipeline](2026-06-11-wwdc26-face-ml-impact.md) (researched 2026-06-11). That document settled *what changed*; this one turns its verdicts into testable workstreams across the iOS 27 beta cycle, so that by GM we have evidence — not reading — behind three decisions: whether Core AI is the runtime for our next embedder, whether iOS 27's new capture machinery changes our on-disk privacy posture, and which already-shipped camera APIs we adopt for v1.

Each workstream is a thin spike with a written exit artefact. Nothing here blocks v1 feature work; everything is independently parkable as an issue for the sweep.

## Timeline anchors

- **Beta 1:** out now (2026-06-08, keynote day). Xcode 27 beta + iOS 27 simulators available.
- **Developer betas:** roughly every 2 weeks. APIs typically stop churning around beta 3–4 (mid-August).
- **Public beta:** expected ~mid-July (Apple's usual cadence).
- **GM / public release:** September 2026.
- **myClick context:** app is in active development (enrolment wave, Light Table); Carl is 50/50 with homefit, so spikes are sized in days, not weeks.

## Ground rules

- **CI stays on stable Xcode.** The self-hosted runner (chm-mac-mini) is not touched until the GM toolchain decision. No beta macOS on the CI machine, ever.
- **Xcode 27 beta installs side-by-side** (`Xcode-beta.app`) on the dev Mac. Stable toolchain remains the default for all staging work.
- **Beta spikes live on `spike/` branches in their own worktrees** and are never merged to staging while they require a beta SDK (the hard CI gate would fail them anyway). Findings merge as docs; code merges only once buildable on stable.
- **Protocol spec first.** Anything W4 discovers that changes the data-flow contract updates `PROTOCOL.md` §8 / ADR-0005 *before* any adopting feature lands, and ships *with* that feature.
- **Device installs need per-session permission.** Beta OS installs on any phone are a named decision (see [Decision points](#decision-points-for-carl)), never a side effect.
- **Bench runs happen in bench sessions.** W2/W3 bench work follows the existing workbench discipline (fresh run on server start, threshold sweep in bench CI); items blocked on a bench run get the `requires-bench-test` label.

## Workstreams

### W1 — Camera launch and capture-delivery semantics

**Beta needed: no.** This is the surprise of the research: the highest-value camera items (Deferred Start, responsive capture, `photoProcessingTimeRange`) are iOS 26-era APIs given a best-practices treatment at WWDC26. We can spike on the current stable toolchain immediately.

Why it matters: myClick's premise is "the camera parents reach for in public". Time-to-first-preview-frame is the habit-forming metric, and Apple's own numbers suggest ~2x faster launch from Deferred Start alone.

Steps:
1. Verify the exact availability floor of `automaticallyRunsDeferredStart` / `isDeferredStartEnabled` in the SDK docs (session summaries tagged versions inconsistently).
2. Spike both into the capture pipeline behind a flag; measure time-to-first-preview before/after on device (signpost instrumentation, cold + warm launches).
3. Write a one-page note on **deferred/proxy photo delivery semantics**: on iPhone 16/17 with iOS 27's `fastCapturePrioritization`, the final photo arrives later via deferred processing. Our obscure-then-write flow must be built against that delivery model — including confirming what intermediate (proxy) data exists and where (overlaps W4).

**Exit:** measured launch numbers + the delivery-semantics note + a go/park recommendation for adopting in v1.

### W2 — Core AI next-embedder prototype + sidecar re-embed rehearsal

**Beta needed: yes** (Xcode 27 + iOS 27 simulator; a beta device later for Neural Engine latency).

Framing matters here: this is **not** a port of the current MobileFaceNet. Our production model came from TFLite, `coreai-torch` converts from PyTorch only, and embeddings from different model builds don't compare anyway. The research verdict was that Core AI is the runtime for the *next* embedder — so the spike prototypes exactly that, and in doing so rehearses the upgrade path that ADR-0007's encrypted crop sidecars exist for.

Steps:
1. Bring up `coreai-torch` on the dev Mac; pick a candidate modern PyTorch face embedder; convert to `.aimodel`.
2. Add a matcher-backend toggle to RecognitionKit/the bench so CoreML-MobileFaceNet and the Core AI candidate run the same batch.
3. Bench A/B on the existing fixtures: per-identity separation, threshold sweep (today's 0.40 is model-specific and will not carry over), failure-case gallery.
4. **Sidecar re-embed rehearsal:** regenerate roster embeddings from the encrypted aligned crops with the new model, rebuild the roster, re-run the batch. This proves the ADR-0007 "local re-embedding on model upgrade" path end-to-end — no re-enrolment, no raw frames.
5. On a beta device only: ANE latency + memory per face (simulator numbers are CPU/GPU and not representative).

**Exit:** bench report (A/B + threshold sweep) + a working sidecar re-embed dry run + a go/no-go recommendation on Core AI as the next-embedder runtime. Note: Core ML is not deprecated and the current model is safe on iOS 27 — this workstream has no v1 deadline pressure; it sets the post-v1 roadmap.

### W3 — Tap-to-segment quality pass

**Beta needed: yes** (iOS 27 simulator is fine — still-image Vision requests run on sim, and the input is bench fixtures, not live camera).

`GenerateIterativeSegmentationRequest` is the one genuinely new Vision tool: a seedable single-subject mask. We can seed it with a face/torso bounding box (no user tap), which makes it a candidate quality pass for subject-only obscuring on stills/review, with iOS 17's `VNGeneratePersonInstanceMaskRequest` remaining the live-preview tool.

Steps:
1. Run both mask generators over bench fixtures with crowded backgrounds; build a side-by-side mask gallery.
2. Measure latency per frame on sim and (later) device — confirm it is review-pass material, not per-frame material.
3. Test the model-asset download path **offline**: what `assetStatus` reports with no network, and what our fail-closed behaviour must be (no asset = no subject-only mode, never a silent degrade).

**Exit:** mask-quality gallery + a confirm/reject of the research hypothesis (instance-mask live, tap-to-segment as the 27+ quality pass) for the subject-only slice.

### W4 — Flow B disk-posture audit on iOS 27

**Beta needed: yes, on a physical device** (the app fatal-errors on sim — no camera — and disk behaviour of OS capture pipelines is exactly what we're auditing).

iOS 27 adds `AVProVideoStorage` (system pre-allocates and manages storage for high-data-rate video) and extends deferred photo processing (`fastCapturePrioritization` routes rapid captures through it on iPhone 16/17). Every place the OS writes capture data on our behalf is Flow B territory under ADR-0005, where our guarantee is encrypted scratch + journal + crypto-shred — never a recoverable cleartext original.

Steps:
1. Instrument the app container, temp directories, and any system-handed URLs during: ProRes capture with `AVProVideoStorage`, deferred-processing photo capture, the new cinematic stabilisation modes, and a Live Photo (the existing Flow B baseline).
2. For each OS-owned artefact: record path, file-protection class, lifetime, and which party deletes it.
3. Map the inventory onto ADR-0005's Flow A / Flow B classification. Draft the `PROTOCOL.md` §8 delta if anything new appears; "no change needed" is a valid and useful verdict.

**Exit:** a written file inventory + an ADR-0005/§8 verdict. Run this twice: once on an early beta, once after beta 4 (behaviour can change mid-cycle).

### W5 — Xcode 27 / Liquid Glass UI audit

**Beta needed: yes** (Xcode 27 beta, iOS 27 simulator). Low priority; one pass in August.

Once the app is recompiled with Xcode 27, the opt-out from the Liquid Glass design is removed. We will move toolchains eventually (Xcode 27 is also Apple-silicon-only — fine for us), so the audit is about *when*, not *if*.

Steps:
1. Build the app with Xcode 27 beta in a spike worktree (run `xcodegen generate` first — the project file is generated and a stale one will miss newer sources).
2. Drive the main screens on the iOS 27 simulator using the existing sim-repro recipe (camera assert guarded, pocket seeded) and screenshot every screen.
3. List visual breakages and an estimate for fixes.

**Exit:** screenshot audit + a toolchain-migration checklist, feeding the GM toolchain decision.

### W6 — Child-safety and age APIs design note

**Beta needed: mostly no** (desk research + sandbox accounts; nothing here is pipeline code).

iOS 27 makes child accounts mandatory under 13 and ships a major parental-controls overhaul, weeks ahead of UK/US regulatory deadlines. Two APIs are worth a design pass: **Declared Age Range** (age *category* with guardian consent, no birthday collected — our data-minimisation posture in API form) and **PermissionKit** (routing a child's requests through a parent — structurally the same shape as our two-sided `can_capture` grant).

Steps:
1. Desk research: entitlements, data flows, availability floors, what App Review expects of child-adjacent apps in the iOS 27 era.
2. Sandbox spike with Family Sharing test accounts: what a child account actually surfaces to a third-party app, and whether Click membership for minors can or should interact with it.
3. Write the design note: implications for school-Click onboarding and consent copy; whether anything touches the protocol (expected: no); the marketing angle for the school pitch (Cat-relevant — Apple just made child safety the platform's headline).

**Exit:** short design note + copy implications; explicit flag if any protocol surface is touched.

## Phases

```mermaid
gantt
    title iOS 27 beta cycle — investigation phases (2026)
    dateFormat YYYY-MM-DD
    axisFormat %b %d
    section Toolchain
    Xcode 27 beta + sims side-by-side     :2026-06-15, 5d
    CI and dev move to Xcode 27 (at GM)   :2026-09-15, 14d
    section W1 Camera launch (no beta)
    Deferred Start spike + delivery note  :2026-06-15, 14d
    section W2 Core AI embedder
    coreai-torch bring-up + conversion    :2026-06-22, 14d
    Bench A/B on simulator                :2026-07-06, 14d
    ANE latency on beta device            :2026-07-20, 14d
    Sidecar re-embed rehearsal            :2026-08-03, 14d
    section W3 Tap-to-segment
    Mask quality compare (sim)            :2026-07-06, 14d
    section W4 Flow B audit (device)
    Disk instrumentation pass 1           :2026-07-20, 14d
    Re-check on beta 4+ and verdict       :2026-08-17, 10d
    section W5 Liquid Glass
    Xcode 27 build + UI audit             :2026-08-17, 14d
    section W6 Child-safety APIs
    Desk research + design note           :2026-06-15, 21d
```

In words:

- **Phase 0 — now to late June (stable toolchain):** W1 spike, W6 desk research, install Xcode 27 beta + simulators. No beta hardware involved.
- **Phase 1 — late June to mid-July (betas 1–2, simulator):** W2 conversion bring-up and first bench A/B; W3 mask comparison.
- **Phase 2 — mid-July to mid-August (public beta, device):** the beta-hardware decision executes; W2 ANE latency; W4 first instrumentation pass.
- **Phase 3 — mid-August to September (betas 4+, APIs stable):** W4 re-check + verdict, W5 audit, consolidate findings, draft any ADR/PROTOCOL amendments, make the go/no-go calls.
- **Phase 4 — September (GM):** adopt W1 wins into staging; lock the Core AI roadmap position; move toolchain to Xcode 27 with the W5 checklist.

## Decision points for Carl

1. **Beta hardware.** Options: (a) a spare iPhone (needs iPhone 11+ to run iOS 27; iPhone 12+ for Neural-Engine-representative matcher numbers), (b) public beta on iPhone CHM around mid-July (accepting daily-driver risk), (c) simulator-only until GM (kills W4 and W2's latency numbers). Recommendation: (a) if a spare exists, else (b) in July.
2. **W2 scope.** Recommendation: prototype the *next* embedder on Core AI (as written above). The alternative — a parity port of the current MobileFaceNet — is not meaningfully possible from TFLite weights and answers a less useful question.
3. **Toolchain timing.** Recommendation: move dev + CI to Xcode 27 at GM (September), with the W5 audit done beforehand so Liquid Glass holds no surprises.

## What we deliberately ignore

Siri AI / Gemini-in-Private-Cloud-Compute, Apple Intelligence app features, Foundation Models' multimodal additions (an LLM describing images is unusable for biometric matching and we want *less* scene understanding, not more), visionOS/watchOS, and the App Store partner-subscription changes. One standing flag outside any workstream: before launch, confirm myClick surfaces nothing to system-level intelligence (no Spotlight/Siri donations; review what the new cross-app context can observe).

## Sources

Findings underpinning this plan are cited in [the WWDC26 research doc](2026-06-11-wwdc26-face-ml-impact.md). Key sessions: [Meet Core AI (324)](https://developer.apple.com/videos/play/wwdc2026/324/), [Build a responsive camera app that launches quickly (303)](https://developer.apple.com/videos/play/wwdc2026/303/), [Implement high resolution photo capture (304)](https://developer.apple.com/videos/play/wwdc2026/304/), [What's new in image understanding (237)](https://developer.apple.com/videos/play/wwdc2026/237/), [Platforms State of the Union (102)](https://developer.apple.com/videos/play/wwdc2026/102/).
