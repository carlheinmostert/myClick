# myClick — Implementation Plan & Progress Tracker

Living, cross-session tracker — the **canonical source of truth** for build progress. (The in-session task list is ephemeral working memory and only mirrors the active slice; this file wins.) Checkboxes track completion. Each slice's detail is expanded as we reach it. This file doubles as the fresh-session handover anchor: open it, see what's ticked, take the next unticked task.

## Constraints (from the 2026-05-28 pivot — engineering decoupled from the cofounder gate)

- **App naming (2026-05-28 decision):** the iOS app *is* the first step of the final product, so it is named **MyClick** (repo `myclick-ios`, module `MyClick`, bundle id `camera.myclick.ios`). This supersedes the earlier "name-agnostic / abstract the names" stance. The bundle id mirrors the registered `myclick.camera` domain and is trivially changeable if trademark clearance forces a rename (no App Store record exists yet).
- **Brand assets TBD** (accent, display font, icon) — build on system defaults + one themeable accent; UX spec already uses placeholders.
- **Solo capacity** (Carl is 50/50 with homefit) — ruthless phasing; thin slices, never all of v1 at once.
- **Legal gates launch, not building** — DPIA / Information-Regulator registration block shipping, not dev. Test only on Carl's own face + consenting adults; no real third-party children until the legal stack is in place.

## Build sequence (risk-first)

Dependency tags reference the subsystem map in the brainstorming session (A backend, B crypto core, C enrolment, D Mode A camera, E Clicks/group-key, F premises, G Mode B, H billing).

- [ ] **Slice 1 — Local recognition spike (ACTIVE)** — on-device enrol Carl's face → live camera → recognised face stays sharp, others obscured. No backend, no crypto-sync, no Clicks. Proves the #1 technical kill-risk (recognition accuracy + obscuring pipeline + real-time performance). Subsystems C+D, local-only. *Detail below once design locks.*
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
  - [ ] T12 — Enrolment gate + SwiftUI viewfinder/shutter + device acceptance run **(NEXT — UI wiring needs DefaultRecognitionPipeline with the ~0.30 threshold; device run needs Carl + iPhone)**
- **Fixtures (resolved 2026-05-29):** real face images live (gitignored) at `myclick-ios/RecognitionKit/Tests/RecognitionKitTests/Fixtures/` — `personA_1/personA_2` (same person), `personB_1` (different), `noface`. Tests **skip** when absent so a fresh clone stays green.
- **RECOGNITION VALIDATED (2026-05-29):** the RecognitionKit seam (T2-T6) is complete and green (16 tests). On Carl's real fixtures: same-person cosine **0.38** (one template), stranger **0.10** — clean separation. The #1 technical kill-risk (does recognition work) is substantially de-risked at the package level; final proof is the on-device run (T12).
- **Threshold finding:** the plan's placeholder default of **0.6 is wrong** — it would reject the enrolled person (same-person ~0.38). Use an app default around **0.30** (above strangers ~0.10, below same-person; multi-template enrolment lifts same-person further). Tune on device in T12.
- **Remaining (2026-05-29):** only **T12** — enrolment gate + SwiftUI viewfinder/shutter wiring + the on-device acceptance run. 11/12 build tasks done; app suite 9 tests + package suite 16 tests, all green. T12's UI wiring should default the match threshold to ~0.30 (per the recognition finding) and stays fixture-free; the acceptance run needs Carl + a physical iPhone 12+ and explicit install permission. Build state lives on branch `feat/recognition-spike` in `myclick-ios` (scaffold on `main`); no remote yet.
