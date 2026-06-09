# Handoff — Light Table, next: the darkroom clothesline (2026-06-09)

> For the next fresh session. **Your first action: implement the locked "clothesline" design in section 3, then iterate with Carl on device.** Everything else here is context. Read the referenced artifacts rather than re-deriving them.

## Table of contents

1. [Where things stand](#1-where-things-stand)
2. [Working agreement with Carl (read this)](#2-working-agreement-with-carl-read-this)
3. [FIRST TASK — the darkroom clothesline (locked design)](#3-first-task--the-darkroom-clothesline-locked-design)
4. [What's already built (build 329)](#4-whats-already-built-build-329)
5. [Deploy recipe (device install)](#5-deploy-recipe-device-install)
6. [Constraints — do not regress](#6-constraints--do-not-regress)
7. [Open follow-ups + tuning knobs](#7-open-follow-ups--tuning-knobs)
8. [Gotchas](#8-gotchas)
9. [Artifacts](#9-artifacts)
10. [Suggested skills](#10-suggested-skills)

## 1. Where things stand

Building the **Light Table** review surface (issue #153) on branch **`feat/light-table-static`**, open as **[PR #195](https://github.com/carlheinmostert/myClick/pull/195)** → `staging` (UNMERGED — privacy review + remaining items gate the staging→main promotion; the encrypted-pocket foundation it builds on is already merged to staging via PR #170).

- **Build 329** is installed and running on Carl's **iPhone CHM** (iPhone 17 Pro, iOS 26.5.1). Build number = git commit count (auto-stamped; see §5).
- Carl is mid-feedback-loop, testing on device. He has just finished specifying the **clothesline** redesign (§3) and said: do a handoff, and the fresh session implements it first, then iterates.
- He may or may not have finished testing 329's changes when you start — confirm.

## 2. Working agreement with Carl (read this)

These are hard-won process rules from this session — follow them:

- **Stack feedback; do NOT code until he says "go."** Carl gives several pieces of feedback in a row; collect them into a running list, confirm understanding, and build the whole batch on his explicit **"go"**. He corrected me twice for coding too eagerly.
- **Build in batches, deploy to device, he reacts, re-stack, repeat.** Each batch → one device build → he tests → more feedback. First-pass feel is fine; he tunes durations/amounts on device.
- **Engage his metaphor/design feedback earnestly** (it's rich and specific — the darkroom metaphor especially). Reflect it back to confirm before building.
- **Ask before device installs** — he gives per-session permission (he has, this session). Report the build number on every install.
- Delegate the heavier coding to sub-agents (opus for intricate SwiftUI/integration) with tight briefs that protect the recent fixes; verify the build + suite yourself; he validates on device.

## 3. FIRST TASK — the darkroom clothesline (locked design)

This exists ONLY in this conversation — capture it faithfully. It supersedes the current single-strip + "Develop (N)" button model.

**The metaphor:** a darkroom. Negatives on the table; you develop keepers into prints and **hang them on a drying line**; when you switch off, the dried prints are filed into Photos.

**Two strips, a photo moves between them:**

- **Negatives strip** (the main centred filmstrip — already built in build 329) now holds **undecided photos only**. Gestures (already axis-locked): swipe **left/right** = scrub; **up** = cut + shred; **down** = keep.
- **Drying line** (NEW — a clothesline along the bottom): holds the **kept prints** as small pegged thumbnails (use the cheap cached renders). Stacks up as you keep more. Scrub it horizontally.

**The moves (note the nice symmetry — down from the table hangs; up from the line takes back):**

- **Swipe down on the centred negative = keep** → the print **develops, shrinks, and flies down to hang on the drying line**, and **leaves the negatives strip** (it's decided). This animation **replaces the grease-pencil "keep" scribble** (`KeepScribble.swift` / the draw-on) — keep a tiny chinagraph peg/clip as the only accent.
- **Drag a hung print UP (off the line) = take it back** onto the table → it returns to the negatives strip as undecided. **This up-drag on the line does NOT shred** (shred is only the up-swipe on the negatives strip — same direction, different zone, different meaning). Carl rejected tap-to-take-back because the thumbnails are too small a target.
- **Switch off the Light Table = the only commit.** It **files the hung prints into Apple Photos** (the store's existing `commit(using:)`), clears the line, and powers down; **undecided negatives persist** for next session. Open the table later → empty line, negatives still waiting.
- **Remove the "Develop (N)" button entirely** — switch-off does its job. (This reverses the earlier "Develop = commit, switch-off = power-only" split; Carl deliberately re-merged them: "switch off and everything dries out in Photos.")

**No protocol/store change:** the store already does "stamped → Photos on commit, undecided persist." Keep = `session.keep` (stamp). Take-back = `session.unkeep` (un-stamp). Switch-off = `commitPendingShred()` then `session.develop(using:)` (= `store.commit`) then dismiss. Only the UI/gesture/animation layer changes.

**Build it as one batch, get it green on the sim, deploy as the next build, then iterate on the feel.**

## 4. What's already built (build 329)

The Light Table module is `ios/MyClick/Review/LightTable/` (on `feat/light-table-static`): `LightTableView`, `LightTableSession` (the model over `EncryptedPocketStore`), `LightTableFrame` (+`FaceBridge`), `NegativeTrimFrame`, `FrostedViewfinderBackdrop`, `ShredStrips`, `KeepScribble`, `LightTableInspectEditor` (zoom + manual face-fix). Wired into `ViewfinderModel`/`ViewfinderView`. Unit-tested core: `MyClickTests/LightTable/*` + `MyClickTests/Pocket/*`.

Built so far (don't redo): slice-1 static surface; manual face-fix; slice-2 motion (activation, cut+16-strip shred clipped to the plate edge, paging, switch-off); and the most recent batch (build 329) — **warm-up cross-dissolve entrance** (in-place over the live feed, not a modal slide), **focus-mode close fix + left/right paging**, **axis-locked table drag**, **continuous filmstrip** (neighbour negatives peek with a black film-line). Plus build-324 fixes: switch-off pinned in the safe area, **deferred-shred persistence** (`commitPendingShred()` on switch-off / background / develop / next-shred), and the home pill counting the **persistent pocket** (not the in-memory tray). See PR #195 commits for the diffs.

## 5. Deploy recipe (device install)

Carl's phone connects over **Wi-Fi/localNetwork** (the USB cable is charge-only → `transportType: None`). The tunnel is flaky; retry installs. Phone must be **unlocked with Auto-Lock off**.

```bash
# In a worktree off origin/feat/light-table-static:
git checkout -- ios/MyClick/BuildInfo.swift ios/MyClick/BuildNumber.xcconfig   # drop build-stamp churn
sh ios/scripts/generate-build-info.sh        # build number = git rev-list --count HEAD, auto-stamped (do NOT hand-bump)
cd ios && xcodegen generate                  # .xcodeproj is gitignored/generated
xcodebuild -scheme MyClick -destination 'generic/platform=iOS' -derivedDataPath /tmp/lt-device -allowProvisioningUpdates build
UDID=6674E9EC-4824-575C-B891-6366AA311FB7
xcrun devicectl device process terminate --device "$UDID" camera.myclick.ios 2>/dev/null
# retry the install ~5x (flaky tunnel):
xcrun devicectl device install app --device "$UDID" /tmp/lt-device/Build/Products/Debug-iphoneos/MyClick.app
xcrun devicectl device process launch --device "$UDID" camera.myclick.ios     # fails if phone locked
xcrun devicectl device info apps --device "$UDID" | grep camera.myclick        # confirm installed build number
```

Build/test on sim: Xcode 26.5, **iPhone 17 Pro**, derived data `/tmp/lt-dd`. The viewfinder shows the build number bottom-right — tell Carl the number each install. NEVER commit `BuildInfo.swift` / `BuildNumber.xcconfig` (auto-generated churn).

## 6. Constraints — do not regress

- **Switch off** must stay visible + safe-area-pinned (`.safeAreaInset`), and `switchOff()` must keep calling `commitPendingShred()`.
- **Shred persistence**: keep `commitPendingShred()` wired to switch-off, scenePhase-background, the (soon-removed) develop path, and new-shred. Don't lose a crypto-shred on a quick app-kill.
- **Home count** reads `model.lightTable?.visibleFrames.count` (ViewfinderModel forwards the session's `objectWillChange`).
- **Face-fix** (decrypt original → re-obscure → `session.applyFaceFix`) must keep working, including persisting before focus-mode paging.
- Keep the unit suite green (`LightTableSessionTests`, `EncryptedPocketStoreTests`, etc.).

## 7. Open follow-ups + tuning knobs

From the [code review on PR #195](https://github.com/carlheinmostert/myClick/pull/195#issuecomment-4663013390) (items 1/5/6 fixed; rest open, fix before staging→main): `try?`-swallowed store errors on keep/load/shred (#2); face-fix lost if a frame's undo-window shred fires during inspect (#3); capture dropped if obscuring returns nil (#4); main-thread decrypt on inspect-open (#7) and re-obscure on the capture hot path (#8); **recognised-person names not persisted** so inspect captions are blank — needs a `FaceRecord.name` (#9); retire the dead in-memory `ReviewQueue` double-write path (#10).

First-pass values Carl will want to tune on device: warm-up cross-dissolve duration (~1.0s) + plate-form (0.48s) + backdrop warm bloom (brightness 0.12); filmstrip neighbour-peek amount + film-line width (10pt); paging snappiness (~0.18s) + commit thresholds; (new) the shrink-and-hang animation feel and the clothesline thumbnail size/peg style.

## 8. Gotchas

- **SourceKit diagnostics are spurious** in this setup ("Cannot find type X in scope", "No such module UIKit"). The `xcodebuild` result is the truth — every batch this session built green despite the noisy diagnostics.
- Multi-session repo: always work in your **own** git worktree; never touch the shared main checkout. Docs → `main` (via a worktree off main); code → `staging` flow (feature branch).
- Build worktrees accumulate under `.claude/worktrees/`; remove them when done.

## 9. Artifacts

- Spec: `docs/superpowers/specs/2026-06-09-light-table-static-surface-design.md` (on `main`)
- Plan: `docs/superpowers/plans/2026-06-09-light-table-static-surface.md` (on `main`)
- Decision record: `docs/adr/0006-on-device-encrypted-store-lanes-and-persistence.md`; normative crypto in `myclick-protocol` `PROTOCOL.md` §8.8–§8.9
- Mockup: `docs/mockups/light-table-mockup.html` (the original choreography reference)
- Issue: #153 (source of truth for the UX design + its evolution, incl. the develop/light-switch refinement)
- PR: [#195](https://github.com/carlheinmostert/myClick/pull/195) (the Light Table build + review)

## 10. Suggested skills

- **superpowers:subagent-driven-development** (or dispatch an opus sub-agent directly) for the clothesline build — intricate SwiftUI; give a tight brief that protects §6's constraints.
- **code-review** before the staging→main promotion (and after the clothesline batch if it grows large).
- Keep the working agreement in §2 front-of-mind: stack → confirm → build on "go" → deploy → iterate.
