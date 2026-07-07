# In-app Version History ("What's New") — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. **Do not start coding without an explicit go from Carl** — this plan is the proposal.

## Table of contents

1. [Goal](#goal)
2. [The shape in one picture](#the-shape-in-one-picture)
3. [Design decisions this plan implements](#design-decisions-this-plan-implements)
4. [Repo / branch discipline](#repo--branch-discipline)
5. [Global constraints](#global-constraints)
6. [Data contracts](#data-contracts)
7. [File structure](#file-structure)
8. [PR1 — the app screen, the generator, the reader](#pr1--the-app-screen-the-generator-the-reader)
   - [Task 1: The release model + JSON reader](#task-1-the-release-model--json-reader)
   - [Task 2: Seed releases.json](#task-2-seed-releasesjson)
   - [Task 3: The mechanical pending generator](#task-3-the-mechanical-pending-generator)
   - [Task 4: Wire the generator into the build](#task-4-wire-the-generator-into-the-build)
   - [Task 5: The VersionHistory service](#task-5-the-versionhistory-service)
   - [Task 6: The timeline screen](#task-6-the-timeline-screen)
   - [Task 7: The Settings entry point](#task-7-the-settings-entry-point)
   - [Task 8: The major modal + minor toast + launch decision](#task-8-the-major-modal--minor-toast--launch-decision)
9. [PR2 — the release gate and version discipline](#pr2--the-release-gate-and-version-discipline)
10. [What we are deliberately NOT doing in v1](#what-we-are-deliberately-not-doing-in-v1)
11. [Test plan](#test-plan)

---

## Goal

An in-app **Version History / "What's New"** screen that shows the app user, in plain founder-voice English, what is new and what was fixed in each shipped version — and, on internal builds only, a preview of what is coming in the next version. The user-facing copy is always **sanitized**: raw commit subjects never reach the screen. Published notes are drafted by Claude and pass a **human approval gate** before they can ship to the public App Store; the pending preview is produced mechanically at build time so a normal build never needs the network.

## The shape in one picture

```
  git history ──▶ [mechanical build-step]  ──▶ PendingChanges.swift ──▶ "Coming next" card (dev builds only)
       │            feat/fix only, denylisted            (bundled, offline)
       │
       └────────▶ [Claude draft, at release] ──▶ [Carl/Cat approve] ──▶ releases.json ──▶ the timeline (all builds)
                    PR2 / myclick-ci Mode 2         the gate            (committed ledger + the approved copy)
```

- `releases.json` is the durable **ledger** AND the exact copy the app renders. It is the single committed source of truth for what shipped.
- The pending card is a generated Swift file (same proven pattern as `BuildInfo.swift`), always present, offline, and shown only under the developer build flag.

## Design decisions this plan implements

Grilled and design-locked 2026-07-07 (mockup approved). The full decision record: [[project_version_history_feature]] in session memory. In brief:

- **Audience = public app user** → every note is sanitized.
- **Copy source** = Claude drafts from git history, **human approval gate** before public release.
- **Version identity** = marketing version (`0.2`, `0.3`, … `1.0`) as the user-facing heading, build number as quiet secondary data. `MARKETING_VERSION` starts getting bumped per public release (Apple forces a `CFBundleShortVersionString` increase anyway; it is frozen at `0.1` today).
- **Published vs unpublished** = the ledger records public releases; the "Coming next" pending card is **dev-build-only**, behind the existing developer compile flag.
- **When AI runs** = mechanical + offline every build (pending); Claude only at the release gate (PR2) plus an optional on-demand polish.
- **Safety filter** = `feat:`/`fix:` eligible only + a security keyword denylist + optional `Skip-Changelog:` / `User-Note:` commit trailers.
- **Presentation** = major release → traditional forced "What's New" modal (dismiss once); minor release → tappable toast → detail; permanent "What's New" row in Settings.
- **Layout** = timeline-spine, newest first, grouped New / Fixed, collapsible version blocks, monochrome + single blue accent on links only.
- **Cold start** = one seeded `0.1 — Closed beta` entry.

## Repo / branch discipline

- **Code repo:** the myClick iOS worktree; app code lives under `ios/`. All paths below are repo-relative.
- **Branch / workline:** this is workline **L** = `feat/version-history-page`, based off **`integ/light-table-wave-july`** (registered on the wave board). Merge target is that integration wave, not `staging` directly. Do not rebase onto `main`.
- The `.xcodeproj` is git-ignored and XcodeGen-generated: after ADDING or MOVING any file, run `cd ios && xcodegen generate` before building or testing.
- Push to origin after every task's commit lands (off-machine backup discipline).
- **This doc lives on `main`** (documents are canonical on `main`); the code lands on the workline. They are committed separately.

## Global constraints

- **Min target:** iOS 17+, iPhone 12+. Do not change `project.yml` deployment settings.
- **No third-party dependencies.** SwiftUI / Foundation only. No changelog/markdown libraries.
- **No network at build time.** The pending generator is pure `git log` + text filtering in POSIX `sh`, exactly like `ios/scripts/generate-build-info.sh`. It must never fail a build: on a shallow clone / absent git it falls back to an empty pending set and exits 0.
- **Sanitized by construction.** The mechanical pass has no AI and no human in the loop, so its filter is the guarantee: only `feat:`/`fix:` types are eligible, a security keyword denylist drops anything sensitive even if it is a `fix:`, `Skip-Changelog:` force-excludes, `User-Note:` overrides the visible text. See [Data contracts](#data-contracts).
- **The pending card is dev-only.** It is gated in the view by the same developer flag that hides the developer Settings section from the App Store build (`MYCLICK_DEVELOPER`). A public build shows the ledger and nothing else.
- **Fail-soft, not fail-silent.** A missing/corrupt `releases.json` yields an empty-but-graceful screen ("No release notes yet"), logged once — never a crash, never a blank white screen.
- **No emojis** in code, docs, or commits. Founder-voice, plain-English user-facing copy (the copy guide governs).
- **UI conventions:** monochrome + single blue action accent (`Color.accentColor`) on links/Continue/toast only; names and data stay white/secondary (blue-for-actions, white-for-data). Done-to-root and no-blank-forms rules apply (this screen is read-only, so they are trivially satisfied).
- **Tests:** scheme `MyClick` (project `ios/MyClick.xcodeproj`). Run from `ios/`:
  `xcodebuild test -project MyClick.xcodeproj -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/<ClassName>`

## Data contracts

**`ios/MyClick/Resources/releases.json`** (committed, bundled, decoded at runtime — the ledger + approved copy):

```json
{
  "schemaVersion": 1,
  "releases": [
    {
      "version": "0.1",
      "build": 355,
      "date": "2026-06-14",
      "channel": "closed-beta",
      "significance": "major",
      "headline": "The first myClick",
      "new":   ["A private camera that recognises your own people and gently obscures everyone else.",
                "On-device face recognition, end-to-end encrypted. No cloud photo storage."],
      "fixed": []
    }
  ]
}
```

- `version` — the marketing version, the user-facing heading. Unique and monotonic for public releases (Apple requires it).
- `build` — git commit count at release; quiet secondary data; ties into the To-test build-N discipline.
- `channel` — `"closed-beta" | "testflight" | "appstore"`. Drives the small channel label; future-proofs the ledger.
- `significance` — `"major" | "minor"`. Set by Carl at the approval gate (PR2), auto-suggested from the version bump. Drives modal-vs-toast on launch.
- `headline` — optional one-line for the major modal; absent for minor releases.
- `new` / `fixed` — the sanitized, founder-voice bullet arrays. **This is the only text the app shows.** Newest release is first in the array (the reader also sorts defensively).

**`ios/MyClick/PendingChanges.swift`** (GENERATED — do not edit, do not commit changes; committed once as a bootstrap with empty arrays, then overwritten every build by the generator, exactly like `BuildInfo.swift`):

```swift
enum PendingChanges {
    static let sinceVersion = "0.1"      // the latest ledger version this delta is measured against
    static let sinceBuild = 355
    static let new: [String]   = ["A version history screen, so you can see what's changed."]
    static let fixed: [String] = ["Photos develop noticeably faster."]
    static let isEmpty = false
}
```

**Commit-message filter** (implemented in the generator; the safety floor):

- Eligible only if the subject matches `^(feat|fix)(\(.+\))?!?:` (Conventional Commit `feat`/`fix`).
- Dropped regardless of type if the subject or scope matches the **denylist** (case-insensitive, word-boundary): `security, crypto, cve, exploit, vuln, leak, key, secret, token, passkey, enclave, biometric` — plus a small extendable list for unreleased codenames / customer names.
- `Skip-Changelog:` trailer anywhere in the body → force-exclude.
- `User-Note: <text>` trailer → the visible line becomes `<text>` verbatim, replacing the derived subject (still subject to the denylist on the note text).
- Otherwise: strip the `type(scope):` prefix, sentence-case, drop trailing issue refs; group under New (`feat`) or Fixed (`fix`).

## File structure

| File | Responsibility |
| --- | --- |
| `ios/MyClick/Resources/releases.json` (new) | The committed ledger + approved copy; seeded with `0.1` |
| `ios/MyClick/VersionHistory/ReleaseEntry.swift` (new) | `Codable` models: `ReleaseLedger`, `ReleaseEntry`, `Significance`, `Channel` |
| `ios/MyClick/VersionHistory/VersionHistory.swift` (new) | Service: loads the ledger from the bundle, exposes `entries`, `latest`, `pending` (dev-only), the launch-announce decision |
| `ios/MyClick/PendingChanges.swift` (new, generated) | Generated pending delta; bundled bootstrap has empty arrays |
| `ios/MyClick/PendingChanges.swift.template` (new) | Bootstrap template, `__PENDING_JSON__` placeholder; excluded from compile |
| `ios/scripts/generate-version-history.sh` (new) | The mechanical, offline, no-network pending generator |
| `ios/MyClick/VersionHistory/VersionHistoryView.swift` (new) | The timeline-spine screen: collapsible entries, New/Fixed groups, pending card |
| `ios/MyClick/VersionHistory/WhatsNewModal.swift` (new) | The major-release forced modal (dismiss once) |
| `ios/MyClick/VersionHistory/WhatsNewToast.swift` (new) | The minor-release tappable toast |
| `ios/MyClick/VersionHistory/WhatsNewPresenter.swift` (new) | The on-launch decision: compare last-seen vs latest, drive modal/toast |
| `ios/MyClick/Review/AppSettings.swift` (modify) | `lastSeenReleaseVersion` (UserDefaults, mirrors `acknowledgedResponsibilityVersion`) |
| `ios/MyClick/Settings/SettingsView.swift` (modify) | A user-facing "What's New" `NavigationLink` row (with an unread dot) |
| `ios/MyClick/<AppRoot>.swift` (modify) | Mount `WhatsNewPresenter` at the camera root so the announcement fires once after an update |
| `ios/project.yml` (modify) | Register the pre-build script phase + exclude the template + bundle `releases.json` |
| Tests | `ios/MyClickTests/VersionHistory/*` (new): reader, filter-contract, service, presenter-decision |

Reuse, do not re-create: the timeline spine visual (`ios/MyClick/StreamingUI/Stream/TimelineSpine.swift`) and the app's card-surface / frosted-backdrop modifiers used across Settings.

---

## PR1 — the app screen, the generator, the reader

Each task is TDD: write the failing test, implement, green, refactor. Commit per task; `xcodegen generate` after any file add.

### Task 1: The release model + JSON reader

**Files:** create `ios/MyClick/VersionHistory/ReleaseEntry.swift`; test `ios/MyClickTests/VersionHistory/ReleaseLedgerTests.swift`.

**Interfaces:** `struct ReleaseLedger: Codable { let schemaVersion: Int; let releases: [ReleaseEntry] }`; `struct ReleaseEntry: Codable, Identifiable`; `enum Significance: String, Codable { case major, minor }`; `enum Channel: String, Codable { case closedBeta = "closed-beta", testflight, appstore }`. Unknown enum values decode to a safe default (`.minor` / `.testflight`) rather than throwing — forward-compat.

- [ ] Step 1: failing test — decode a fixture with two releases; assert order, fields, unknown-channel fallback, and that a malformed blob throws a typed, catchable error (not a crash).
- [ ] Step 2: implement the models + a `ReleaseLedger.decode(_:)` that never traps.
- [ ] Step 3: green; refactor.

### Task 2: Seed releases.json

**Files:** create `ios/MyClick/Resources/releases.json`.

- [ ] Seed exactly one entry — `0.1 — Closed beta`, `significance: major`, the story-so-far copy (drafted here, but it is placeholder until Carl approves the wording at the gate; PR1 review is that approval for the seed). No commit dump.
- [ ] No test of its own; it is exercised by Task 5's service test loading from the bundle.

### Task 3: The mechanical pending generator

**Files:** create `ios/scripts/generate-version-history.sh`, `ios/MyClick/PendingChanges.swift.template`, and the bootstrap `ios/MyClick/PendingChanges.swift` (empty arrays, `isEmpty = true`).

**Behaviour:** read the latest `version`/`build` from `releases.json`; `git log <that build's commit>..HEAD` (resolve the boundary by commit count or a recorded SHA — see note); apply the [filter contract](#data-contracts); emit the Swift file from the template with the pending arrays baked in. Mirror `generate-build-info.sh` exactly for the git-unavailable / shallow-clone / no-repo guards (fall back to the committed file or empty, always exit 0). Only rewrite when content changed (avoid forcing a recompile).

> Boundary note: the git commit count is not directly a revision. Record the release **SHA** in `releases.json` (add an optional `sha` field) OR walk back `HEAD~(currentCount - sinceBuild)`. Prefer storing `sha` at the gate — deterministic and rebase-proof. PR1 seed can store the `0.1` SHA.

- [ ] Step 1: failing test — a shell test (or a Swift test invoking the script against a temp git repo fixture) asserting: a `feat:`/`fix:` pair surfaces under New/Fixed; a `chore:` is dropped; a `fix: key leak` is denylisted out; a `Skip-Changelog:` commit is excluded; a `User-Note:` overrides the text; a shallow clone yields empty + exit 0.
- [ ] Step 2: implement the POSIX `sh` script.
- [ ] Step 3: green; verify the generated Swift compiles.

### Task 4: Wire the generator into the build

**Files:** modify `ios/project.yml`.

- [ ] Add a second `preBuildScripts` entry running `generate-version-history.sh` (after the build-info one), before the compile-sources phase.
- [ ] Add `PendingChanges.swift.template` to the `MyClick` target `excludes` (alongside `BuildInfo.swift.template`).
- [ ] Add `ios/MyClick/Resources/releases.json` as a bundled resource (a stable, always-present file — not subject to the generated-resource "Copy Bundle Resources skip" gotcha noted for the Live Activity target).
- [ ] `cd ios && xcodegen generate`; confirm a clean build regenerates `PendingChanges.swift` and bundles `releases.json`.

### Task 5: The VersionHistory service

**Files:** create `ios/MyClick/VersionHistory/VersionHistory.swift`; test `ios/MyClickTests/VersionHistory/VersionHistoryServiceTests.swift`.

**Interfaces:** `final class VersionHistory` (injectable bundle + `AppSettings`): `var entries: [ReleaseEntry]` (sorted newest-first, defensive); `var latest: ReleaseEntry?`; `var pending: PendingSection?` (nil unless the developer flag is set AND `PendingChanges.isEmpty == false`); `func announcement(lastSeen: String?) -> Announcement?` returning `.major(entry)` / `.minor(entry)` / `nil`.

- [ ] Step 1: failing tests — loads the seeded ledger from the real bundle; `latest` is `0.1`; `pending` is nil without the dev flag; `announcement(lastSeen: nil)` returns `.major` for a major latest, `.minor` for a minor latest, `nil` when `lastSeen == latest.version`.
- [ ] Step 2: implement.
- [ ] Step 3: green; refactor.

### Task 6: The timeline screen

**Files:** create `ios/MyClick/VersionHistory/VersionHistoryView.swift`; snapshot/logic test `ios/MyClickTests/VersionHistory/VersionHistoryViewModelTests.swift` (view-model level; SwiftUI body is eyeballed on the sim).

**Build:** timeline spine (reuse `TimelineSpine`), newest first, a node per entry. Each entry is a collapsible card: version number anchor + channel + `build · date` secondary; tap toggles New/Fixed groups. Pending card pinned on top under a "Coming in the next version" header with the pending treatment — rendered only when `service.pending != nil`. Monochrome; blue only on the (single) tappable affordances. Matches the approved mockup (`docs/mockups/` — see [Register in the Library](#pr1--the-app-screen-the-generator-the-reader)).

- [ ] Step 1: failing view-model test — collapse/expand state; pending shown only under the dev flag; empty-ledger yields the graceful empty state.
- [ ] Step 2: implement the view + view-model.
- [ ] Step 3: green; **sim eyeball** on iPhone 17 Pro (both light + dark); confirm against the mockup.

### Task 7: The Settings entry point

**Files:** modify `ios/MyClick/Settings/SettingsView.swift`.

- [ ] Add a user-facing `Section` with a `NavigationLink` "What's New" → `VersionHistoryView`, in the always-shipped area (near Account/Enrolment), NOT the developer section. Reuse `.cardSurface()`.
- [ ] Show a small unread dot when `latest.version != AppSettings.lastSeenReleaseVersion`; opening the screen stamps `lastSeenReleaseVersion = latest.version` and clears it.
- [ ] Sim eyeball.

### Task 8: The major modal + minor toast + launch decision

**Files:** create `WhatsNewModal.swift`, `WhatsNewToast.swift`, `WhatsNewPresenter.swift`; modify `AppSettings.swift` (add `lastSeenReleaseVersion`, mirroring `acknowledgedResponsibilityVersion`); modify the app/camera root to mount the presenter.

**Behaviour:** on the first appearance after `latest.version != lastSeenReleaseVersion`: if `latest.significance == .major` present `WhatsNewModal` (full-screen, single "Continue"; dismiss stamps `lastSeenReleaseVersion`); if `.minor` show `WhatsNewToast` (auto-dismiss ~4s, tappable → pushes `VersionHistoryView`; tapping or dismissing stamps `lastSeenReleaseVersion`). Never both. In a dev build a mere build-number change does NOT trigger it — only a marketing-version change does (guards against nagging on every rebuild).

- [ ] Step 1: failing tests on `WhatsNewPresenter` decision: major→modal, minor→toast, same-version→nothing, build-only-change→nothing.
- [ ] Step 2: implement the two surfaces + presenter; mount at root.
- [ ] Step 3: green; **sim eyeball** both surfaces (temporarily clear `lastSeenReleaseVersion` to force them); light + dark.

**Register in the Library:** copy the approved mockup to `docs/mockups/version-history-mockup.html`, add it + this plan to `docs/library/library.json`, run `python3 scripts/build-library.py`, commit to `main`. (The plan + mockup registration is done in the `main` commit that lands this doc; the app-code tasks above are the workline.)

---

## PR2 — the release gate and version discipline

Lands **with** this feature (the triggering feature owns its pipeline updates), as a second PR in the same wave. Lighter task detail here — it is procedural, touching CI and the `/myclick-ci` skill, not the app.

1. **`MARKETING_VERSION` single source of truth.** Today `0.1` is duplicated across three targets (main app, `StreamLiveActivityExtension`, `NotificationServiceExtension`) in `project.yml`. Hoist it to one shared `ios/MyClick/Version.xcconfig` (like `BuildNumber.xcconfig`) referenced by all three, so a release bump edits one line.
2. **The approval gate in `/myclick-ci` Mode 2** (staging → main / production release):
   - Compute the delta since the last `releases.json` entry (reuse the generator's filter).
   - Run a Claude pass to draft founder-voice, sanitized `new`/`fixed` bullets + a `headline`, with an explicit instruction to drop anything security/internal.
   - **Present the draft to Carl for approval** (edit-in-place); nothing proceeds without it.
   - On approval: append the entry to `releases.json` (with `version`, `build`, `date`, `channel: appstore`, `significance` — auto-suggested from the version bump, Carl can flip), bump `MARKETING_VERSION`, record the release `sha`, commit to `main` (and mirror to staging per the CI sync rules).
   - Update the `/myclick-ci` SKILL/REFERENCE docs to describe this step (the skill owns its own change).
3. **Optional "polish pending" on-demand action** — a dev/CI command that runs the same Claude pass over the current pending delta and caches nicer copy into `PendingChanges.swift` for testers, without shipping it publicly. Not required for PR1.

## What we are deliberately NOT doing in v1

- No server involvement, no analytics, no ledger sync. On-device only (fits the provenance-stamp philosophy).
- No per-Click or per-user personalisation of notes; everyone on a version sees the same notes.
- No localization; English only (SA launch market). Copy is founder-voice English.
- No public "coming soon" teaser — the pending card is internal only.
- No auto-publish; the human gate is mandatory for public copy.
- No rich media (images/video) in notes for v1 — text bullets only.

## Test plan

- **Unit (headless sim):** ledger decode + fallback (Task 1), generator filter contract (Task 3), service selection + announce decision (Tasks 5, 8), Settings unread-dot logic (Task 7).
- **Generator:** shell/Swift test against a temp git fixture proving the allowlist, denylist, both trailers, and the shallow-clone fallback.
- **Device/sim eyeball (numbered, post-build):**
  1. Settings shows a "What's New" row with an unread dot on a fresh install → PASS when tapping opens the timeline and the dot clears.
  2. Timeline shows `0.1 — Closed beta` expanded-on-tap with the seed copy, monochrome, spine visible → PASS in light AND dark.
  3. On a dev build, the "Coming in the next version" card appears on top with pending styling → PASS; and it is ABSENT when the developer flag is off.
  4. Forcing a major latest (clear `lastSeenReleaseVersion`) presents the forced modal with Continue → PASS dismiss-once.
  5. Forcing a minor latest shows the tappable toast that deep-links into detail → PASS.
