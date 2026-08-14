# Handover — wave AK, on the light-table integration branch (2026-07-21)

Written for an agent working in a **different toolset** (Cursor or similar) that does not have
this session's skills, memory files, or MCP connections. Everything needed is either in this
document or reachable with plain `git` and `gh`.

## Table of contents

1. [Read this first](#read-this-first)
2. [Where the work lives](#where-the-work-lives)
3. [The wave board](#the-wave-board)
4. [Current state, verified](#current-state-verified)
5. [What shipped today](#what-shipped-today)
6. [Database state — applied is not the same as merged](#database-state--applied-is-not-the-same-as-merged)
7. [Decisions waiting on Carl](#decisions-waiting-on-carl)
8. [Next steps, in order](#next-steps-in-order)
9. [Gotchas that will cost you hours](#gotchas-that-will-cost-you-hours)
10. [House rules that bite](#house-rules-that-bite)

---

## Read this first

**myClick** is a native iOS camera app. On-device face recognition keeps consented people
visible and obscures every other face. Privacy is the product, so the crypto and consent paths
are not ordinary code — a wrong change there is a real-world harm, not a bug.

Before doing anything, read `CLAUDE.md` at the repo root. It is the project instruction file and
it overrides general habits.

The theme of the day's work, which explains most of what follows: **this repo has a recurring
defect class where a database function silently loses behaviour.** Four confirmed instances.
Migrations are append-only files, so a git diff of a migration PR shows only *added* lines —
git can never show you what a migration deleted, because from git's point of view nothing was
deleted, a file was added. The deletion happens inside the database at apply time, where nobody
looks. Most of today's structural work exists to make those deletions visible.

## Where the work lives

Three repositories:

| Repo | Path | What it is |
| --- | --- | --- |
| `myClick` | `/Users/chm/dev/myClick` | Private working repo. iOS app, Supabase migrations, docs. |
| `myclick-ios` | — | Public code mirror. Not touched in this work. |
| `myclick-protocol` | `/Users/chm/dev/myclick-protocol` | **Public** repo holding `PROTOCOL.md`, the cryptographic contract. |

Sessions work in **git worktrees**, not in the shared checkout. `/Users/chm/dev/myClick` is
Carl's own checkout — do not switch its branch or reset it. Create your own:

```bash
git -C /Users/chm/dev/myClick fetch origin -q
git -C /Users/chm/dev/myClick worktree add /Users/chm/dev/myclick-<yourname> -b <branch> origin/integ/light-table-wave-july
```

Always use `git -C <path>`. Never `cd` into a repo inside a compound shell command — a `cd`
that fails silently runs the next command in the wrong repository. That happened today and
reset Carl's checkout.

**Branches:** code branches off *and* back into the active integration wave (below). Documents
commit **direct to `main`** — never to a code branch, never via PR.

## The wave board

A JSON registry tracking every active wave. It lives on `main` at
`docs/engineering/integration-wave-board.json`, with a viewer at
`docs/engineering/wave-board-viewer.html`. Never hand-edit the JSON; drive it with the script.

```bash
# read the whole board
python3 <(git -C /Users/chm/dev/myClick show origin/main:scripts/waveboard.py) read

# status of this wave
python3 <(git -C /Users/chm/dev/myClick show origin/main:scripts/waveboard.py) \
  status --worktree "$PWD" --branch feat/phone-a-to-b-testing
```

**This wave is `AK`**, branch `feat/phone-a-to-b-testing`, targeting the integration
branch `integ/light-table-wave-july` (board group `light-table-wave-july`).

The board also carries a per-wave **stack** — the list of items with confidence scores
(`stack-list --branch feat/phone-a-to-b-testing`). Items AK2, AK4, AK7, AK8, AK9 and AK11 were
built today and are marked `built`; each carries in its `gap` field what device test it still
owes. AK6 and AK15 remain `stacked`.

Two traps with the board:

- **The status guard reads the LOCAL branch ref, not `origin/`.** If your local
  `feat/phone-a-to-b-testing` is stale, `baseMismatch` fires spuriously. Fix with
  `git update-ref refs/heads/<branch> origin/<branch>`.
- **Board writes must be serial.** Two concurrent `update-row` calls clobber each other
  silently and both exit 0.

Separately, `docs/wave-status/` on `main` is a **cross-session open-items tracker** —
`wave-status.json` is the source of truth, `viewer.html` renders it. Other waves run
concurrently on the same integration branch; check it before assuming an item is unowned. A handover written
the same day for wave **OCD** sits at
`docs/handovers/2026-07-21-live-photo-retention-and-leak-handover.md`, covering Live Photo
retention and the develop leak — a different wave, same integration branch.

## Current state, verified

Every figure below was checked with a command, not remembered.

| | Value |
| --- | --- |
| Wave tip | `e89e8739` on `integ/light-table-wave-july` |
| Build number at that tip | **2030** (auto-stamped from `git rev-list --count`) |
| Build on Carl's iPhone | **2020** — ten commits behind |
| Wave row status | `In progress`, `baseMismatch: false` |
| Unmerged from today | `chore/canonical-function-files` (see below) |
| Protocol repo | `main` at `53df821`; branch `protocol/group-key-recipient-wrap-v1` is **3 commits ahead, pushed, unmerged** |

Build 2020 is on the phone and **was never launched** — the device was locked at install time.
Carl unlocks and taps; that is not a fault.

## What shipped today

All merged to the wave unless stated.

**Six stack items**

| id | What |
| --- | --- |
| AK2 | My Clicks stopped blaming location for every unavailable Click; added a real "Checking" state while placements load |
| AK4 | Corrected a stale comment claiming invite links open in Safari (they have not since 2026-06-28) |
| AK7 | Co-guardian accept inbox mounted at the top of My Family with an account-scoped badge; it was previously mounted on a retired screen and unreachable |
| AK8 | Person delete now confirms on **both** paths (swipe and button); removed a `try?` that swallowed purge failures |
| AK9 | Restored the consequence-warning capability to the shared pill component, so Retract, Apply brush and Shred all get it from one fix |
| AK11 | Restored the `receive_scope` category default to `join_click`; new peer-Click joiners were silently getting an empty Stream |

**Supporting work**

- Gender-neutral delete confirmation copy.
- Three SQL tests repaired — 20/20 from a cold replay, mutation-proven. Two had been stale for
  three weeks past a deliberate consent-model change (ADR-0018); one had **never** passed.
- Two CI checks: migration ordinal collisions (`scripts/check-migration-ordinals.py`,
  `.github/workflows/migration-hygiene.yml`) and function-redefinition diffing
  (`scripts/migration_function_diff.py`).
- A workflow that finally runs `supabase/tests/` in CI. It lands **red**, deliberately.
- `world_id` foundation: a singleton `world` table, an RPC, a client resolver. ADR-0051, marked
  **Proposed**.

**Documents on `main`:** ADR-0050 (one canonical file per database function) and ADR-0051
(`world_id`). Both registered in the Library (`docs/library/library.json`, rebuilt with
`python3 scripts/build-library.py`).

## Database state — applied is not the same as merged

**This is the section most likely to bite you.**

| Project | Ref | Rule |
| --- | --- | --- |
| Staging | `gjwsgizrruxhviuffhqj` | Writes only with Carl's explicit per-migration authorisation |
| Production | `wmfunnzchykqkkeuqmev` | **Never write.** Read-only at most, and say so if you read |

Migrations are applied **by hand** — via MCP `apply_migration` or the Supabase dashboard. CI
never applies them. If your toolset has no Supabase access, migration application is Carl's job,
not something to work around.

| Migration | On the wave | Applied to staging |
| --- | --- | --- |
| `0088` receive-scope default + backfill | yes | **yes** (3 rows backfilled) |
| `0089` revoke public/anon EXECUTE | yes | **yes** (8 functions closed; zero left exposed) |
| `0090` restore Live Activity burst hygiene | yes | **yes** |
| `0091` world singleton | yes | **no** |
| `0092` home the `private` schema + orphan cron dispatchers | on the unmerged branch | **no** |
| `0085` identity-key no-silent-clobber | yes | **no — pre-existing gap, predates today** |

Production was enumerated read-only today. It has **exactly one** exposed function,
`get_my_clicks_hub_revision`, reachable by `anon` through a direct grant. Production is cleaner
than staging only because it is roughly four weeks behind and never received the migrations that
discarded the other revokes — **so promoting staging forward will carry those exposures unless
`0089` travels with them.**

## Decisions waiting on Carl

1. **Device-test build 2020.** Nine items, listed in the session; the swipe-to-delete and the
   retract warning specifically need a real device.
2. **Merge `chore/canonical-function-files`?** The agent that finished it recommends yes, with
   one caveat it deliberately did not decide: merging makes 146 function files apply on every
   deploy, and one of them can *change behaviour* on a database that resolved migration `0065`'s
   conditional branch to the stub. Staging is not such a database. **Production has not been
   checked.** Confirm production's branch before the first deploy including that directory.
3. **Review the protocol branch** (`protocol/group-key-recipient-wrap-v1`, public, 3 commits).
   It pins three symmetric key-wrap records with context bindings. `main` untouched pending review.
4. **Accept or overturn ADR-0051** (`world_id`), currently *Proposed*. Cheap to overturn now.
5. **Three copy/UX calls:** whether accounts with no photographer rights get location armed;
   how a delete failure reads when the local half already succeeded; whether a co-guardian
   request earns a badge on the home-screen app icon.
6. **Re-scope or close #757** (duplicate ordinal `0065`). Today's evidence says renumbering is
   probably the *wrong* fix — see the gotchas.
7. **The migration ledger's dual version format** — the structural root cause of the worst
   finding of the day. Bigger than a migration; needs its own decision.

## Next steps, in order

1. **Clear the staging deploy gap.** `0085` and `0091` sit unapplied. Applying them also clears
   five of the residual mismatches in the canonical-function verification. Needs Carl's word.
2. **Device-test build 2020**, or cut a fresh build from `e89e8739` first — the wave has moved
   ten commits since, including camera work touching the capture-leak boundary.
3. **Verify the co-guardian key gap (#893).** Accepting a co-guardianship request appears to
   grant *authority* without the *key material* to recognise the child. Unproven. The only test
   that settles it: two real accounts, B requests, A accepts, **does B's camera actually
   recognise A's child?** Reading more code will not answer it.
4. **Fix the two exposures production still has** — one function there, plus `0089` travelling
   with any promotion.
5. **Close the `world_id` break slice.** The client still uses a hardcoded placeholder UUID in
   `ios/MyClick/StreamingUI/Crypto/StreamEnvelopeCrypto.swift`. Because it is a compile-time
   constant it is identical in every build of every deployment, so **staging and production are
   cryptographically one world today.** Repointing it at the resolver invalidates every existing
   publication — that is the destructive pre-production break the spec prescribes, and it must be
   done as a deliberate whole-break slice, not a side effect.
6. **Decide the ledger version-format fix** (item 7 above).

## Gotchas that will cost you hours

Each of these cost real time today.

**Databases and migrations**

1. **`supabase db reset` can never complete this chain.** It re-seeds cluster globals, wiping the
   `supabase_auth_admin` grant that migration `0072` needs, *before* migrations run. Separately,
   `0075` dies with `schema "private" does not exist` and `0089` with `function ... does not
   exist`. Apply the chain explicitly with `psql` instead.
2. **`supabase start` restores a warm volume, skips migrations entirely, and exits 0** — a
   truncated schema under a green run. Assert the database is cold (0 tables, 0 routines in
   `public`) before trusting anything. `supabase stop --no-backup` and delete the
   `supabase_db_myclick` volume first.
3. **The migration ledger's `version` column carries two incompatible formats** — 7 rows with
   bare 4-digit versions, 90 with 14-digit apply-time timestamps whose real number lives in
   `name`. Nothing can tell that bare `0071` and `0068_...` belong to one sequence. **Migration
   number and application order are fully decoupled.** This is how a shipped fix was silently
   reverted: `0068` and `0069` were applied *after* `0071` and carried the original pre-fix
   bodies, and `create or replace` is last-writer-wins. "Applied" does not imply "its effect is
   live."
4. **Never drop-and-recreate a function.** `DROP` discards the ACL and `CREATE` restores
   Postgres' default `EXECUTE TO PUBLIC`. Losing a GRANT fails closed and is noticed in minutes;
   losing a REVOKE **fails open** and survives indefinitely. Use `create or replace`.
5. **Every revoke must name BOTH `public` AND `anon`.** Supabase's bootstrap grants execute to
   `anon` explicitly *and* PostgreSQL defaults to `EXECUTE TO PUBLIC` — two independent routes.
   Two historical migrations each closed one, looked correct in review, and did nothing.
6. **Rebuild a function from its TRUE latest definition.** Grep every migration for *definition*
   sites, not mentions, and take the highest. Copying from a stale base is this repo's signature
   defect.
7. **Assign migration ordinals explicitly when running parallel agents.** Telling each to "take
   the next free one" guarantees a collision — that happened today at `0090`. Highest currently
   is `0092`.
8. **Do not rename a colliding migration to `0065a_`.** The CLI derives the version from the
   leading digits and will **silently skip the migration entirely**.

**iOS builds and tests**

9. **Run `xcodegen generate` from `ios/` first.** The `.xcodeproj` is generated and git-ignored.
10. **Never pass `CODE_SIGNING_ALLOWED=NO`** — it silently runs ZERO tests and reports success.
11. **Compare the SET of failing test names, never counts.** Identical runs of this suite have
    reported anywhere between 2199 and 3006 tests. Two failures are known pre-existing:
    `FloatingToolPillHitTests.test_expandedLightTablePill_glassPaddingHitDoesNotReachPlateProbe`
    and `StreamViewModelCacheTests.test_videoPayload_materializesProtectedPlayableMovie_notPosterImage`.
12. **A locked `XCBuildData/build.db` is contention, not a broken build.** Another build may be
    orphaned and still running. Check `pgrep -fl xcodebuild`, let it finish, read its result.

**Repo layout**

13. **ADRs live on `main`.** A code worktree carries roughly 7 of 51. List with
    `git ls-tree --name-only origin/main docs/adr/` and read with `git show origin/main:<path>`.
    Do not conclude an ADR is missing because it is absent from your branch.
14. **`ios/MyClick/PendingChanges.swift` is a generated file that is nonetheless tracked**, and
    its 30,000-character single lines can never auto-merge. Regenerate it rather than resolving
    by hand. Tracked as #560 — do not gitignore it, that was tried and broke CI.

## House rules that bite

- **No emojis** anywhere: code, comments, commits, docs.
- **Comments track the code.** If you change behaviour, fix the prose describing it. Stale
  comments are the top bug class here — one caused a wrong diagnosis today, and a reverted
  migration silently took its function's comment with it.
- **No silent fallbacks.** Load-bearing features fail loud.
- **No direct DB access from the app.** All reads and writes go through enumerated
  `SECURITY DEFINER` RPCs.
- **Protocol spec first, code second.** Any cryptographic or data-flow change updates
  `PROTOCOL.md` in the protocol repo *before* implementation lands.
- **Documents go direct to `main`**, and every new document needs a line in
  `docs/library/library.json` followed by `python3 scripts/build-library.py`. Never leave a doc
  orphaned.
- **Structurally correct over shortcut.** If you must shortcut, say so explicitly and log it.
- **Never install to Carl's iPhone without explicit per-session permission.**
- **Do not merge to the integration wave without Carl's word.** Feature branches push to
  `origin` for backup; merging is his call.

---

*Written 2026-07-21 at the close of wave AK. Every state figure in this document
was verified with a command at time of writing; re-check anything load-bearing before acting on
it, because the integration branch moves several times a day.*
