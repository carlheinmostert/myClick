# Handover — Video & Live Photo capture (myClick)

> Self-contained handover for a fresh environment (e.g. Cursor) with **zero prior context**.
> Read this top to bottom before touching code. Everything you need is here or linked with an exact path.

## Table of contents

1. [TL;DR & current state](#1-tldr--current-state)
2. [Product context](#2-product-context)
3. [The design — decisions & invariants](#3-the-design--decisions--invariants)
4. [Terminology (render / develop / publish)](#4-terminology-render--develop--publish)
5. [Where the spec lives](#5-where-the-spec-lives)
6. [What has been built — the spine](#6-what-has-been-built--the-spine)
7. [Codebase integration map (the seams)](#7-codebase-integration-map-the-seams)
8. [Build, run & deploy recipes](#8-build-run--deploy-recipes)
9. [Device status & what is verified](#9-device-status--what-is-verified)
10. [Open decisions](#10-open-decisions)
11. [Next work (issues & the plan)](#11-next-work-issues--the-plan)
12. [Conventions & guardrails — READ THIS](#12-conventions--guardrails--read-this)
13. [Gotchas & caveats](#13-gotchas--caveats)

---

## 1. TL;DR & current state

We are adding **video and Live Photo capture** to the myClick iOS app. The first vertical slice — the **spine** — is implemented and **proven on a real device**.

- **Branch:** `feat/video-live-photo-spine` (wave board workline **O**), based on `integ/light-table-wave-july` (base commit `48c8930d`). **Unmerged. All work pushed to origin.**
- **HEAD:** `7921cc24` · **build number 1525** (build number = `git rev-list --count HEAD`).
- **What works, device-proven (build 1524 on iPhone CHM):** long-press shutter records a clip → it seals into the encrypted on-device pocket → a background worker obscures every face → it lands on the Light Table → plays back correctly obscured → develops (saves) to Apple Photos. Founder confirmed obscuring + playback correct.
- **One fix committed but NOT deployed:** `7921cc24` (build 1525) makes the Light Table still poster upright (it was showing sideways while playback was correct). To be verified with the next batch.
- **The spine is deliberately fail-closed: it obscures EVERYONE.** Keeping *known* faces is the next slice (#665) and is intentionally not in the spine.

---

## 2. Product context

myClick is a native iOS (Swift + SwiftUI) camera. On-device face recognition keeps a *recognised set* of people visible; **every other face is obscured** (blur / mosaic). It exists so parents/schools can photograph their own children in public without capturing other people's children. **Privacy is the product** — a leak is brand-fatal.

Key nouns:
- **Click** — a private circle of people who consent to recognise each other's children. The recognition set for a capture is the union of the photographer's `can_capture` Clicks (filtered by active premises).
- **Mode A capture** — a photo/video taken *in* the myClick camera. The original is processed and only an obscured result is exposed.
- **The Light Table** — the post-capture review surface (a "darkroom clothesline"). Captured items land here as *negatives*; the user reviews, then commits.
- **The pocket / on-device encrypted store** — an encrypted-at-rest store (`NSFileProtectionComplete` + per-item content keys wrapped by a device-only, non-escrowed store key). Retention lanes: scratch / **pocket** (kept until decided) / stream.

Min target iOS 17+, iPhone 12+.

---

## 3. The design — decisions & invariants

The whole feature was designed in this session and captured in ADR-0034 + PROTOCOL §8 (see §5). The 16 locked decisions:

| # | Decision |
|---|----------|
| D1 | Live Photo = the smallest clip through a **shared per-frame video-obscuring engine**; the engine is committed for v1. |
| D2 | All video + Live Photo: **native record → encrypted pocket → async whole-clip render → Light Table**. NO in-flight/real-time obscuring (rejected on thermal, quality, and compute-contention grounds). Stills unchanged (obscured in memory at capture). |
| D3 | Core invariant unchanged — *"no recoverable cleartext source original ever persists."* The pocket holds the original as **ciphertext**; cleartext exists only in memory during the render. Only the stronger "never touches disk" sub-promise is dropped for video, transparently. |
| D4 | The encrypted original is **retained for Light-Table dwell** (the existing pocket-lane rule), shredded on develop or discard. "Bounded with a nudge" backstop. |
| D5 | Undo / re-render is **pre-develop only**. Developing shreds the original AND the obscured copy enters Apple Photos/iCloud (the irreversible leak boundary). The Light Table IS the undo window. |
| D6 | New **`rendering`** pocket state precedes `undecided`. "Render" (make the safe version, on-device, not a leak) ≠ "develop" (into Photos, the leak). |
| D7 | Keep/obscure is decided **per-track, across the whole clip** (not per-frame). Fail-closed: a track is kept clear only if confidently recognised; ambiguous / track-crossing identities are obscured **provisionally, then backtrack-corrected** once identity re-establishes; a never-resolved track stays obscured. Only affordable because rendering is async over the whole clip. |
| D8 | The native recording is **sealed into the pocket under our own per-item content key immediately** on finish; the transient handoff file is crypto-shredded on seal. |
| D9 | Consent/roster is re-evaluated at **render AND develop** for all pocket items (photo + video). **Context (which Clicks apply) is frozen at record time; roster (who is currently in them) is evaluated fresh at develop.** Develop is a **hard consent gate**; skip re-render when roster unchanged (roster-version stamp). Revocation obscures; addition reveals. Recognition recomputed from the retained original (no persistent stranger biometric). |
| D10 | Per-item **attention badge** on the Light Table picture; carries consent changes first, other "needs-your-eye" signals later (e.g. a track hidden because it couldn't be confirmed). A round count that **rolls up: item → Light Table entry → app icon**. Reveals can be manually re-hidden; revocations cannot. |
| D11 | Every change requires **tap → read → OK**; that acknowledgement **gates developing** that item. No passive dismiss, no tiering. |
| D12 | Output is a **real Live Photo** (obscured still + obscured paired movie, re-paired via shared content id). Default key photo = full-res obscured shutter frame; a re-picked frame is movie-resolution (parity with Apple). **Faces obscured, audio NOT** (stated in copy). |
| D13 | The render worker is **low-priority, single-flight, fully preemptible; hard-suspends whenever a capture session is live** (the camera always wins — this addresses compute/memory contention, not only thermal), then governed by thermal / charging-idle / memory. Each clip = **two bounded streaming passes** (analyse+track+decide; then render) so memory stays flat at any length. |
| D14 | Camera capture mode = a **3-way Photo / Video / Live selector** in the floating pill; always-visible; **two redundant signals** (pill mode indicator + the shutter changing its look per mode); the pill's mode icons **ARE miniatures of the shutter** in that mode. |
| D15 | Set the Live Photo key photo **in the loupe**; the control appears **only for Live Photos**; selection scrubs the **obscured** clip via the pill's expanding row. |
| D16 | The floating pill is a **self-expanding multi-row capsule** — mode, styles, key-photo, zoom all unfold as in-place rows (NOT separate slabs); the current Styles slab (`StyleRackView`) migrates to this model. |

**Load-bearing privacy invariants (never violate):**
- A video item keeps **two** sealed movie blobs: the unobscured **original** (retain/undo) and the obscured **render**. **Develop only ever saves the render — NEVER the original.**
- Rendering obscures **all frames** of the render movie, not just a poster (developing an obscured poster + unobscured movie would leak).
- Fail-closed everywhere: uncertainty → obscure.
- On the reveal/correction path, **never mint a new person** — you may only identify an *existing* enrolled roster member (§4.7 never-mint guarantee).

---

## 4. Terminology (render / develop / publish)

These three words were deliberately separated this session. **Do not conflate them** (earlier drafts had them swapped — all corrected):

- **render / rendering** — the ON-DEVICE background step that detects, tracks, and hides faces and produces the "obscured render". Never leaves the phone → **NOT a leak**. Pocket state: `rendering`.
- **develop** — committing a safe image **into Apple Photos** (the iCloud-sync leak boundary). Symmetric: it happens on *either* end — the photographer developing off their own Light Table, OR a Click member saving a received Stream photo into *their* Photos.
- **publish** — sharing to a Click's **Stream** (the E2EE hand-off, still under our control). **NOT a leak**; the recipient's later save is *their* develop.

---

## 5. Where the spec lives

**These are on `main` (and the protocol repo's `main`) — NOT on the feature branch.** Read them from there.

- **ADR-0034** — `docs/adr/0034-video-and-live-photo-async-pocket-render.md` (myClick repo, `main`). The decision record; refines ADR-0005.
- **Normative protocol** — `PROTOCOL.md` §8.12–8.19 in the **separate public repo** at `/Users/chm/dev/myclick-protocol` (`main`). The authoritative data-flow/crypto spec. (§8.8–8.9 describe the existing pocket lanes + Light Table that video reuses.)
- **UI design note** — `docs/design/video-live-photo/video-live-photo-capture-and-light-table.md` (myClick `main`). Mode selector, self-expanding pill, key-photo, attention badge.
- **Public promise copy** — `docs/copy-guide.md` §7 (myClick `main`).
- **ADR-0005** — `docs/adr/0005-capture-on-disk-posture.md` — the parent "no recoverable cleartext original" posture.
- Related existing ADRs: 0006 (on-device store lanes), 0008 (per-item sealed sidecars).

---

## 6. What has been built — the spine

Branch `feat/video-live-photo-spine`. Commits since base `48c8930d` (oldest → newest):

```
52eb13dc feat(pocket): video pocket items — .rendering state, movie blobs, video develop
30a00496 feat(review): VideoSaving protocol + PhotoLibrarySaver video conformance
751e1892 test(pocket): video item round-trip — rendering -> render -> develop -> shred
be2c50d7 feat(video-spine): Light Table video plumbing — isVideo, rendering placeholder, flip, playback, develop wiring
b45ea66b feat(video-spine): background video render worker (single-flight, fail-closed obscure-all)
5fbfc652 feat(video-spine): AVCaptureMovieFileOutput recording (device-only, sim-safe)   [SUPERSEDED — see 7a17c3a3]
c6e6cf76 feat(video-spine): viewfinder video capture wiring + temp long-press shutter trigger
e43b598f feat(video-spine): Light Table rendering banner + minimal in-loupe video playback
1d77d783 test(video-spine): simulator render-worker tests with a synthetic clip
7a17c3a3 fix(video-spine): record via AVAssetWriter off the videoOutput stream   [replaces the movie-file-output approach]
18866917 fix(video-spine): single shutter gesture — tap = photo, hold = record
7921cc24 fix(video-spine): upright Light Table poster via preferred-transform   [build 1525, NOT deployed]
```

### Stage A — encrypted-pocket video layer (crypto-critical foundation)
- `ios/MyClick/Store/Pocket/PocketJournal.swift` — `PocketRecord` gained `originalVideoBlob`/`renderVideoBlob` (optional-defaulted for backward-compat); `PocketState` gained `.rendering`.
- `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` — new video APIs (below) + `shred`/`reconcile`/`commit`/`saveOneToPhotos` updated to handle the two movie blobs.
- `ios/MyClick/Store/Pocket/StoreError.swift` — `case videoSaverUnavailable(UUID)` (fail-loud).
- `ios/MyClick/Review/PhotoLibrarySaver.swift` — `protocol VideoSaving { func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws }`; `PhotoLibrarySaver` conforms via `PHAssetCreationRequest` `.video`.
- `ios/MyClickTests/Pocket/VideoPocketItemTests.swift` — 5 round-trip tests.

**New store APIs:**
- `putRenderingVideo(originalMovie:placeholderThumbnail:mode:clickRefs:) -> UUID` — seals the unobscured original movie + a content-free placeholder thumb; sidecar written LAST with state `.rendering`.
- `setVideoRender(id:renderMovie:posterRender:faces:)` — seals the obscured render movie + obscured poster; flips `.rendering → .undecided`.
- `decryptOriginalVideo(_:) -> Data`, `decryptRenderVideo(_:) -> Data`.
- `commit`/`saveOneToPhotos` gained an optional `videoSaver:` and route the RENDER movie (never the original) through it, then shred.

### Stage B — render worker, Light Table, capture
- `ios/MyClick/Camera/VideoRenderWorker.swift` **(new)** — the core. Low-priority, single-flight; for each `.rendering` item: `decryptOriginalVideo` → temp `.mov` → `AVAssetReader` frame-by-frame (never whole movie in memory; `autoreleasepool` per frame) → Vision `FaceDetector` → `SegmentationObscurer` obscures **every** face (empty roster = fail-closed obscure-all; a detection *throw* obscures the whole frame) → `AVAssetWriter` writes the obscured movie carrying the source transform → `setVideoRender(...)`. Reuses `sharedObscurerContext` (no new CIContext). The **poster** is generated from the finished render movie via `AVAssetImageGenerator(appliesPreferredTrackTransform: true)` so it is display-upright (the `7921cc24` fix). Single-flight + suspend-while-recording implemented; full thermal/charging/memory governance (D13) is a marked TODO.
- `ios/MyClick/Review/LightTable/LightTableSession.swift`, `LightTableFrame.swift`, `LightTableView.swift`, `VideoPlaybackView.swift` **(new)** — `isVideo`/`isRendering`; a `.rendering` item is a content-free placeholder EXCLUDED from the interactive negatives/kept sets (can't be kept/developed/played) with a "finishing video" banner; on completion `applyVideoRender` flips it to a normal obscured negative. Minimal playback: a play glyph opens an `AVPlayer` fed by the **decrypted render** movie (never the original), deleted on dismiss.
- `ios/MyClick/Camera/CameraSession.swift` — records via **`AVAssetWriter` fed by the existing `AVCaptureVideoDataOutput`** stream (see gotcha in §13 — `AVCaptureMovieFileOutput` does NOT coexist with the preview data output). `startVideoRecording(to:)`/`stopVideoRecording()`/`isRecording` + `cameraSession(_:didFinishRecordingTo:error:)` delegate. Orientation baked via `recordingTransform(for:)` → `AVAssetWriterInput.transform`. **Audio (O2):** when the mic toggle is ON, also feeds `AVCaptureAudioDataOutput` into an AAC writer track; muted default stays video-only. SimRig/XCTest no-ops.
- `ios/MyClick/Viewfinder/ViewfinderModel.swift` — owns the worker; `recordVideo()`/`stopVideoRecording()`/`processVideoCapture(url:)` (seal → append placeholder → enqueue worker); drains leftover `.rendering` items on launch.
- `ios/MyClick/Viewfinder/ViewfinderView.swift` — **TEMP trigger**: the shutter is now a single `DragGesture(minimumDistance:0)` — quick tap = photo (`model.shutter()`), press-and-hold ~0.35s = start recording, release = stop (no double-fire). Shutter fills red while recording. Marked `// TODO: replace with the Photo/Video/Live mode selector (#666)`.
- `ios/MyClickTests/Video/VideoRenderWorkerTests.swift` **(new)** — seeds a real synthetic H.264 clip and drives the worker (2 tests).

Tests: full default plan **1787 passed, 1 skipped** on the iPhone 17 Pro simulator (plus one pre-existing timing flake, see §13).

---

## 7. Codebase integration map (the seams)

Key existing types the spine builds on (do not duplicate):

**Encrypted store / pocket** — `ios/MyClick/Store/Pocket/`: `EncryptedPocketStore` (headless, `@unchecked Sendable`), `PocketRecord`/`PocketState`/`PocketItem`, `PocketJournal` (per-item `<id>.meta.enc` sidecar = the commit marker), `EncryptedBlobStore` (`NSFileProtectionComplete`, excluded-from-backup), `BlobCrypto` (AES-GCM seal/open/wrap/unwrap), `StoreKeyProviding`/`KeychainStoreKeyProvider` (device-only, non-synced) / `InMemoryStoreKeyProvider` (tests). Shred = drop the sidecar (its wrapped content key) + blobs.

**Camera** — `ios/MyClick/Camera/CameraSession.swift` owns `AVCaptureSession` + `videoOutput` (`AVCaptureVideoDataOutput`, drives preview + recognition) + `photoOutput`. `SimRig.active` runtime-gates the camera-less path (never `#if`). Shutter path: `ViewfinderModel.shutter()` → `camera.capturePhoto` → `processCapture` → `persistToPocket` → `store.putUndecided` → `LightTableSession.appendPersisted`. `ModeBImporter.persist(...)` is the template for "off-camera source → obscure → seal → append".

**Light Table** — `ios/MyClick/Review/LightTable/`: `LightTableSession` (`ObservableObject @MainActor`, owns `frames`), `LightTableFrame` (minted from `PocketItem`; always-held thumbnail + lazily-hydrated render), `LightTableInspectEditor.swift` (the **loupe** — the only per-item full-screen surface; owns zoom/pan/manual face-fix), `DryingLine`/`ShredStrips`, `Publish/PublishBandRack.swift` + `LightTablePublishModel.swift` (the develop/share UI — per-photo flick; "My Photos" band = develop to Apple Photos; "publish into streams" = share to a Click Stream). `PhotoLibrarySaver`/`PhotoSaving` + `ProvenanceWriter.embed`.

**Obscure / recognition** — `ios/MyClick/Recognition/`: `ImageObscuring` protocol, `SegmentationObscurer` (capture/save path), `EllipseObscurer` (live), `sharedObscurerContext` (one CIContext), `renderObscured`. `FrameProcessor.process(image:roster:)` (detect→embed→match→obscure trunk; empty roster ⇒ everything is a blur box). Engine: `ios/RecognitionKit/` — `RecognitionEngine`, `Matcher` (`defaultThreshold`), `FaceDetector`, `TiledFaceDetector`. Roster = photographer's decrypted Clicks (`ViewfinderModel.currentRoster()`).

**Existing still correction model (mirror this for video — see §10)** — in the loupe: tapping an obscured face opens a **"Who is this?" picker of EXISTING roster members only** (never mint). Picking a name **teaches recognition + un-blurs**; a poor crop still un-blurs but shows an honest `correctionNote`. Manual masks only ADD blur. There is also an explicit per-face **"Show anyway"** reveal. Relevant code: `LightTableInspectEditor.swift` (`correctionNote`, roster picker ~L451), `LightTableSession.swift` (`FaceCorrecting`, `ManualFaceCapture`, `setHidden` — "blurring a recognised face clears its name; revealing never touches identity", AH33/AH34a blur/unblur toggle).

**Build** — `ios/MyClick/BuildInfo.swift` (generated; `number` = commit count, stamped by a pre-build script). `ios/project.yml` (XcodeGen; `.xcodeproj` is git-ignored — regenerate). Mic usage string already present.

---

## 8. Build, run & deploy recipes

**Simulator (fast iteration, no camera):**
```bash
cd <worktree>/ios && xcodegen generate
# then use the xcodebuild MCP (session_show_defaults -> build_sim / test_sim) or:
xcodebuild -project MyClick.xcodeproj -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```
The sim has **no camera** — actual recording no-ops. Test the render/develop path by seeding a synthetic clip (see `VideoRenderWorkerTests`).

**Device (iPhone CHM = Carl's iPhone 17 Pro) — headless, ASC API key signing:**
```bash
cd <worktree>/ios && xcodegen generate                 # commit first — build number = git rev-list --count HEAD
source ~/.config/myclick/asc.env                        # ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
xcodebuild -project MyClick.xcodeproj -scheme MyClick -configuration Debug \
  -destination "platform=iOS,id=00008150-001A31D40E88401C" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  -derivedDataPath <dd> build
xcrun devicectl device install app --device 6674E9EC-4824-575C-B891-6366AA311FB7 <dd>/Build/Products/Debug-iphoneos/MyClick.app
xcrun devicectl device process launch --device 6674E9EC-4824-575C-B891-6366AA311FB7 camera.myclick.ios.dev
```
- CHM: CoreDevice id `6674E9EC-4824-575C-B891-6366AA311FB7`, hardware UDID `00008150-001A31D40E88401C`. Bundle `camera.myclick.ios.dev` (Debug = .dev/staging). Second device "CHM 2" is an iPhone 12 mini.
- **DO NOT DEPLOY TO THE DEVICE WITHOUT CARL'S EXPLICIT PERMISSION** (see §12).

---

## 9. Device status & what is verified

- **Build 1524 on CHM (deployed, verified by Carl):** long-press records; obscured video lands on the Light Table; **playback shows faces obscured, upright**; develop saves the obscured video to Photos. The core cross-pipeline thesis is proven on hardware.
- **Bug found & fixed on the device pass:** the Light Table still **poster** showed sideways (playback was correct). Root cause: the movie carries rotation as *metadata* (players honour it) but a still CGImage can't. Fixed in `7921cc24` (build 1525) by generating the poster through the transform. **1525 is committed + pushed but NOT deployed** — verify with the next batch.
- Not yet exercised on device: orientation in landscape-left/right, long clips (thermal), force-quit-mid-render recovery.

---

## 10. Open decisions

**The "Show anyway" boundary for video correction (RESOLVED — product call A, 2026-07-09).**
A correction to a wrongly-blurred person is a fail-*open* reveal. The still path solves it consent-safely: identify an *existing* enrolled member ("Who is this?") → teach + un-blur; plus an explicit per-face **"Show anyway"** override. For video the correction is **per-track, whole-clip, and requires a re-render from the retained original** (this is why D4 retention exists).

**Product call A (locked):** Show-anyway survives into video with **stills parity for the photographer's develop-to-Photos** — editorial whole-clip reveal, no roster identity asserted. **Stream Layer-2 consent stays hard** — `StreamSharedCopy` re-obscures editorial reveals (no person id ⇒ no distribute clearance). The loupe surfaces this on video as **"Show anyway" / "Blur again"** on the tapped track (`LightTableInspectEditor` → `showAnywayTrack`), and the worker re-renders Pass 2 from the corrected sidecar timeline (never re-runs Pass 1, which would wipe the editorial call).

**Still open:** video **"Who is this?" teach** (identify + teach from a movie-frame crop) — needs a still crop path; until then the loupe surfaces an honest note and leaves Show-anyway as the explicit whole-clip reveal.

---

## 11. Next work (issues & the plan)

GitHub repo `carlheinmostert/myClick`. Issues filed this session:
- **#665** — the per-frame video-obscuring **engine** (whole-clip, per-track, fail-closed-provisional + backtrack). Turns the spine's obscure-everyone into keep-known-faces. **Bench-gated** (recognition correctness — a mistake here is a fail-*open* leak; must go through the recognition bench + threshold tuning). Must also **persist per-track timelines** (see §10).
- **#666** — camera capture **mode selector** (Photo/Video/Live) in the floating pill, shutter-mirroring icons (D14). Replaces the temp long-press trigger.
- **#667** — the floating pill as a **self-expanding multi-row capsule** (migrate `StyleRackView`) (D16).
- **#668** — per-item **attention badge** + app-icon rollup + tap→read→OK develop gate (D10/D11).
- **#669** — real **Live Photo output** + set-key-photo in the loupe (D12/D15).
- **#664** — zoom via the same expanding-pill picker (design-consistency; parked).
- Context: **#36** (Live Photo decision — resolved/scheduled), **#105** (pipeline — pulled forward), **#35** (video epic — repointed to the async pipeline).

Recommended sequence: **spine (done) → #665 (with track persistence, via the bench) → #666/#667 (UI) → #668 → #669**. Plus deferred refinements marked TODO in code: **D13 thermal/charging/memory governance**, **video provenance stamp** (QuickTime metadata differs from the still EXIF/XMP path — currently `stamp: nil`). **Audio recording (O2)** ships on `feat/video-audio-o2` (mic-on capture + render passthrough).

---

## 12. Conventions & guardrails — READ THIS

- **No merge without an explicit "go" from Carl.** The branch stays unmerged. Feature/test builds install from the *feature* worktree, never from a merge to `integ`/`staging`.
- **No device deploy without Carl's explicit permission** — per session. Verify on the simulator/bench first.
- **App/engineering code flows feature-branch → `integ/*` → `staging`.** **Documents go direct to `main`** (never staging/branch/PR). The protocol spec lives in the separate public `myclick-protocol` repo.
- **No silent fallbacks** — load-bearing features fail loud.
- **No direct DB access** — all reads/writes go through enumerated SECURITY DEFINER RPCs.
- **Framework-first** — never hand-roll what UIKit/SwiftUI/AVFoundation/Vision provide.
- **Protocol/spec first, code second** — any crypto or data-flow change updates PROTOCOL.md *before* code. A feature ships its own brand/protocol/copy updates.
- **No emojis** in code, docs, or commits.
- **Privacy invariants** (see §3): two-blob (never develop the original), obscure all frames, fail-closed on uncertainty, never-mint on reveal, per-Click distribution consent is a hard invariant.
- Build number auto-stamps from commit count; the viewfinder shows it.
- Commit trailer: `Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>`.

---

## 13. Gotchas & caveats

- **SourceKit false diagnostics.** The editor's per-file indexer often reports `Cannot find type 'X' in scope` / `No such module 'UIKit'|'XCTest'|'RecognitionKit'` for same-module/target symbols. These are **index noise, not build errors** — the `xcodebuild` build + tests pass. Trust the build, not the single-file diagnostics. (`No such module XCTest` on a test file is the classic tell.)
- **`AVCaptureMovieFileOutput` does NOT coexist with `AVCaptureVideoDataOutput`** on a single-cam session — the preview data output is required for recognition, so recording uses **`AVAssetWriter` fed by that same sample-buffer stream** (commit `7a17c3a3`). Do not reintroduce a movie-file output.
- **Orientation** is carried on the render movie as `AVAssetWriterInput.transform` (metadata → playback upright). Stills (the poster) must **bake** the rotation into pixels (via `AVAssetImageGenerator(appliesPreferredTrackTransform:)`) — a CGImage can't carry transform metadata. Landscape-left/right transform sense is not yet device-verified.
- **The simulator has no camera** — recording no-ops there; render/develop is testable by seeding a synthetic clip.
- **The SwiftUI `Button` starves child gestures** — the shutter had to stop being a `Button` (its tap swallowed the long-press). It is now a single `DragGesture`.
- **Pre-existing test flake:** `ViewfinderModelTests.test_surfaceDeactivation_cancelsTheRetryChain` occasionally races a 0.4s scheduled retry under the loaded full-suite run; passes clean in isolation; unrelated to this work.
- Video **provenance** is not yet implemented (marked TODO). **Audio (O2)** is implemented on `feat/video-audio-o2`.

---

*Handover written at HEAD `7921cc24` (build 1525), branch `feat/video-live-photo-spine`, base `integ/light-table-wave-july`. Everything is pushed to origin.*
