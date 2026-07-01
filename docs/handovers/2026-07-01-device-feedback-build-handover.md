# Handover — Device-feedback build wave (2026-07-01)

*For the fresh session. **First action: trigger the build** — implement the ready fixes below onto one integration branch, build the `.dev` flavor, install to Carl's iPhone CHM, and hand back a numbered test list. Everything needed to build is in this doc; the diagnoses are already done. Do NOT re-investigate what's already specified here.*

## Table of contents

- [First action — the build](#first-action--the-build)
- [Context](#context)
- [Branch + build strategy](#branch--build-strategy)
- [The fixes to build (with file:line)](#the-fixes-to-build-with-fileline)
- [Consolidated status](#consolidated-status)
- [Owed by Carl (not in this build)](#owed-by-carl-not-in-this-build)
- [Guardrails / conventions](#guardrails--conventions)
- [Build recipe + device](#build-recipe--device)

## First action — the build

Carl wants a `.dev` build on his iPhone with all the DECIDED fixes so he can re-test. Implement the fixes in [The fixes](#the-fixes-to-build-with-fileline) on ONE integration branch, build the `.dev` flavor, install to iPhone CHM (`6674E9EC-4824-575C-B891-6366AA311FB7`), report the build number + a numbered test list scoped to the fixes. Sim-verify first where it helps (Carl's standing rule); orientation (F19) + camera/handle feel are device-truth. Use background sub-agents for the implementation + build (Carl does not want to watch inline work).

**In this build:** F5, F6, F7, F8, F9, F10, F11, F12, F14, F15, F16, F18, F19, + C (landscape). **NOT in it:** F17 (awaiting Carl's A/B/C), W9 (multi-device, later).

## Context

Device-testing session against build 1087 (= branch `merge/landscape-fix`, which is the landscape "Model B" fix rebased onto `staging` = the Stream-grid rebuild "A" + the 20-item feedback wave "B"). Carl worked through the 20 feedback-wave items (W1–W20) and raised ~19 new items (F1–F19). Key finding proven this session: **the feedback wave was NOT dropped by any merge** — the whole wave is intact on staging (F15/F16/F17 all confirmed present, not lost). Several "fails" were misreads or design-as-specced (see F15, F16, F17).

Staging tip when this session ended: `origin/staging` had A + B + **F1** (full-screen heart, already merged, PR #556). `merge/landscape-fix` (C) is at `0dece7a4` but predates the F1 merge — **re-rebase C onto latest `origin/staging` first.**

## Branch + build strategy

1. `git fetch origin`. Confirm latest `origin/staging`.
2. **Re-rebase C:** rebase `merge/landscape-fix` onto latest `origin/staging` (it currently predates F1). Resolve trivially (F1 touches FocusModeView, C touches viewfinder/pill — different files). This is the base that carries A+B+C.
3. Create integration branch `integ/feedback-build-2` off the rebased `merge/landscape-fix`.
4. Implement **F19 on this branch** (it must ride on C — see F19). Implement all the other staging-based fixes on the same branch (they're independent; bundling them for one test build is fine and avoids inter-fix conflicts, esp. F5+F8+F18 which share `PublishBandRack`, and F15+F16 which share the pill).
5. Build `.dev`, install to iPhone CHM. One build, everything on it.
6. **Merge strategy (after Carl verifies):** C + F19 merge to staging together; the independent fixes merge to staging. Sort at merge time — for THIS step it's one test build.

Coupling notes: **F5 + F8 + F18** all edit the streaming/publish section (`PublishBandRack`) — do them in one pass. **F15 + F16** both edit the Light Table pill nav-depth (`FloatingToolPill` / `ToolPillModel`) — do together. **C + F19** are the orientation pair.

## The fixes to build (with file:line)

All paths under `ios/MyClick/` unless noted. Line numbers are from origin/staging (verify before editing).

**F5 — Publish view: dead gap + clipped destinations.** `Review/LightTable/LightTableView.swift:477` — raise `stripLiftForStreams` from `40` to ~`150` (device-tune) so the film strip climbs and the publish rack fills the gap. Companion: make `Review/LightTable/Publish/PublishBandRack.swift` tolerate a tall destination list (wrap the selection/header in a vertical `ScrollView` or bound its height) so it never clips. Pairs with F18 (same struct).

**F6 — Create/enrol: Done-to-root + auto-focus both fail.**
- Done-to-root: `Clicks/MyClicksHubView.swift` — the `.popToFlowRootAction { path.removeAll() }` and `.enrolNewDependentAction {…}` are attached ON the `NavigationStack` (~line 211), so `.navigationDestination` destinations don't inherit them. **Move them onto the root content INSIDE the stack** (the `HubRowList(...)` at ~line 129). If Done still doesn't show after that (toolbar-hosted `@Environment` drop), surface `.doneToFlowRoot()`'s button outside `.toolbar` or thread `isAvailable` explicitly.
- Auto-focus: `InlineNameAutoFocus.swift` — the `@FocusState` raise (`focus.wrappedValue = true`) fires synchronously in `.onAppear` of a nav-bar-toolbar-hosted field, before it mounts → dropped. **Defer it:** wrap in `DispatchQueue.main.asyncAfter(deadline: .now() + ~0.35)` (or `.task { try? await Task.sleep(...); focus… }`), then select-all a beat later. If it still won't raise from `ToolbarItem(.principal)` on device, move the create/enrol name field out of the toolbar into the view body. (ClickDetailView.swift:257 + :275-276 auto-focus/Done; EnrolmentView.swift:216/:237/:1124-1127.)

**F7 — Auto-track debug HUD on screen.** `StreamingUI/Stream/StreamView.swift` — delete the `#if DEBUG … autoTrackHUD …` block (~lines 712–717) and the `autoTrackHUD` computed var (~lines 1195–1211). DEBUG-only; safe delete.

**F8 — Frosted-backdrop text → grey, no chip (GLOBAL, Carl confirmed).** `Theme.swift` — in `FrostedBackdropTextModifier` (~lines 90–109) remove the `.background(.ultraThinMaterial, in: RoundedRectangle(...))` (lines ~108–109) and the chip padding; keep `.foregroundStyle(.secondary)` (grey). One modifier, ~35 call sites globally. (Note: at the F18 spot the text is currently `Color.black` inline — see F18.)

**F9 — Hub shows blank names (display/refresh bug, NOT crypto).** `Clicks/MyClicksHubView.swift` — the `HubRowList` `Equatable` `==` (~lines 278–289) compares the row array (ciphertext) but NOT the async-resolved names, so when `resolveNames()` populates `@Published resolvedNames` the equatable gate swallows the repaint. **Add the resolved names to the equality:** e.g. `&& lhs.clicks.resolvedNames == rhs.clicks.resolvedNames` (or pass `resolvedNames` into the row snapshot and compare it). Names decrypt fine; recognition is unaffected. (`ClicksListModel.swift:172` displayName; resolvedNames @Published :42.)

**F10 — Streaming opt-in: add checklist + consistent label (Carl signed off the copy + "Stream" label).** `Clicks/ClickRecognisedPeopleSection.swift` (`ClickDependentDetailView`) — extract the bespoke `consentChecklist` (~lines 829–863) into a small reusable subview; use it for BOTH gates. For the streaming gate (switch-2 section ~lines 663–687): add `@State private var streamConsent = [false,false,false,false]`, a `streamStatements` list (the 4 signed-off statements below), gate `showsStreamChecklist` on `isOwn && recognised && !distributes`, arm the toggle on `allStreamConsented` when turning ON, and restructure the section to mirror switch-1 (icon + title + detail → checklist → short toggle labeled **"Stream"**). No crypto/RPC change; `set_distribution` untouched. Signed-off statements: (1) "[Name]'s clear photos reach everyone in [Click] for the retention window." (2) "It's end-to-end encrypted — the relay that carries the photos never sees a face." (3) "Switching this off is forward-only — it can't pull back copies already streamed out." (4) "You stay [Name]'s steward, and this never touches your own saved photos."

**F11 — Stream icon = matrix-waterfall glyph (accepted).** Replace the `wave.3.up` Stream glyph with a custom **bare monochrome matrix-waterfall** asset (vertical columns of glyph-strokes, bright head + fading tail; white/grey to match `MatrixBackdrop`'s light ink, not green; single-accent per the app's monochrome rule). Cut it as an SF-Symbol-style template asset or a small `Canvas`/`Path` glyph; wire wherever the Stream nav glyph is set (RingNavShell / the surface-tab glyph). At nav size thin to ~3 columns.

**F12 — Signed-out card flashes during restore.** `Viewfinder/ViewfinderView.swift:869` — add `!session.isGateUp` to the soft-gate card condition (`if !model.showReview, !session.isGateUp, nudge.style == .card`); ensure `session` is `@ObservedObject/@EnvironmentObject` so it re-renders. Harden: `Viewfinder/ViewfinderModel.swift:263` — change `rosterOutcome` default from `.signedOut` to a new neutral case (e.g. `.pending`) that maps to `NudgeState.none` in `nudge(for:)`, so no signed-out card exists in the sub-frame gap after gate dismiss. (Root gate itself is clean; the leak is the viewfinder's second surface.)

**F13 — DROPPED.** Keep the current stacked-photos Light Table icon; no change.

**F14 — Camera-side tab handles narrow.** `RingNavShell.swift:746` — change `PeanutHandle`'s outer `.frame(maxWidth: shapeWidth, …)` to `.frame(width: shapeWidth, …)` (fixed 60pt so the `edgeWithDrag`-mounted camera-side handles stop collapsing to the 32pt drag strip). One-liner; doesn't touch the drag zone. Device-verify (RingNavShell differs sim vs device).

**F15 — "4 zoom dots" → 3 (Carl: drop the obsolete camera dot).** The 4 dots are the `PillNavDepth` depth breadcrumb (camera·table·photo·zoom) at `Review/LightTable/Pill/FloatingToolPill.swift:731-740`, NOT the (already-3) `LoupeZoomLevel` zoom indicator. Remove the `camera` case from the depth breadcrumb (it's obsolete — Light Table is a swipe surface now, not a drill-in) so only 3 dots show (table·photo·zoom); entering the Light Table then shows 1-of-3, not 2-of-4. Ensure the result reads as one clean 3-level indicator (don't leave a confusing double gauge next to the 3-segment zoom one). (`PillNavDepth` enum in `ToolPillModel.swift`.)

**F16 — Remove the off (⏻) button (Carl: remove outright).** `Review/LightTable/Pill/FloatingToolPill.swift:683` — the ⏻ is the drill-OUT handle glyph at `.table` depth (`handle.depth == .table ? "power" : "chevron.backward"`), routing to `closeTable`/`dismissWithoutDevelop`. Carl confirmed the left/right surface tabs are now the way in/out, so the drill-out handle at `.table` depth should be removed entirely (stop mounting it — a small change in `outHandleState`/`showsOutHandle`). Verify leaving the Light Table via the surface tabs stays clean and no state strands.

**F18 — Dark streaming section = DARK FROST (Carl's pick).** `Review/LightTable/Publish/PublishBandRack.swift` (~line 90) — change the rack's `.background(.ultraThinMaterial)` to a **dark frost**: dark base with a hint of translucency, e.g. `StreamingTheme.Palette.bg.opacity(0.92)` (or `panel` + a light `.ultraThinMaterial.opacity(~0.15)`), optionally rounding only the top corners; keep the top hairline as the threshold edge. This makes the white streaming animation (`MatrixFlow` + glyph scan lines in `StreamingLine`) pop. **Forces F8 here:** flip the header/helper text from `Color.black` (~lines 78/83) to `Palette.ink` / `Palette.inkDim` or they vanish on dark. Also force the chip `Color.primary/.secondary` (`StreamChip.labelColour` ~line 250, the "No Click" note) to palette ink OR apply `.environment(\.colorScheme, .dark)` to the rack, or they wash out in light mode. Green/red coverage colours are fine on dark. Same struct as F5 — do together.

**F19 — Portrait-lock Stream + Light Table (build ON C's branch).** Today nothing locks orientation (plain `WindowGroup`, no AppDelegate; Info.plist permits all 3 via `project.yml:78-81`). Add a surface-aware gate: (a) new `ios/MyClick/OrientationGate.swift` — a shared `final class OrientationGate { static let shared; var mask: UIInterfaceOrientationMask = .allButUpsideDown }`; (b) in `MyClickApp.swift` add `@UIApplicationDelegateAdaptor(AppDelegate.self)` + an `AppDelegate` whose `application(_:supportedInterfaceOrientationsFor:)` returns `OrientationGate.shared.mask`; (c) in `RingNavShell.swift` (surface state `@State surface` at :186, funnels `cross`/`wrap` :499-514) add `.onChange(of: surface)` → set `mask = (surface == .camera) ? .allButUpsideDown : .portrait`, then `scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()` (reuse the window-scene idiom from `ViewfinderModel.refreshPhysicalOrientation()` :770-773). Optional firmer snap: `scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))`. Keep `physicalOrientation` (C's shutter-anchor signal) SEPARATE from `mask` — different jobs. **Device-verify** (force-rotation is device-truth): leaving the camera in landscape snaps to portrait; returning re-permits landscape. No `project.yml` change.

**C — Landscape camera fix (Model B).** On `merge/landscape-fix`, device-verified this session (both landscapes, both cameras correct). Re-rebase onto latest staging (see strategy). Merges to staging WITH F19.

## Consolidated status

Passed feedback-wave items (no action): W4, W5, W7, W8, W11, W12, W13, W20.
Feedback-wave → fix mapping: W1→F8, W2/W3→F6, W6→F10, W10→F11, W14→F12, W15→F14, W16→F15, W17→F16, W18→F5, W19→F17.
Merged already: F1 (heart safe-area, PR #556). Dropped: F13. Backlog: 2-across masonry blend → issue #545.

## Owed by Carl (not in this build)

- **F17 — Mode B import.** PROVEN: not a bug, not a drop — the non-blocking attended import + strip-fill (no separate grid) is exactly what ADR-0026 specced. Carl must choose: **A** add a blocking scrim (~10 lines, `LightTableView.swift:1131` content `.disabled(importProgress != nil)` + dim scrim), **B** build a real batch-review `LazyVGrid`, or **C** keep as-designed. Whichever changes the posture **must revise ADR-0026** (house rule: the triggering feature ships its own ADR update; the ADR explicitly says "no separate modal").
- **W9** — photographer request/approve, needs a 2nd account (multi-device). Carl doing later.

## Guardrails / conventions

- **Stack discipline:** for NEW feedback, write it down + send investigation to a background sub-agent; do NOT do investigation inline (Carl doesn't want to watch). Wait for Carl's explicit build approval before building. (This build is pre-authorized by Carl's "immediately trigger the build.")
- **Consolidated running list** with net-effect + status is the source of truth; keep it updated.
- Code on `staging` (feature-branch → staging); docs direct to `main`. C+F19 → staging together; independent fixes → staging.
- No merge to `main`/prod without Carl. Migrations staging-only.
- Framework-first; no silent fallbacks; no emojis in code/commits.

## Build recipe + device

`.dev` flavor (bundle `camera.myclick.ios.dev`, installs alongside prod). Recipe: `source ~/.config/myclick/asc.env`; run `ios/scripts/generate-build-info.sh` BEFORE `xcodegen generate`; `cd ios && xcodegen generate`; `xcodebuild -scheme MyClick -configuration Debug -destination 'id=6674E9EC-4824-575C-B891-6366AA311FB7' -allowProvisioningUpdates -authenticationKeyPath ~/.config/myclick/AuthKey_X7ZN3LQPWK.p8 -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" build`; `xcrun devicectl device install app --device 6674E9EC-4824-575C-B891-6366AA311FB7 <app>`; `… process launch … camera.myclick.ios.dev`. Build number = git commit count (viewfinder reads it). CFBundleVersion cosmetic-1 gap (#128) is known. Device id `6674E9EC-4824-575C-B891-6366AA311FB7` = iPhone CHM. Second device `4FB1283C-…` = iPhone 12 mini (for W9 two-user later).
