# Handover — AN workline: baseline merge, duplicate-access-path review, comment audit (2026-07-22)

Written for an agent picking this up in a **different toolset (Cursor)**, with none of the
originating conversation. Everything needed is in this document or reachable with plain
`git`/`gh` plus the board script. Where a command is given, run it verbatim.

## Table of contents

1. [Orientation](#1-orientation)
2. [The wave board and this workline](#2-the-wave-board-and-this-workline)
3. [Current state, verified](#3-current-state-verified)
4. [What this session did](#4-what-this-session-did)
5. [Decisions waiting on Carl](#5-decisions-waiting-on-carl)
6. [The stack](#6-the-stack)
7. [The device test list](#7-the-device-test-list)
8. [Next steps, in order](#8-next-steps-in-order)
9. [Gotchas that will cost you hours](#9-gotchas-that-will-cost-you-hours)
10. [Worktrees left behind](#10-worktrees-left-behind)

---

## 1. Orientation

**myClick** is a native iOS camera app (Swift + SwiftUI). On-device face recognition keeps
consented people visible and obscures every other face. **Privacy is the product** — when a
trade-off appears, the answer is the one that leaks less; failures are loud, never silent.

Three repositories: `myClick` (`/Users/chm/dev/myClick`, private working repo — app, docs,
ADRs, Supabase migrations), `myclick-ios` (public mirror, untouched here), and
`myclick-protocol` (`/Users/chm/dev/myclick-protocol`, **public** normative crypto/data-flow
spec `PROTOCOL.md`).

Two branch flows, non-negotiable: **documents commit direct to `main`** (via a worktree off
main, plus a Library entry in `docs/library/library.json` + `python3 scripts/build-library.py`);
**app code branches off and merges back into the active integration wave**, never `main`.

Carl-Hein Mostert is the founder — capable, non-technical. Plain-English story, lead with the
answer, anything he must decide in ONE numbered list. **Do not file GitHub issues**; findings
come back to him in conversation as stack items. Never install to his phone without explicit
per-session permission. Read `CLAUDE.md` at the repo root before anything else.

## 2. The wave board and this workline

Board JSON lives on `main`; drive it only with the script (never hand-edit, writes are SERIAL —
two concurrent `update-row` calls clobber silently):

```bash
python3 <(git -C /Users/chm/dev/myClick show origin/main:scripts/waveboard.py) read
python3 <(git -C /Users/chm/dev/myClick show origin/main:scripts/waveboard.py) stack-list --branch fix/photos-permission-string
```

| Field | Value |
|---|---|
| Wave | `light-table-wave-july`, integration branch `integ/light-table-wave-july` |
| Workline | **AN**, head branch `fix/photos-permission-string` |
| Row status | `Handover` (this doc is the pickup brief) |
| Registered worktree | `/Users/chm/dev/myClick/.claude/worktrees/wb-baseline-photos-perm` |
| Member branches | mode-b-picker-residue, render-temp-reaper-coverage, band-scrub-keyphoto-autocommit, gate-school-narrowing-recipient-principal, review-constants-consolidation — **all merged** |

AN absorbed the continuation of the two 2026-07-21 handovers (OCD: Live Photo retention/leak;
AK: phone A-to-B). Both were validated against the code before anything merged; the OCD row
notes record the cross-reference.

## 3. Current state, verified

Every figure checked with a command at write time. The wave moves; re-verify before acting.

| | Value |
|---|---|
| Wave tip | **`7e6fab89`** — two merge rounds this session (`a3bdd6cb` → `59909826` → `7e6fab89`) |
| Round-2 full suite | **baseline-clean**: 3228 executed / 1 skipped / 2 failures, both the known pair by name (FloatingToolPillHitTests glass-padding, StreamViewModelCacheTests videoPayload). Log `/private/tmp/claude-501/an-r2-run.log`; judge only with `python3 <(git show origin/main:scripts/test-baseline.py) check --log <log>` |
| Protocol repo `main` | `74d223e` — Files-picker copy bounded normatively (§8), second correction after `0964737` |
| myClick `main` | moving (board commits); carries ADR-0038 third bridge (`035065ef`), the review report (`439596b2`), and this handover + the partial audit findings |
| Staging DB (`gjwsgizrruxhviuffhqj`) | **owes** migrations 0085, 0091, 0092 AND a canonical-function re-apply (picks up the SB1 gate fix). Writes only with Carl's word |
| Production (`wmfunnzchykqkkeuqmev`) | never write; still has the `get_my_clicks_hub_revision` anon exposure; 0089 must travel with any promotion |
| Device build | stale (~2020 on the phones; board's `deviceBuild` field says 1566 — wronger still). Fresh build owed from `7e6fab89`, **install needs Carl's explicit permission** |
| API budget | the Claude weekly limit tripped 2026-07-22 early a.m.; resets **Thu 2026-07-24 06:00 SAST**. Sub-agent fan-outs before then will die mid-flight |

## 4. What this session did

**Merged to the wave, two verified rounds, eight branches:**

| Branch | Closes |
|---|---|
| `fix/photos-permission-string` | OCD62 Photos dialog string + OCD61 journal wiring tests (3/3) |
| `fix/loupe-keyphoto-prompt` | OCD46 — scrub parks; explicit Make Key Photo / Reset prompt |
| `fix/stream-bucket-axis` | OCD48 — bucket caption vs highlight on one axis |
| `fix/mode-b-picker-residue` | OCD60 core — Files-picker copies claimed/protected/deleted/swept (PROTOCOL first) |
| `fix/render-temp-reaper-coverage` | review DUPC-1/2 — decrypted render + develop temps under the one reaper |
| `fix/band-scrub-keyphoto-autocommit` | review UI2S-1 — the OCD55 zero-intent trigger removed |
| `fix/gate-school-narrowing-recipient-principal` | review SB1 — gate narrowing evaluates the RECIPIENT (canonical-file edit per ADR-0050, red/green-proven on a local stack) |
| `fix/review-constants-consolidation` | review DUPC-3/5/7/8 — four duplicated constants single-sourced, each mutation-proven |

**Docs/spec:** ADR-0038 now records the AK10 join-window gate as its third bridge (migration
0086's pointer was false); PROTOCOL §8 corrected (the "no clear source file" claim was false
for Files ingest); the corpus grep for the retired retention claim is clean.

**The duplicate-access-path review** (Carl's request): 34 findings across six dimensions, each
tried by two adversarial verifiers; 33 confirmed (6 high / 21 medium / 5 low / 1 refuted).
Durable report: `docs/reviews/2026-07-21-duplicate-access-path-review.md` (Library, Process &
archive). Confidence-classified against Carl's ">95% builds" bar: five cleared and ARE the
last four merged branches above; **twelve sit at exactly 95** (held, mostly
verification-only gaps); the rest hold below with typed gaps.

**The comment audit** (Carl's request, interrupted): 4 of 8 chunks completed —
Camera+Viewfinder (12 stale comments, ZERO comment-hides-a-bug in the capture pipeline),
Review L–Z (23 stale, both REVEALS-BUG hits were already-tracked OCD56/UI2S-2), edge
functions + migrations flag pass (which found a REAL bug — see AN26 below), and canonical SQL + scripts + workflows (28 findings — including TWO APPLY-ABORT defects: publish_stream_blob.sql and _enqueue_approval_notification_for_admins.sql carry grant/comment statements targeting DROPPED signatures, so a canonical re-apply errors out on any post-0066/0077 database; also the sync_stream_subscription owner_id steal confirming DUP-2 as a live bug, the republish path never enqueueing its predecessor's R2 byte-delete, a dead hashFiles gate in migration-function-diff.yml, and a reconciliation note that SB8's target IS is_admin-gated — empty-set rather than fail-loud, so SB8 is likely overstated). All completed
findings with replacement text: `docs/reviews/2026-07-22-comment-audit-partial-findings.md`.
Chunks killed by the limit: Review A–K, StreamingUI, Clicks+Roster+Notifications+extensions,
Store+Crypto+ModeB+root.

**Two build agents stalled overnight and left MUTATED trees** (their mutation-guard state,
auto-commit restored / prefix removed). Both were caught, restored, re-proven green, and
committed by the orchestrator. The lesson is in §9.

## 5. Decisions waiting on Carl

Presented to him as a numbered block at session close; unanswered at handover time:

1. **Device build + install** from `7e6fab89` (gates the whole test list).
2. **Staging**: apply 0085, 0091, 0092 + canonical-function re-apply. **WARNING: fix the two apply-abort canonical files FIRST (AN28)** — publish_stream_blob.sql:125/135-136 (7-arg signature dropped by 0077) and _enqueue_approval_notification_for_admins.sql:77 (3-arg dropped by 0066) — or the re-apply errors out mid-directory.
3. **The twelve 95-percenters**: batch-build after the limit resets, or cherry-pick.
4. **UI2S-2** retry-consumption (90%): instant strip-heal removal acceptable? Yes ⇒ buildable.
5. **SB2** (90%): shred must also null outbox wrap copies + purge sent history?
6. **SB3** (88%): person-delete resurrects withheld photos — tombstone revocations (recommended) or shred-on-delete?
7. **Audio port** (OCD63 — Carl already decided he WANTS audio; port from `feat/video-audio-o2`, three commits, traps in the 2026-07-21 OCD handover §OCD63): now or post-baseline.
8. **Protocol repo**: review `protocol/group-key-recipient-wrap-v1` (3 commits); accept/overturn ADR-0051 (its "third bridge" wording is now "fourth" after the ADR-0038 update).
9. **AN8** one-shot historical sweep of pre-fix picker strandings.

Also parked, lower urgency: AK's three copy/UX calls, #757 ordinal 0065 re-scope, the
migration-ledger dual version format.

## 6. The stack

`stack-list --branch fix/photos-permission-string` is the source of truth. Shape at handover:
**built awaiting device verdicts:** AN1 (merge package), AN3 (picker residue), AN12 (band
look-only), AN16 (SB1 gate), AN21 (render reaper). **Open, key items:** AN2 (OCD55 full fix —
blocked on OCD54 interlock then OCD52 Apply), AN4 (audio port), AN15/AN17/AN18 (review highs
at 90/90/88, gaps typed above), AN19/AN20 (review medium/low umbrellas → report doc),
AN24 (comment-audit resumption — the chunk briefs are reproducible from its text), AN25
(dead code: `ViewfinderModel.lastThumbnail`, `CameraStatusStrip`), AN26 (**edge-fn bug**:
`stream-blob-url` compares `error.code` to `no_data_found` but PostgREST sends `P0002` —
dead 404 branch, missing blob reads as "Couldn't decrypt"; fix is one comparison), AN27
(`stream-blob-shred` missing `verify_jwt=false` in config.toml — silent drain-stall trap).
The OCD workline's stack (`fix/video-face-marker-tracking`) still holds its own built items
awaiting the same device pass.

## 7. The device test list

Blocked on decision 1. One phone: (1) AN-T1 Photos dialog wording on fresh install; (2) AN-T4
loupe prompt + chrome spacing, portrait+landscape; (3) AN-T6 strip scrub is look-only through
develop; (4) the OCD55 recipe — blur, scrub, develop, play in Photos — now only reachable via
explicit Make Key Photo; (5) AN-T5 bucket coherence at depth + after a fling; (6) AN-T3 Files
import full + cancelled batches behave; (7) camera-permission revoked → Open-Settings state
(unblocks OCD-T14/15/16); (8) video transport live without paging away, loupe open/close keeps
strip transport; (9) AK2 hub "Checking"; (10) AK8 delete confirms both paths; (11) AK9 retract
capsule outside the panel; (12) AK7 co-guardian inbox + badge. Two phones: (13) AK-T1..T3
join-window with a genuinely pre-admission blob (the gate has never excluded a real one);
(14) #893 co-guardian key material — does B's camera recognise A's child; (15) SB1 school poke
narrowing (needs decision 2 first).

## 8. Next steps, in order

1. Get answers to decisions 1 and 2; cut + install the build; walk the test list, recording
   verdicts on the board (`update-row --test "AN-T4:Pass"` etc.) and flipping stack items to
   `verified`.
2. After the limit resets (or in a toolset with headroom): resume the comment audit per AN24 —
   re-run the four dead chunks + confirm the canonical-SQL chunk, then ONE fixer branch
   applying every STALE replacement from `docs/reviews/2026-07-22-comment-audit-partial-findings.md`
   plus the new chunk output (compile + narrow tests; comment-only edits, REVEALS-BUG items go
   to the stack, never silently "fixed" into comments).
3. Quick wins independent of Carl: AN26 (P0002 comparison + its two stale comment sites) and
   AN27 (config.toml block) — small `fix/` branches off the wave; deploy stays Carl-gated.
4. As decisions land: the 95-batch (3), UI2S-2 (4), SB2 (5), SB3 (6), audio (7).
5. Keep the two public-repo tasks visible: protocol wrap-branch review and ADR-0051 (8).

## 9. Gotchas that will cost you hours

- **Agents stall and leave MUTATION-GUARD state in the tree.** Two did, overnight. Before
  committing any agent worktree: `grep -rn "MUTATION GUARD" ios/` and diff-read the
  load-bearing lines. The mutation runs prove the tests bite; the tree must be RESTORED.
- **Never judge a test run by exit status or counts.** Baseline tool only; failing SET by
  name. Executed totals drift for unrelated reasons (3103 → 3205 → 3228 across three green runs).
- **Simulator bootstrap flake**: "Early unexpected exit … before establishing connection" =
  retry once, not a failure. Known load flakes: #894, and
  `ViewfinderModelTests.test_surfaceDeactivation_cancelsTheRetryChain` (passed in isolation
  this session) — same family.
- **`xcodegen generate` before any build**; the `.xcodeproj` is generated and git-ignored.
  Build number stamps at xcodegen time from commit count; never hand-resolve, never commit the
  BuildInfo/BuildNumber/PendingChanges churn.
- **Board writes are serial**; each call fetches + commits to main (~20-60 s). A batch of five
  in one shell line WILL time out — run them one at a time.
- **ADR-0050 canonical function files**: a function fix is a canonical-file edit in place, NOT
  a new migration (deploy re-applies the directory; `[db.seed] sql_paths` covers fresh DBs).
  Byte-compare the canonical file against the latest migration definition BEFORE editing. The
  CI SQL workflow does NOT yet apply canonical files (tracked, AN23) — tests must `\i` the
  canonical file inside their own transaction, as the SB1 test does.
- **`supabase db reset` cannot complete this chain** (0072/0075/0089 replay breaks; 0092
  documents them). The local stack `supabase_db_myclick` was running and usable via
  `docker exec psql` for red/green — transactional, rolled back.
- **Local checkouts lie.** The protocol repo's working tree sits on an unrelated branch — read
  `origin/main` via `git show`. Same for ADRs from code worktrees.
- Two heavy simulator builds max, own worktree + own derived-data path each; a locked
  `build.db` is contention, not failure.

## 10. Worktrees left behind

All under `/Users/chm/dev/myClick/.claude/worktrees/` unless noted. Safe to remove once
verified merged (`git worktree remove <path>`): `an-merge-candidate` (the merged tip, pushed),
`wb-review-dupes` (detached read-only at 61d1c909), `loupe-keyphoto-prompt`,
`stream-bucket-axis`, `mode-b-picker-residue`, `render-temp-reaper`, `band-scrub-keyphoto`,
`sb1-gate-principal`, `review-constants`, `wb-baseline-photos-perm` (the registered AN
worktree — keep until the row closes). `/Users/chm/dev/myclick-handover-doc` is a `main`
checkout used for doc commits. The 2026-07-21 handovers' worktree table still applies for
older leftovers (`elated-maxwell-133bff` etc.).

---

*Written 2026-07-22 at handover of the AN workline. Every state figure was verified with a
command at write time; the wave moves several times a day — re-check anything load-bearing.*
