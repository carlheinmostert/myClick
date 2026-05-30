# myClick — Implementation Plan & Progress Tracker

Living, cross-session tracker — the **canonical source of truth** for build progress. (The in-session task list is ephemeral working memory and only mirrors the active slice; this file wins.) Checkboxes track completion. Each slice's detail is expanded as we reach it. This file doubles as the fresh-session handover anchor: open it, see what's ticked, take the next unticked task.

## Constraints (from the 2026-05-28 pivot — engineering decoupled from the cofounder gate)

- **App naming (2026-05-28 decision):** the iOS app *is* the first step of the final product, so it is named **MyClick** (repo `myclick-ios`, module `MyClick`, bundle id `camera.myclick.ios`). This supersedes the earlier "name-agnostic / abstract the names" stance. The bundle id mirrors the registered `myclick.camera` domain and is trivially changeable if trademark clearance forces a rename (no App Store record exists yet).
- **Brand assets TBD** (accent, display font, icon) — build on system defaults + one themeable accent; UX spec already uses placeholders.
- **Solo capacity** (Carl is 50/50 with homefit) — ruthless phasing; thin slices, never all of v1 at once.
- **Legal gates launch, not building** — DPIA / Information-Regulator registration block shipping, not dev. Test only on Carl's own face + consenting adults; no real third-party children until the legal stack is in place.

## Build sequence (risk-first)

Dependency tags reference the subsystem map in the brainstorming session (A backend, B crypto core, C enrolment, D Mode A camera, E Clicks/group-key, F premises, G Mode B, H billing).

- [x] **Slice 1 — Local recognition spike — CORE VALIDATED ON DEVICE (2026-05-29)** — on Carl's iPhone 17 Pro: guided enrolment of his own face, then the live viewfinder keeps him sharp and blurs un-enrolled faces. Held-still (the real photo-taking case) is solid; brief blur only on extreme/edge poses (that's fail-closed doing its job — the safe direction). The #1 technical kill-risk (recognition reliability + obscuring + real-time feel) is **retired**. Remaining device checks are blocked on a second person being present: simultaneous enrolled-sharp + stranger-blur, rear-camera pose-direction signs, and shutter→saved-photo correctness. Build 7 on `myclick-ios` main (private GitHub backup).
- [ ] **Slice 1.5 — Rigorous capture pipeline + review screen (ACTIVE)** — async, recall-maximising shutter processing (tiling, over-detect bias, rotation/burst union, person-segmentation head fallback, dual face detectors) + post-shutter human review before saving to Photos. Spec: [docs/superpowers/specs/2026-05-29-rigorous-capture-pipeline-design.md](superpowers/specs/2026-05-29-rigorous-capture-pipeline-design.md). Subsystem D (capture quality). Build steps:
  - [x] A — Async capture queue + CaptureProcessor + tiling + over-detect bias (Vision only) — **device-validated through build 10, 2026-05-29.** Tiled detection (3x3 + overlap), `minFaceRatioInTile` gate; FaceDetector rev3->rev2 Neural-Engine fallback (device keeps rev3 pose). Shutter is async with a "Preparing N" indicator; camera stays responsive; ~200ms/photo (a live ms readout is shown in the build corner). Device-driven fixes folded in: **build 9** = per-capture completions keyed by photo uniqueID (fixed rapid-fire cross-contamination that wrongly blurred the enrolled face) + serial capture pipeline + os_log timing; **build 10** = containment-aware NMS (IoMin) so a sub-region of a face (a tile that found just the eyes/glasses) is no longer judged as a separate stranger and blurred. Clean run confirmed by Carl.
  - [x] B — Post-shutter review screen (human backstop) — **BUILT + animation-tuned through build 32 (2026-05-30)**; design was complete 2026-05-29 ([spec](superpowers/specs/2026-05-29-review-screen-design.md)), built via a visual-companion workshop. Flow B (private tray -> batch review; nothing reaches Photos unreviewed); swipe map left=save / up=discard / down=skip / right=undo; tap-a-face to fix; dramatic pixel-shatter discard, protect-pulse save, quiet skip; **both** next-card advance styles (Deck default + Expose) behind a `CardAdvanceStyle` toggle (evaluation toggle now, graduates to a user setting only if both are loved). Privacy: tray holds the in-memory original for tap-to-reveal, never to disk, zeroed on save/discard. **Plan written 2026-05-29** ([plan](superpowers/plans/2026-05-29-review-screen.md)) — 10 tasks in 3 phases; see the detail section below.
  - [x] C — Rotation passes (+/-30) — **built + simulator-verified 2026-05-30 (build 26)**. Burst/temporal union is scaffolded but GATED OFF (`temporalUnionEnabled=false`): the live-preview vs full-res-still aspect/crop isn't provably equal without a device. Flip ON after verifying the live<->still mapping on device.
  - [x] D — Person head fallback — **built + verified 2026-05-30 (build 27)**. `HumanBodyDetector` (VNDetectHumanRectangles) + `HeadFallback`: a body with no confirmed face gets its head region blurred (fail-closed, blur-only, clamped to image bounds).
  - [~] E — Second detector (dual engine) — **SEAM built 2026-05-30 (build 28)**: `FaceDetecting` protocol + optional `secondaryDetectors` union in `CaptureProcessor`, defaulting empty (byte-for-byte Vision-only). **DECISION PENDING (Carl): pick + convert the model** (YuNet lead) — no model was downloaded autonomously.
  - [x] F — Manual face capture in review — **built 2026-05-30 (builds 30-31)**. Tap a missed face -> reverse-detect (crop-detect -> head segmentation -> moveable/resizable ellipse, fail-closed); pinch-zoom + pan for precision. Spec: [docs/superpowers/specs/2026-05-29-review-manual-face-capture-design.md](superpowers/specs/2026-05-29-review-manual-face-capture-design.md). Known limit: the scrubber has no scroll, so trays longer than ~6 thumbs clip on a phone (device-tune).

  **Overnight wave status (2026-05-30):** builds 22-32 on `myclick-ios` `main`, all green (110 app + 32 RecognitionKit tests), **nothing installed** (awaiting Carl's device pass). Review-screen animations (22-25) + capture recall C/D + manual capture F all built; E is a seam (model pending). A three-part code review (pipeline / review-logic / review-UI) was run and **all real findings were fixed in build 32** (full per-card transform reset, gesture/exit/undo guards, surfaced save-failures, clamped head boxes). Decisions waiting on Carl: (1) flip the temporal-union flag after a device aspect-check; (2) pick the 2nd-detector model; (3) the scrubber long-tray limit. Next: install build 32 + the on-device recall validation (needs a 2nd person present).
- [ ] Slice 2 — Backend foundation (Supabase schema + SECURITY DEFINER RPCs + RLS deny-all + email magic-link auth) [A]  *(provisional order)*
- [ ] Slice 3 — Crypto core (Secure Enclave keys, vault key, iCloud Keychain escrow, protocol storage-port adapter) [B]  *(provisional)*
- [ ] Slice 4 — Clicks + membership + per-Click group-key ratchet (distribution/rotation) [E]  *(provisional)*
- [ ] Slice 5 — Premises + geofencing + active-Clicks chip [F]  *(provisional)*
- [ ] Slice 6 — Mode B batch import + review-by-grid [G]  *(provisional)*
- [ ] Slice 7 — Licences + billing (StoreKit IAP for individuals; web/invoice for orgs) [H]  *(provisional)*
- [ ] Later — notifications, settings, audit feed, signature obscuring polish

## Slice 1 — Local recognition spike

- **Design spec:** [`docs/superpowers/specs/2026-05-28-recognition-spike-design.md`](superpowers/specs/2026-05-28-recognition-spike-design.md) — written 2026-05-28, in review.
- **Build style (locked):** keepable spike — the AVFoundation -> Vision -> CoreML/MobileFaceNet -> obscuring pipeline is built clean enough to keep; crypto, backend, Clicks, and UI polish are deferred.
- **Scope (locked):** B — enrol 2-3 consenting adults locally; live viewfinder obscuring; shutter writes the obscured photo to Photos (original held in memory only, never written to disk). Stresses recognition across people/angles/lighting and exercises the Mode-A capture path.
- **Recognition core (locked):** reuse homefit's MobileFaceNet pipeline. The model `MobileFaceNet.mlmodel` is in hand (no TFLite conversion needed); the embedder (512-float L2-normalised, with `cosineSimilarity`) and pipeline already live in homefit's standalone `safe-mode-v2-bench` SwiftPM package, dependency-clean (CoreML/CoreImage/Vision/Accelerate only). Lift the clean code into the spike behind a `RecognitionPipeline` interface (the future shared-lib seam).
- **Shared pipeline repo (locked, deferred):** later, extract the pure CV/ML pipeline (detect/embed/match; image in -> result out; no app/crypto/storage) into a standalone **public** SwiftPM repo that both homefit and myClick depend on. Deliberate later step that refactors both apps when neither is mid-flight — NOT before the spike. Public is fine: homefit benefits from the auditability too ("Safe Mode" should be demonstrably safe).
- **Implementation plan:** [`docs/superpowers/plans/2026-05-28-recognition-spike.md`](superpowers/plans/2026-05-28-recognition-spike.md) — 12 bite-sized, TDD-where-it-fits tasks. Code lives in the new `myclick-ios` repo; this docs repo holds spec/plan/tracker.
- **Tasks** (tick as completed; detail in the plan):
  - [x] T1 — Scaffold repo + MyClick app + RecognitionKit package (model copied in) — done 2026-05-28. Bootstrapped with **XcodeGen** (`project.yml` is source of truth, `.xcodeproj` gitignored) since the MCP can't scaffold. Repo `/Users/chm/dev/myclick-ios` (local only, no remote yet); scaffold on `main`, build work on `feat/recognition-spike`. Builds green; package + app smoke tests pass.
  - [x] T2 — RecognitionKit core types (Embedding, FaceBox, EnrolledPerson, MatchResult) — done 2026-05-28
  - [x] T3 — Embedder lifted from homefit + FaceEmbedder wrapper — done 2026-05-29 (validated on real faces)
  - [x] T4 — Vision face detection -> FaceBox — done 2026-05-29
  - [x] T5 — Matcher (max-over-templates + threshold, fail-closed) — done 2026-05-28
  - [x] T6 — Assemble RecognitionPipeline protocol + DefaultRecognitionPipeline (the seam) — done 2026-05-29
  - [x] T7 — CoreImage face-region Gaussian obscurer — done 2026-05-28 (preserves untouched pixels byte-for-byte)
  - [x] T8 — Plaintext local roster store (swappable; crypto deferred) — done 2026-05-28
  - [x] T9 — FrameProcessor trunk shared by live + shutter paths — done 2026-05-29 (fail-closed verified)
  - [x] T10 — AVCaptureSession camera layer — done 2026-05-29 (build verified; runtime on device in T12)
  - [x] T11 — Shutter capture service (save obscured only, fail-closed, no disk write) — done 2026-05-29
  - [x] T12 — Enrolment + SwiftUI viewfinder/shutter + roster UI — done + device-validated 2026-05-29. Upgraded post-device-feedback to **guided pose-gated enrolment** (6 poses, per-pose icons, redo, haptic on capture, front/rear flip; see [guided-enrolment spec](superpowers/specs/2026-05-29-guided-enrolment-design.md)). On-device: directions correct on the selfie camera (build 7), preview fills width, enrolment + recognition validated (see top Slice-1 line). Camera orientation fixed (rotate frames in-pipeline, not on the connection). Threshold 0.30 holds well.
- **Fixtures (resolved 2026-05-29):** real face images live (gitignored) at `myclick-ios/RecognitionKit/Tests/RecognitionKitTests/Fixtures/` — `personA_1/personA_2` (same person), `personB_1` (different), `noface`. Tests **skip** when absent so a fresh clone stays green.
- **RECOGNITION VALIDATED (2026-05-29):** the RecognitionKit seam (T2-T6) is complete and green (16 tests). On Carl's real fixtures: same-person cosine **0.38** (one template), stranger **0.10** — clean separation. The #1 technical kill-risk (does recognition work) is substantially de-risked at the package level; final proof is the on-device run (T12).
- **Threshold finding:** the plan's placeholder default of **0.6 is wrong** — it would reject the enrolled person (same-person ~0.38). Use an app default around **0.30** (above strangers ~0.10, below same-person; multi-template enrolment lifts same-person further). Tune on device in T12.
- **ALL CODE COMPLETE (2026-05-29).** Every task T1-T12 is implemented; **app suite 10 tests + package suite 16 tests, all green**. The full spike is on `main`. **Backed up to a PRIVATE GitHub repo: `github.com/carlheinmostert/myclick-ios`** (goes public later per plan). Local working tree at `/Users/chm/dev/myclick-ios`.
- **Code review done (2026-05-29):** holistic review of the whole spike — verdict "sound, keepable; all four privacy invariants hold; no Critical blockers." Four Important findings were **fixed before the device run**: (1) face detection now fails closed on a Vision error instead of silently returning "no faces" (was a real shutter-path leak); (2) blur radius now scales with face size so full-res saved photos are genuinely obscured; (3) robust photo extraction (HEIC fallback) so the shutter can't silently fail; (4) fixed a `photoCompletion` data race. Plus cleanups (removed a stray stderr print; deleted the placeholder test).
- **ONLY REMAINING WORK — the on-device acceptance run (T12).** Needs Carl + a physical iPhone 12+ and explicit per-session install permission (convention: never install without asking). Device test list (from the plan §T12 step 8): grant permissions; enrol yourself (~6 angles, one-face gate); enrol a 2nd adult; both enrolled stay sharp; a 3rd un-enrolled adult blurs across angles/distance/lighting; viewfinder feels ~15-20fps; shutter saves a stranger-blurred photo to Photos; confirm no unobscured original anywhere; cover-lens/force-no-decision shows/saves nothing unsafe. Tune the 0.30 threshold and (known follow-ups) the camera preview orientation + an explicit permissions prompt during this run.

## Slice 1.5 step B — Review screen

- **Design spec:** [`docs/superpowers/specs/2026-05-29-review-screen-design.md`](superpowers/specs/2026-05-29-review-screen-design.md) — approved by Carl 2026-05-29.
- **Implementation plan:** [`docs/superpowers/plans/2026-05-29-review-screen.md`](superpowers/plans/2026-05-29-review-screen.md) — 10 tasks, 3 phases, TDD where it fits, device checkpoints at the end of phases 2 and 3.
- **Key architecture decision:** the shutter path stops auto-saving. `CaptureProcessor` returns a `ReviewItem` (in-memory original + per-face keep/hide decisions); obscuring becomes an on-demand render; a `@MainActor ReviewQueue` is the private tray; `ReviewView` is the swipeable card stack. `CaptureService` is folded into `CapturePipeline`.
- **Flagged decision for Carl:** undo (swipe right) covers **discard + skip only**, not save — supporting save-undo would need full (read/write) Photos access (delete the written asset), but the app deliberately uses **add-only** access for privacy. A saved obscured photo is already safe in Photos; revisit only if Carl wants save-undo badly enough to widen the Photos permission.
- **Tasks** (tick as completed; full detail in the plan):
  - Phase 1 — data & logic (TDD, simulator):
    - [ ] T1 — `ReviewItem`/`ReviewFace` model + counts + obscured-render helper
    - [ ] T2 — review geometry (face-rect display mapping + tap hit-testing)
    - [ ] T3 — swipe-action mapping (drag translation -> save/discard/skip/undo)
    - [ ] T4 — `AppSettings` + `CardAdvanceStyle` (deck/expose) toggle
    - [ ] T5 — reroute capture path: `CaptureProcessor` -> `ReviewItem`, drop auto-save, move saver, delete `CaptureService`
    - [ ] T6 — `ReviewQueue` tray (enqueue/save/discard/skip/undo/toggle)
  - Phase 2 — UI shell + wiring (build; device checkpoint A):
    - [ ] T7 — wire `ReviewQueue` into shutter + viewfinder "N to review" entry
    - [ ] T8 — `ReviewView` card stack (drag triage, trust chip, tap-to-fix)
    - [ ] Checkpoint A — build 11 to device; core-flow test list
  - Phase 3 — animations & advance styles (device-tuned; checkpoint B):
    - [ ] T9 — Deck + Exposé advance styles behind the `CardAdvanceStyle` toggle
    - [ ] T10 — discard pixel-shatter, save pulse, quiet skip animations
    - [ ] Checkpoint B — build 12 to device; feel-tuning list
