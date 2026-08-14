# Handover — Live Photo retention, the develop leak, and the capture-doctrine correction (2026-07-21)

Written for an agent picking this up in a **different toolset (Cursor)**, with none of the
originating conversation. Everything you need is spelled out here. Where a command is given,
run it verbatim.

## Table of contents

1. [Orientation — what you are working on](#1-orientation--what-you-are-working-on)
2. [The wave board — what it is and how to read it](#2-the-wave-board--what-it-is-and-how-to-read-it)
3. [Where the code is, and the trap waiting for you](#3-where-the-code-is-and-the-trap-waiting-for-you)
4. [What happened in this session](#4-what-happened-in-this-session)
5. [Decisions Carl made — binding, do not reopen](#5-decisions-carl-made--binding-do-not-reopen)
6. [Current state — landed, in flight, open](#6-current-state--landed-in-flight-open)
7. [The stack — every open item](#7-the-stack--every-open-item)
8. [Next steps, in order](#8-next-steps-in-order)
9. [Rules that will bite you](#9-rules-that-will-bite-you)
10. [Worktrees left behind](#10-worktrees-left-behind)

---

## 1. Orientation — what you are working on

**myClick** is a native iOS camera app (Swift + SwiftUI). Its purpose is to photograph your own
children in public without capturing other people's. Face recognition runs on-device; recognised
faces stay visible and every other face is obscured. Its commercial wedge is schools, who today
cross-reference consent spreadsheets by hand.

**Privacy is the product.** That sentence is not decoration — it decides arguments. When a
trade-off appears, the answer is the one that leaks less, and if the pipeline cannot decide
whether a face is a stranger, it obscures. Failures must be **loud**, never silent degradation.

### Three repositories

| Repo | Path | What lives there |
|---|---|---|
| `myClick` | `/Users/chm/dev/myClick` | The app, the docs, the ADRs. Private. |
| `myclick-ios` | (mirror) | Public code mirror. |
| `myclick-protocol` | `/Users/chm/dev/myclick-protocol` | **Public** normative crypto + data-flow spec (`PROTOCOL.md`). |

### The two branch flows — getting this wrong costs a day

- **Documents go DIRECT to `main`.** Never a branch, never a PR. Commit from a worktree cut off
  `main`, never from the shared checkout.
- **App code goes to the integration wave**, never to `main`. `main` and the wave have diverged
  substantially; basing code work on `main` produces a conflict-ridden diff that cannot merge.

### Who you are writing for

Carl-Hein Mostert, the founder. He is a capable but **non-technical** builder. Explain
architecture as plain-English story, never as file paths and symbol names. Lead with the answer.
Anything he must decide goes in a **numbered list**, one decision per number — he replies
"1 yes, 2 no". Never put two numbered lists in one message; the answers become ambiguous.

**Do not file GitHub issues.** Findings come back to Carl in conversation. He decides what
becomes an issue. This binds sub-agents too.

---

## 2. The wave board — what it is and how to read it

The wave board is a JSON file that tracks every parallel wave against an integration branch.
It lives at `docs/engineering/integration-wave-board.json` on `main` and is driven by a script.
**Never hand-edit the JSON.** Always go through the script:

```bash
# read the whole board
python3 <(git show origin/main:scripts/waveboard.py) read

# this wave's row and its registration state
python3 <(git show origin/main:scripts/waveboard.py) status \
  --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"

# the held items for this wave (local scratch, never committed)
python3 <(git show origin/main:scripts/waveboard.py) stack-list --branch fix/video-face-marker-tracking
```

There is a viewer at `docs/engineering/wave-board-viewer.html`.

### The row you are picking up

| Field | Value |
|---|---|
| Integration branch | `integ/light-table-wave-july` |
| Integration branch | `integ/light-table-wave-july` |
| Integration branch tip at time of writing | `e89e8739` — **it moves; other sessions merge into it** |
| Wave label | **OCD** |
| Feature branch | `fix/video-face-marker-tracking` |
| Board status | `Handover` |
| Registered worktree | `/Users/chm/dev/myClick/.claude/worktrees/elated-maxwell-133bff` |
| `main` tip at time of writing | `1a160f77` |

The board's `deviceBuild` field says build **1566**, installed 2026-07-09. **That is stale.**
Carl is actually on build **1996**, and reproduced a bug on it during this session. Do not trust
that field; ask him what build he is holding.

### The stack

Each wave holds a "stack" of items — ideas, bugs and tasks that are captured but **not
built**. Adding to the stack never starts work. An item is only built when Carl says go **and**
an analysis reaches ~95% certainty of *how* to address it. Below that, the correct move is to
tell him the number and the gap, then either ask him (if the gap is about intent) or propose a
probe (if it needs evidence). A "build it" instruction *starts* that gate, it does not clear it.

Stack items are local scratch at
`~/.claude/projects/-Users-chm-dev-myClick/stacks/fix_video-face-marker-tracking.json`
and never commit.

---

## 3. Where the code is, and the trap waiting for you

**The registered worktree is on a stale branch.** `fix/video-face-marker-tracking` is over 100
commits behind the wave. At the start of this session Carl was asked whether to refresh it onto
the wave tip. **He never answered.** Every agent this session was routed around it — all analysis
ran against read-only checkouts of the wave tip, and all merges ran in fresh worktrees.

**Do not build in that worktree.** Either get Carl's answer and refresh it, or cut a fresh branch
off the wave tip:

```bash
cd /Users/chm/dev/myClick
git fetch origin integ/light-table-wave-july
git worktree add /Users/chm/dev/myClick/.claude/worktrees/<yours> \
  -b <fix|feat|chore|docs>/<name> origin/integ/light-table-wave-july
cd /Users/chm/dev/myClick/.claude/worktrees/<yours>
git reset --hard origin/integ/light-table-wave-july   # mandatory, see below
```

The `reset --hard` is **not optional**. `git worktree add` can resolve a stale *local* branch ref
instead of the remote one. This has bitten this project before. Always confirm with
`git log --oneline -1` that you are where you think you are.

**The shared local checkout is roughly 400 commits stale** — its local `staging` sits in early
July. Always `git fetch` and read from `origin/<branch>`, never from a local ref. An agent this
session got materially wrong answers by reading a local copy of a file that was 241 lines behind.

**Video and Live Photo capture do not exist on `staging` at all** — no asset writer, no Live
Photo output. All of it lives on the integration wave and has not reached `staging` yet. If you
investigate video behaviour against `staging` or `main` you will conclude, wrongly, that the
feature is absent. Read the wave.

The good news, established this session: the untouched original of every photo, clip and import
is sealed encrypted in the on-device "pocket" and kept until the photo is published or discarded.
So the app can always re-derive a corrected render from a true source. That is the foundation the
remaining work stands on.

---

## 4. What happened in this session

Read this — several conclusions reverse earlier ones, and the reversals matter.

**It started as a merge-and-test session.** A prior handover said three verified branches were
waiting to merge, and asked for a device test sequence.

**A design question turned into a live privacy leak.** Carl asked for a capability: on a Live
Photo, blurring a face should also blur it in the moving part, with the same behaviour extended
to plain video. Investigating it found that on a Live Photo the Blur control *is* reachable and
*does* work — but it rewrites only the still. Nothing in the review screens ever asks the video
renderer to redo anything. So the movie keeps the old state.

Worse: if the user scrubs to pick a different key frame — a shipped, wired feature — develop
pulls the still *out of the movie*, and the blur vanishes from **both** halves. **Carl reproduced
this on his device.** A face he deliberately obscured was written unobscured into Apple Photos,
across the one-way boundary. That is the exact failure the product exists to prevent.

**A second, worse hole was found underneath it.** When a clip records, iOS writes the raw
unobscured movie to a temp file first. Cleanup was best-effort on the happy path only. A crash,
an out-of-memory kill or a dead battery in that window stranded a **cleartext** unobscured movie
of real children on disk, with nothing recording that it existed and nothing that would ever look
for it. The protocol required a durable journal to prevent exactly this. It had been specified and
never built. **The fix already existed on an unmerged branch** — one of the three the handover
had asked to merge hours earlier. It is now merged.

**A false limitation was reported to Carl, and he rejected it correctly.** He was told unblur on
a Live Photo was permanently impossible because no unobscured source existed. He refused to
accept it and asked how photos worked. He was right: photos keep an encrypted original precisely
so a missed face can be corrected, and ADR-0034 §2.4 (accepted 2026-07-08) had already decided
this. The Live Photo *movie* was already retained too. Only the **key still** was broken — it
stored the already-blurred preview frame in the slot that should hold a pristine original.

**The cause of that false limitation was a stale sentence in `CLAUDE.md`**, which collapsed two
distinct lanes — a scratch lane lasting seconds, and a pocket lane lasting until the user decides
— into one, and read as though the pocket lane did not exist.

**Chasing that sentence uncovered a commercially serious problem.** The documents told schools
that imported originals are never kept. They are: Mode B import calls the identical seal function
the camera calls. The claim appeared in the founding brief twice — once inside the POPIA legal
argument — in the school pitch table, in `CLAUDE.md`, and in an ADR that certified it as a checked
no-op it had never checked. The importer's own header comment had been honest since the day it
shipped; the documents never caught up.

**Five documents were corrected on `main` today.** More were still in flight when this was
written — see §6.

---

## 5. Decisions Carl made — binding, do not reopen

| # | Decision |
|---|---|
| 1 | **Manual blur boxes must also reach the movie.** Same class of leak; in scope. |
| 2 | **Apply must MERGE with still-side edits**, never clobber them. |
| 3 | **Pending toggles are DISCARDED when the app closes.** The safe state is the resting state. |
| 4 | **Blur is always allowed. Reveal is allowed ONLY for a face that matched an enrolled person**, refused for unknown faces, with the reason shown — never a silent dead control. |
| 5 | **A published item must not remain on the Light Table at all.** Editing an already-developed clip is a state that must not exist. |
| 6 | **Apply is PER-ITEM**, not per-batch. |
| 7 | **Stills adopt the same Apply gate.** Note: the "free undo" upside originally claimed for this is **not free** — the undo system has no concept of a face change and adding one needs its own funding. |
| 8 | **Keep the encrypted original for photos, same as video, and update the docs to match.** What is given up: the claim "the original is never a file". What survives intact: "no recoverable cleartext original ever persists". |
| 9 | **He wants audio.** Restore it — do not remove the microphone permission or the toggle. See OCD63. |

### Still un-answered by Carl

- Whether to refresh the stale wave branch onto the integration branch tip (asked at session start).
- Whether to merge the two remaining verified branches (below).
- **Permission for a device build.** Asked, not yet answered. Never install to his phone without
  explicit per-session permission.

---

## 6. Current state — landed, in flight, open

### Landed

- **`fix/fullres-still-and-scratch-journal` merged into the wave** at `6de4ed61`. Two commits: a
  real full-resolution still at the Live Photo shutter, and the durable scratch journal.
- **Post-merge verification: PASS.** 3,174 executed, 2 failures, both already in the baseline, no
  new failures. The new `CaptureScratchJournalTests` ran — 11 tests, all passed.
- **Five documents corrected on `main`**: `CLAUDE.md` (twice — `d0d6171f`, `935a6c96`), the
  founding brief and copy guide (`0a57eb0c`), ADR-0005 and ADR-0026 (`5651fc2c`), and the
  disk-lifecycle diagram (`1a160f77`).

### The document corpus is now corrected — all of it landed

Every correction completed. The claim is retired across the whole document set:

| Commit | Repo | What |
|---|---|---|
| `0964737` | **`myclick-protocol`** | The **public normative spec**. Retention is now documented as uniform across ingest paths; the Mode B "no copy" claim is withdrawn by name in a dated note. Thirteen further occurrences found and fixed beyond the four briefed. |
| `047c5edc` | `myClick` | `v1-ux-spec.md` (including two acceptance criteria that asserted an invariant the build violates), ADR-0026's remaining sentences, two Library diagrams, `implementation-plan.md`, and the ADR-0026 Library card. |
| `1a160f77`, `0a57eb0c`, `5651fc2c`, `935a6c96`, `d0d6171f` | `myClick` | `CLAUDE.md`, the founding brief, the copy guide, ADR-0005, ADR-0026's top-of-file note, the disk-lifecycle diagram. |

If you want to re-verify:
```bash
cd /Users/chm/dev/myClick && git fetch origin main
git grep -n -i -E "never touch|never a file|never keeps|never retained|never persists" \
  origin/main -- '*.md' '*.html'
```

**Everything that survives that grep was classified and deliberately left.** Two categories: claims
about **biometrics or the roster**, which are genuinely memory-only and true — stranger embeddings
(this one underpins the POPIA s.11 argument), enrolment frames and quality snapshots, the decrypted
roster — and **dated historical records**, where correcting them would falsify the record. Do not
"finish the job" by editing those.

**Critical when sweeping:** some memory-only claims are **TRUE and must not be "corrected"** —
stranger embeddings (this one underpins the POPIA s.11 legal argument), enrolment frames and
quality snapshots, and the decrypted roster. Only claims about **source originals** — the photo
or video itself — are in scope. Dated historical records (`docs/HANDOVER.md`, anything under
`docs/handovers/`, dated spike designs, ADR-0004's Context section) are deliberately left alone;
correcting them would falsify the record.

### Still unmerged

| Branch | SHA | Note |
|---|---|---|
| `fix/loupe-keyphoto-prompt` | `2e42cbcc` | Relevant — it changes the key-photo scrub, one leg of the reproduced leak. |
| `fix/stream-bucket-axis` | `b7dc3bda` | Independent. |

Both were described as built, tested and baseline-clean by the prior handover. Carl has not
cleared them. **Ask before merging.**

---

## 7. The stack — every open item

Full text via `stack-list` (§2). Summary, most urgent first:

| id | conf | what it is |
|---|---|---|
| **OCD55** | 95% | **The reproduced leak.** Live Photo blur vanishes on develop after a key-photo scrub. Confirmed on device by Carl, build 1996. |
| **OCD58** | 95% | Cleartext original stranded on crash. **Fix merged** at `6de4ed61`; see OCD61 for what is still missing. |
| **OCD61** | — | **The journal fix is only half-covered.** The 11 passing tests exercise the journal in isolation; its wiring into the capture path — register-before-record fail-closed, and destroy-after-seal — has **zero** coverage, despite a seam built for exactly that. Separately, launch reconciliation is a knowing partial implementation of PROTOCOL §8.4: it logs a fault and **continues** where the spec requires blocking every media surface. |
| **OCD60** | — | **The school-facing claim is false.** Documents corrected today, but the technical residue remains: the Files picker (`asCopy: true`) leaves app-owned copies of every picked original that nothing ever deletes — outside the per-file key, the journal and the shred. The corrected claim is not honest until that is fixed. |
| **OCD52** | 88% | The Apply capability itself. All of Carl's intent gaps are closed. Blocked on OCD54. |
| **OCD54** | — | **Mandatory prerequisite to OCD52.** Nothing in the app can ask whether a video is mid-render. Wiring a re-render as OCD52 requires leaves the item in a state the existing guard does not cover, opening a path where a stale, less-obscured movie reaches Apple Photos. |
| **OCD56** | 90% | The shred at the leak boundary swallows its own errors (`try?`). Fail-open at the most sensitive point. Plus two stranded-item edges. |
| **OCD57** | — | A second, **unmeasured** coverage leak. The poster is obscured twice (live preview + timeline), the movie only once. Where they disagree, scrubbing can reduce coverage with no user edit at all. Needs a measurement before a severity can be assigned. |
| **OCD59** | — | The capture-doctrine reconciliation. Carl's decision 8. Largely executed; verify the in-flight work landed. |
| **OCD53** | — | House style for deep-link approval cards, modelled on Apple's passkey sheet — white card over the dimmed black app. Carl wants one reusable component for every inbound deep-link approval. |
| **OCD62** | — | **Two false iOS permission strings, shipped and Apple-reviewed.** See below — this is the only instance of the retired claim with a real user in front of it. |
| **OCD63** | — | **Audio is stranded on the other wave.** Carl has decided he wants it. A fork-and-miss, not a missing feature — see below. |

### OCD62 — the permission strings. Read this one properly.

Found by the corpus sweep, then verified by direct inspection on `origin/staging`,
`origin/integ/light-table-wave-july` **and** `origin/main`. In `ios/project.yml`:

```
NSPhotoLibraryAddUsageDescription: "MyClick saves the obscured photo to your library.
                                    The original is never written to disk."
NSMicrophoneUsageDescription:      "MyClick uses the microphone only when you switch the mic
                                    on to record sound with a video. ..."
```

The first is the retired claim, live in the system dialog a user reads at the exact moment they
grant Photos access. Every document has now been corrected; this string has not.

The second is false in a different way: **the app adds no audio input to the recorder at all** —
a single video-only `AVAssetWriterInput`. So myClick requests microphone permission for a
capability that does not exist, and the shipped mic toggle claims a record-capable audio session
that interrupts the user's music and captures nothing. Requesting an unused permission is also an
App Store review exposure.

Suggested replacement for the first, in the founder voice and consistent with the copy guide's
adopted line: *"MyClick saves the obscured photo to your library. The original is never readable
on disk, and never leaves your phone."* The second needs Carl's decision — the honest fix is
either to remove the microphone permission and its toggle, or to build the audio capture the copy
already promises.

This is **code, not docs** — it needs a `fix/` branch off the integration wave, not `main`.
Traceable origin: the string was first written in
`docs/superpowers/specs/2026-05-28-recognition-spike.md:1118` and propagated from there into
shipped code.

**The microphone half of OCD62 is answered by OCD63 below.** Carl has decided he wants audio, so
the fix is to restore the feature, not to remove the permission. Do not delete the toggle.

### OCD63 — audio. Carl was right; the earlier finding was too broad.

**Carl's decision: he wants audio. Build it.** He also said he had tested audio working and was
surprised to be told it did not exist. **He was correct, and this is worth understanding before
you touch anything**, because the obvious reading of the code is misleading.

**Verified by direct inspection, not inherited from a report:**

- `origin/integ/light-table-wave-july` — the wave you are on — has **no microphone capture at
  all**. No `AVCaptureDevice.default(for: .audio)` anywhere under `ios/`.
- `origin/integ/stream-wave-2` — a **different** integration wave — has the full recording half:
  permission handling at `CameraSession.swift:435`, the device at `:499`, the input at `:1595`,
  and permission again in `ViewfinderModel.swift:1176`.
- The feature is `origin/feat/video-audio-o2`, three commits: `7447698c` (mic-on capture plus
  render audio passthrough), `65bfc548` (match the AAC sample rate to the mic, fail loud on empty
  audio), `3169c2b9` (unstick the mic-on render via composition mux).

**What happened — a fork-and-miss, not a deletion.** The two waves forked on 8 July. The audio
work landed on `stream-wave-2` on 9 July, one day too late to be inherited. On 10 July the video
work was re-landed onto the light-table wave as a single **flattened** commit rather than a merge.
That commit brought across every part of the app that *consumes* an audio track — confirmed
present in `VideoRenderWorker.swift`, `LivePhotoPairing.swift`, `StreamVideoTrimmer.swift` and
`StreamVideoWire.swift` — and simultaneously re-introduced a stale "video-only, no audio, TODO"
comment.

So this wave has the entire **receiving** half of audio installed and idle, waiting for a track
that never arrives. Nothing was reverted; there is no revert commit anywhere. But from Carl's
seat it is a regression: the build he tested had sound and the build he has now does not.

**Porting it — the traps, in order:**

1. **Expect a manual re-apply, not a clean cherry-pick.** The clip recorder gained resolution and
   bitrate capping on the light-table wave after the fork, in the exact function the audio patch
   modifies. The edits collide and need reconciling by hand.
2. **Bring both follow-up fixes, not just the feature commit.** Without `3169c2b9` the obscuring
   re-render **hangs** when an audio track is present. Without `65bfc548` the track is written at
   44.1 kHz against a 48 kHz microphone and comes out **present but silent** — the worst failure
   mode, because it looks like it worked.
3. **Re-render passthrough is already correct here** — it copies the source audio untouched rather
   than re-encoding. Do not rebuild it.
4. **Add real permission handling.** This wave requests no microphone permission at all, yet
   activates a record-capable audio session. The ported code has the full ask-and-revert flow.

**Also owed, and not on any branch:** the `Audio: ON - mind surroundings` viewfinder disclosure
banner promised in the founding brief, and putting the founder-approved line *"We hide faces, not
voices"* on an in-app surface rather than only in a document.

**One unverified claim — do not repeat it as fact.** An earlier report said turning the mic on
interrupts the user's music. The code passes `mixWithOthers` specifically to avoid that, but an
adjacent comment asserts the opposite and nobody has checked on a device. It is a two-minute test
and it decides whether users need a warning.

**The wider lesson for whoever reads this:** the earlier "no audio anywhere" finding was accurate
line-for-line about this wave and wrong as a statement about the app. This repository has multiple
live integration waves, and a claim verified on one of them is not a claim about the product.
Always name the branch you checked.

### Two findings with no stack item, raised to Carl and not yet actioned

- **The app records no audio at all** — no audio input is ever added to the recorder. But there
  is a shipped microphone toggle that claims a record-capable audio session, so turning it on
  interrupts the user's music and captures nothing. The approved public copy meanwhile promises
  "we hide faces, not voices".
- **ADR-0034 §2.9 over-promises** that the Live Photo key still matches a normal photo's quality.
  The merged full-res change should now satisfy it; confirm rather than assume.

---

## 8. Next steps, in order

1. **Fix the two permission strings (OCD62).** Smallest item here and the only one with a real
   user in front of it. The Photos string needs the wording above; the microphone one needs
   Carl's call first, because the honest fix is either removing a permission and its toggle or
   building the feature the copy promises.
2. **Ask Carl for a device build.** The wave is green and safe to test, but two things in the
   merge have **zero** device evidence and only he can close them:
   - **Front-camera Live Photo capture.** The merge deleted a function that flipped the mirrored
     selfie preview. That deletion is correct — the still now comes from the photo hardware
     un-mirrored, so a flip would reintroduce the bug — and the replacement coverage is stronger.
     But it is all synthetic fixtures with no camera, and **Carl's earlier passing verdict on
     front-camera rows validated a mechanism that no longer exists.** It does not transfer.
   - **Live capture frame integrity in the first ~100–200 ms.** Taking a full-resolution still
     while the clip recorder runs may cost frames. The code's own comment
     (`ios/MyClick/Viewfinder/ViewfinderModel.swift`, on `captureLivePhoto()`) says plainly that
     nobody has measured it on device. No simulator test can.
3. **Close OCD61** — the journal's integration coverage. This is the privacy-critical half of a
   fix already merged, and it is small: the injection seam already exists.
4. **Fix the Mode B picker residue (OCD60)** so the corrected school-facing claim is true on the
   day it is published rather than aspirational.
5. **Then OCD54, then OCD52** — the interlock before the Apply capability, in that order. Do not
   invert them; building Apply first opens the leak the interlock exists to prevent.

Ask Carl before starting anything below the line he has already cleared. He has approved the
Apply capability and the doctrine correction. He has **not** approved a device build, the two
remaining merges, or the branch refresh.

---

## 9. Rules that will bite you

**Never judge a test run by exit status.** A piped `xcodebuild` reports success on failure. This
fired live in this session's verification run: the log read `** TEST FAILED **`, the raw status
was 65, and the wrapper reported 0. Always judge with the baseline tool:

```bash
python3 <(git show origin/main:scripts/test-baseline.py) check --log <run.log>
```

**Known-failing and not yours** — do not chase: the pill hit-test (brittle, diagnosed, annotated
in the baseline) and the Stream video-payload test. The roster-refresh test is a load-sensitive
flake; it passing is not evidence of a fix.

**Run `xcodegen generate` before any build.** The `.xcodeproj` is generated and git-ignored; a
fresh worktree has none at all. A test file present but not in the target silently runs zero
tests, which reads as success.

**The build number regenerates** from commit count. If it conflicts on a merge, regenerate it —
never hand-resolve the number, and never commit conflict markers.

**Doc comments in this codebase lie, in both directions.** Several were found this session
asserting the opposite of what the code does, including one that was *pessimistic* — claiming an
unobscured full-resolution still was on disk when it was not. Trust the code path, not the
comment, and fix the comment when you touch the code.

**Concurrent builds collide on `build.db`.** That reads as a build failure and is not one. Wait
and retry.

**Simulator is iPhone 17 Pro.** Never install to Carl's phone without explicit per-session
permission.

**Every new document needs a Library entry** — add one line to `docs/library/library.json` under
the right group, then run `python3 scripts/build-library.py`. Never leave a document orphaned.

**A feature ships its own doctrine updates.** If your change alters a public claim or the
crypto/data-flow contract, those updates land *with* it, not in a later sprint.

---

## 10. Worktrees left behind

Read-only analysis checkouts and agent worktrees created during this session. Safe to remove once
you have what you need — `git worktree remove <path>`, or `git worktree prune` after deleting.

| Path (under `/Users/chm/dev/myClick/.claude/worktrees/`) | What it is |
|---|---|
| `elated-maxwell-133bff` | The registered OCD worktree. **Stale branch** — see §3. |
| `wb-analyse-lp-blur` | Detached read-only at wave tip `fd0dc9fe`. Used by every analysis agent. |
| `wb-analyse-fullres` | Detached read-only at `c32eda80`, the full-res branch. |
| `wb-merge-fullres` | Left by an agent that died mid-stream after pushing. The merge is on the wave. |
| `wb-verify-wave` | The post-merge verification run. Full log path is in that agent's report. |
| `wb-doc-flowb`, `wb-doc-*`, `wb-doc-sweep2`, `wb-doc-handover` | Doc worktrees cut off `main`. |

A worktree sweep will also find `wb-write-*` scratch directories nested inside
`elated-maxwell-133bff` — those are board-write scratch and are safe to prune.
