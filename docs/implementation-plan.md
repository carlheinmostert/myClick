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
  - [ ] T3 — Embedder lifted from homefit + FaceEmbedder wrapper **(BLOCKED: needs local face fixtures)**
  - [ ] T4 — Vision face detection -> FaceBox **(BLOCKED: needs local face fixtures)**
  - [x] T5 — Matcher (max-over-templates + threshold, fail-closed) — done 2026-05-28
  - [ ] T6 — Assemble RecognitionPipeline protocol + DefaultRecognitionPipeline (the seam) **(BLOCKED: needs T3/T4 + fixtures)**
  - [x] T7 — CoreImage face-region Gaussian obscurer — done 2026-05-28 (preserves untouched pixels byte-for-byte)
  - [x] T8 — Plaintext local roster store (swappable; crypto deferred) — done 2026-05-28
  - [ ] T9 — FrameProcessor trunk shared by live + shutter paths (needs the RecognitionPipeline protocol; fixture-free via fakes)
  - [ ] T10 — AVCaptureSession camera layer (fixture-free; build-only verify)
  - [ ] T11 — Shutter capture service (save obscured only, fail-closed, no disk write; fixture-free via fakes)
  - [ ] T12 — Enrolment gate + SwiftUI viewfinder/shutter + device acceptance run (UI wiring needs DefaultRecognitionPipeline; device run needs Carl + iPhone)
- **Fixture gate (2026-05-28):** T3/T4/T6 need real face images that **never get committed** (gitignored; repo goes public). Drop them at `myclick-ios/RecognitionKit/Tests/RecognitionKitTests/Fixtures/` — see that folder's README for the 4 files. Recognition tests **skip** when fixtures are absent so a fresh clone stays green. Done so far: T1,T2,T5,T7,T8. Fixture-free remainder still doable: T9,T10,T11 (and T12's gate logic).
