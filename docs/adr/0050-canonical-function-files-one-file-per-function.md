# ADR 0050 — One canonical file per database function, edited in place

*Status: Accepted (2026-07-21). [`supabase/migrations/`](../../supabase/migrations/) is append-only, so every change to a SECURITY DEFINER RPC ships as a NEW file carrying `create or replace function`. That command overwrites whatever is live with exactly the text it is handed, and it never complains. A developer who copies a STALE body, edits it and ships it silently deletes every change made to that function since the version they copied. **The class of defect is invisible to code review by construction:** git shows a file being ADDED, so the diff is all green; the removal happens inside the database at apply time, where no reviewer is looking. Normal review works because git paints deletions red — here there are no red lines to paint. It has already cost us real behaviour: `join_click` lost its receive_scope category default when `0063` rebuilt the function from a pre-`0055` base, `0066` faithfully inherited the omission, and a peer Click's whole shared stream looked dead on arrival for every new joiner until `0088` restored it three weeks later; three of six functions lost restrictive EXECUTE grants the same way; and on 2026-07-21 an instruction pointed at `create_click`'s `0055` body when its true latest was `0078`, which would have reverted the purposes feature. **Decision: every function gets ONE canonical file at [`supabase/schema/functions/<name>.sql`](../../supabase/schema/functions/), edited in place.** git then diffs it like any other source file and a dropped line shows up red, in review, before it ships. Migrations keep what they are actually for — tables, columns, types, indexes, policies, and data backfills — and stop being the transport for function bodies. `CREATE OR REPLACE` is naturally idempotent, so the deploy step re-applies every function file every time rather than tracking which ones changed; ordering is handled by applying `language sql` functions after `plpgsql` ones, because only the former resolve their references at creation time. **141 of 143 functions were extracted mechanically and every one was checked against what is ACTUALLY LIVE on staging** (`gjwsgizrruxhviuffhqj`, read-only, via `pg_proc.prosrc`): 73 byte-identical, 12 differing only in reflowed whitespace, 50 differing only in comments the apply path stripped, and **5 quarantined for genuine code drift** — 2 of them simply because migration `0085` has not been applied yet, and **3 because staging is not running what `0071` says it is**: the live-activity burst-hygiene ordering exists in git and is absent from the database, on a migration `schema_migrations` records as applied. That finding is the thesis of this ADR proving itself on the way in. Extraction is itself an instance of the bug being fixed — pick the wrong version and you revert the function, at scale — so the staging comparison is a MANDATORY gate, not a formality, and nothing that fails it is adopted.*

## Table of contents

1. [Context](#1-context)
   - [1.1 Why the defect is invisible](#11-why-the-defect-is-invisible)
   - [1.2 What it has already cost](#12-what-it-has-already-cost)
2. [Decision](#2-decision)
   - [2.1 One file per function, edited in place](#21-one-file-per-function-edited-in-place)
   - [2.2 What stays in migrations](#22-what-stays-in-migrations)
   - [2.3 How deploy applies them](#23-how-deploy-applies-them)
   - [2.4 Ordering and dependencies](#24-ordering-and-dependencies)
   - [2.5 Security posture is carried forward verbatim](#25-security-posture-is-carried-forward-verbatim)
   - [2.6 The staging verification gate](#26-the-staging-verification-gate)
   - [2.7 Interaction with the SQL test suite](#27-interaction-with-the-sql-test-suite)
3. [What the gate found](#3-what-the-gate-found)
4. [Alternatives considered and rejected](#4-alternatives-considered-and-rejected)
5. [Consequences](#5-consequences)
6. [Relates to](#6-relates-to)

## 1. Context

myClick's entire client-facing data surface is `SECURITY DEFINER` RPCs. Tables are deny-all under RLS with zero policies; the only way in is `EXECUTE` on an enumerated function ([`supabase/README.md`](../../supabase/README.md)). That makes the function bodies the authorisation layer, not merely application logic — a lost line in an RPC is a lost access-control rule.

Those bodies are currently versioned as migrations. `supabase/migrations/` is append-only by design: files are numbered, never edited once applied, and replayed in numeric order by `supabase db reset`. For tables that is exactly right — `alter table add column` is a genuine increment, and the folder reads as a history. For functions it is not an increment at all. There is no `alter function ... add line`; the only verb is `create or replace function`, which takes a **complete body** and overwrites whatever is live with it.

So changing one line of a 200-line RPC means pasting all 200 lines into a new file. The correctness of that change depends entirely on the author having pasted the **right 200 lines** — the true-latest definition, which may live several migrations back and is not discoverable from the filename.

### 1.1 Why the defect is invisible

This is the part that matters, and it is a property of the tooling rather than of anyone's care.

Code review catches deletions because **git paints them red**. A reviewer scanning a diff does not need to know the codebase to notice that four lines went missing; the colour does the work. That safety net exists only when the change is expressed as a modification of an existing file.

Here it never is. Every function change is a **new file**, so from git's point of view nothing was removed — a file was added, and the diff is entirely green. The removal is performed later, by Postgres, at apply time, when `create or replace` discards the live body in favour of the supplied one. Nobody reviews that moment. There is no artifact to review.

The result is a defect class with no detection surface anywhere in the pipeline: not in the diff, not in the review, not in an error at apply time (there is none — `create or replace` succeeds happily), and not at runtime (the function still works; it just quietly stopped doing one of the things it used to do).

### 1.2 What it has already cost

- **`join_click` lost its receive_scope category default.** `0055` introduced the rule in both membership-minting RPCs. `0063` needed to add push notifications to `join_click` and issued `CREATE OR REPLACE` over a body copied from the **pre-`0055`** definition (`0017`). The notification code it meant to add landed; the receive_scope code it did not mean to touch vanished. `0066` then correctly based itself on `0063` — the true latest at that moment — and faithfully inherited the omission. Net effect: every new member of a peer Click got `receive_scope = 'mine'` instead of `'all'`, so the shared stream that is the entire point of a symmetric cohort looked empty on arrival. Nothing errored. Repaired only in `0088`, and only because someone went looking.
- **Restrictive EXECUTE grants were lost the same way**, on three of six functions in one batch — a privilege regression rather than a behavioural one, which is worse.
- **A near-miss on 2026-07-21.** A work instruction cited `create_click`'s `0055` body as the base to build on. Its true latest was `0078`. Building on `0055` would have silently reverted the Click-purposes feature.

The repo test at `supabase/tests/0055_receive_scope_category_default.test.sql` asserts precisely the contract `0063` broke, and **fails** against the deployed definition. It has never run in CI — there is no SQL/pgTAP workflow, a known and separately tracked gap. A test nobody runs did not stop the regression shipping twice.

## 2. Decision

### 2.1 One file per function, edited in place

Every database function gets exactly one file, named for it, at `supabase/schema/functions/<name>.sql` (`<schema>.<name>.sql` when not in `public`). It holds the complete `create or replace function` statement, the function's `comment on function`, and its `revoke`/`grant` posture.

**Changing a function means editing its file.** git then treats it as what it is — a source file — and the ordinary review reflex works: a removed line is a red line. The failure mode in §1.1 is not mitigated, it is structurally eliminated, because there is no longer a way to express a function change that git renders as pure addition.

`supabase/schema/` is a new directory, deliberately not `supabase/functions/` (that is Supabase's Edge Functions folder and is already in use). The `schema/` parent leaves room for the same treatment of other replaceable objects — views, policies — which have the identical problem and can follow later without another move.

### 2.2 What stays in migrations

Migrations keep everything that is genuinely incremental and cannot be re-derived from a desired end state:

- tables, columns, constraints, indexes
- types and enum values
- RLS enablement and policies
- **data backfills** — the one-shot `update` that repairs existing rows, which is a historical event and must never be re-run blindly

`0088` is the model for the split: its backfill and its column comment belong in a migration forever; its `join_click` body belongs in `supabase/schema/functions/join_click.sql` from now on.

Migrations already applied are **not rewritten**. The existing 89 files stay exactly as they are — they are the from-scratch replay history and re-editing them would break `db reset` and contradict [ADR-0043](0043-home-out-of-band-migrations-into-git-replay-folder.md). The canonical files are additive; the function definitions inside old migrations become inert history, superseded on every deploy by the canonical file.

### 2.3 How deploy applies them

Confirmed against this project's actual deploy path, which is **not** `supabase db push`. Per [ADR-0043](0043-home-out-of-band-migrations-into-git-replay-folder.md) and `supabase/README.md`, migrations reach staging by hand through the MCP `apply_migration` tool; CI never applies migrations, and git's `migrations/` folder is a separate artifact — the replay script for a fresh database.

That makes the deploy rule simple:

> **Apply every file in `supabase/schema/functions/` on every deploy, in the order given by §2.4. Do not track which ones changed.**

This is safe because `CREATE OR REPLACE FUNCTION` is idempotent by construction — re-applying an unchanged definition is a no-op that leaves the same body, the same OID, and (critically) the same privileges, since `CREATE OR REPLACE` preserves the existing ACL rather than resetting it. Re-applying everything removes the "did I forget one?" question entirely, and it makes the database converge on the repo rather than on the sequence of edits that reached it.

Two consequences worth stating plainly:

- **Re-applying is also the repair.** If the database has drifted from the repo — which §3 shows it has — the next deploy silently corrects it, because the canonical file is asserted wholesale rather than patched.
- **It fails loud where it should.** `CREATE OR REPLACE` refuses to change a function's return type or argument names. A canonical file that disagrees with the live signature errors at apply time instead of half-applying. That is the behaviour we want; a signature change is a deliberate `drop` + `create`, which belongs in a migration precisely because it is not idempotent.

For a fresh database (`supabase db reset`), migrations run first and the function files are applied afterwards, via `[db.seed] sql_paths` in `supabase/config.toml`. Seeding runs after migrations, which is the ordering we need, and it is the framework's own hook rather than a bespoke runner.

### 2.4 Ordering and dependencies

Function-to-function references mostly do not constrain order, but not universally, and the distinction is worth recording because it is the only thing standing between "apply them all" and a broken deploy:

- **`plpgsql` bodies are not resolved at creation time.** With the default `check_function_bodies = on`, Postgres syntax-checks a `plpgsql` body but does not resolve the tables or functions it references. A `plpgsql` function may therefore be created before anything it calls. 117 of our functions are `plpgsql`, so the large majority are order-free.
- **`language sql` bodies ARE resolved at creation time.** The parser resolves every referenced relation and function, so a SQL-language function whose callee does not exist yet fails outright. 24 of our functions are `language sql`, including the authorisation predicates (`is_admin`, `is_member`, `is_guardian`, `is_self`, `is_licence_owner`, `is_assignee`, `current_account_id`).

So the apply order is: **all `plpgsql` files first, then all `language sql` files, each group alphabetical.** Within the SQL group, our predicates reference only tables, so a single pass suffices; if a SQL-language function ever calls another, the ordering rule becomes a topological sort and the deploy runner should say so rather than guess. Tables and types are guaranteed to exist already because migrations ran first.

### 2.5 Security posture is carried forward verbatim

Each canonical file reproduces its function's existing posture exactly, and the extractor was written to copy rather than infer:

- `security definer` and the `set search_path` pin are part of the statement and move with it.
- `revoke` / `grant` statements are replayed **in migration order**, taken from the epoch after the last `drop function` for that signature — because `CREATE OR REPLACE` preserves privileges but `DROP` + recreate does not, so a grant issued before a drop is void and must not be carried forward.
- **No grant is widened.** The extractor never synthesises a grant; it only carries forward statements that already exist in the migration history.

Restating grants in the canonical file is a no-op against a live database (privileges are preserved) and is what makes a from-zero replay land the same posture — the same reasoning `0088` used.

### 2.6 The staging verification gate

Extracting each function's true-latest definition is **itself an instance of the bug being fixed**. Resolve the wrong migration and you revert that function — and unlike the manual version of the mistake, a script does it to 141 functions at once. So extraction is not trusted on its own authority.

**Every extracted definition is compared against what is actually live on staging**, read-only, via `pg_proc.prosrc`. This comparison is exact rather than approximate because Postgres stores `prosrc` **byte-for-byte as supplied** — it normalises a function's header (argument rendering, keyword case, `SET` clauses) but never its body. The extracted text between the dollar quotes is therefore directly comparable to what the database holds.

Semantic equivalence, not byte equality, is what matters, so the comparison is tiered — and the tiering exists because "does not match" otherwise lumps together four completely different problems:

| Tier | Meaning | Trust |
|---|---|---|
| **EXACT** | byte-identical `prosrc` | proof |
| **COSMETIC** | identical after folding Unicode punctuation to ASCII, stripping trailing whitespace, dropping blank lines | proof |
| **COMMENTS** | identical once line comments are stripped and whitespace collapsed — the code is the same, the prose was lost in transit | diagnostic |
| **DRIFT** | the executable code differs | quarantine |

COSMETIC exists because the apply path demonstrably rewrites text: git's `0083` carries an em-dash inside a comment where staging holds a plain hyphen. COMMENTS exists because most early migrations reached the database with their explanatory prose stripped. Both tiers strip or fold, so COMMENTS and DRIFT are labelled diagnostic — stripping to end-of-line on `--` would also strip a `--` inside a string literal. EXACT and COSMETIC are proof.

**Anything landing in DRIFT is quarantined and reported, never silently accepted.** A mismatch means either the resolver picked the wrong migration or staging diverged out-of-band, and both are findings worth someone's attention. There is precedent for the second: schema `private` exists on staging and is created by no migration at all.

### 2.7 Interaction with the SQL test suite

`supabase/tests/` is unaffected in form and materially strengthened in value. The tests assert RPC contracts by calling the functions; they do not care how the definitions got there. What changes is that a test now has a **single file to point at** when it fails. `0055_receive_scope_category_default.test.sql` currently fails against a definition assembled from `0055` → `0063` → `0066` → `0088`; after this change it fails against `join_click.sql`, and the fix is an edit to that file rather than an archaeology exercise.

The CI gap this ADR was written under is now closed: `supabase-sql-tests.yml` runs the suite on every relevant PR (a full from-zero migration replay plus `supabase/tests/` on `ubuntu-latest`, not the self-hosted runner), and it is green. This ADR's contribution is orthogonal and still holds — it removes the excuse that finding the offending definition is hard, so a failing test now points at a single canonical file rather than an assembled definition.

## 3. What the gate found

Run 2026-07-21 against staging `gjwsgizrruxhviuffhqj`, read-only, 143 live functions (140 `public`, 3 `private`) against 143 resolved from git.

| Result | Count |
|---|---|
| EXACT | 73 |
| COSMETIC (reflowed in transit) | 12 |
| COMMENTS (prose stripped on apply) | 50 |
| **DRIFT (quarantined)** | **5** |
| unresolvable from migrations | 2 |
| in git, not on staging | 1 |
| on staging, not in git | 2 |

135 of 141 extracted definitions are confirmed semantically identical to what the database is running. The remainder, each diagnosed:

- **`create_account`, `publish_identity_key`** (and `claim_identity_key`, which is absent from staging entirely) — migration `0085_identity_key_no_silent_clobber` **has not been applied to staging**. git is ahead of the database by design; this is an in-flight wave, not drift. Expected and benign.
- **`list_live_activity_tokens_for_recipient`, `resolve_live_activity_push_event`, `upsert_live_activity_push_token`** — migration `0071_live_activity_token_burst_hygiene` **is recorded as applied in `schema_migrations`, and staging is not running what it says.** `list_live_activity_tokens_for_recipient` in git ends with an `order by` on `last_seen_at` that the live definition does not have at all. The burst-hygiene behaviour that migration exists to deliver is, in part, not deployed. **This is the defect class of §1.1 caught in the act**, on a migration everyone would reasonably assume had landed.
- **`_stream_notification_recipient_eligible`** — live on staging, but defined in `0065` by **conditional dynamic SQL** inside a `DO` block that branches between two bodies at apply time. A canonical file cannot be derived mechanically from a body that does not exist as literal text. Quarantined for a human to author from the live definition.
- **`export_click_consent_csv`** — created in `0011`, later dropped, and correctly absent from staging. No canonical file; nothing owed.
- **`private.dispatch_approval_notifications_from_cron`, `private.dispatch_stream_notifications_from_cron`** — live on staging, created by no migration. The same out-of-band class as schema `private` itself. Not adopted here; recorded so they stop being invisible.

The three `0030` guardian RPCs initially looked like drift and are **not**: staging holds the same statements re-wrapped across a different number of lines, which a line-by-line comparison reports as a difference though not one token changed. The comparison was made whitespace-insensitive rather than the finding being waved through.

## 4. Alternatives considered and rejected

- **Keep migrations, add a CI check that a redefinition diffs against the true-latest body.** Rejected as the primary fix, though a useful belt: it detects the mistake at PR time instead of preventing it, still requires the author to have found the right base, and leaves "what is this function today?" answerable only by replaying the whole folder. It treats the symptom; one-file-per-function removes the ambiguity that produces it.
- **Rewrite history — collapse each function's migrations into one.** Rejected: breaks `db reset` replay, contradicts ADR-0043's rule against destructive reconciliation, and destroys the record of when each behaviour shipped.
- **Generate a migration from the canonical file at deploy time.** Rejected as unnecessary machinery. `CREATE OR REPLACE` is already idempotent; wrapping it in generated migrations reintroduces the numbered-file ordering problem this ADR exists to escape, and adds a code path that can itself be stale.
- **Dump definitions from the live database instead of resolving them from git.** Rejected as the source of truth, and the run in §3 shows why it would have been wrong in both directions: staging has lost comments on 50 functions, and is missing code on 3. The database is the **oracle** we verify against, not the author.
- **Adopt the live definition wherever git and staging disagree.** Rejected outright — that is how you make drift permanent and call it reconciliation.
- **Put the files in `supabase/functions/`.** Rejected: that path is Supabase's Edge Functions directory and is already occupied by thirteen Deno functions.

## 5. Consequences

- **The defect class ends for functions.** A change that drops a line now produces a red line in a diff. There is no longer any way to express a function edit that git renders as pure addition.
- **"What does this function do today?" becomes a file open**, not a grep across 89 migrations for the highest ordinal that actually defines it — the manual procedure `0088` had to document in prose and that the `create_click` near-miss got wrong.
- **The deploy step gains a second phase** (apply all function files after migrations) and the reset path gains a `[db.seed]` entry. Both are additive; nothing about the existing migration flow changes.
- **Migrations get shorter and more honest.** A function change stops generating a 200-line file whose diff is 99% noise.
- **Two functions and one migration are owed follow-up**, listed in §3: `_stream_notification_recipient_eligible` needs a hand-authored canonical file, the `0071` drift needs a decision (re-apply `0071`'s definitions or investigate why they never landed), and the two `private` cron dispatchers need homing the way ADR-0043 homed the streaming batch.
- **The CI redefinition-diff check becomes largely redundant** once functions leave migrations — there are no redefinitions left in `migrations/` to diff. The ordinal-collision check does not; that one guards the `0065` duplicate and every future migration.
- **Verification is repeatable, not a one-off.** `scripts/sql_functions.py manifest-sql` emits the exact read-only query, and `verify --live <file>` re-runs the gate against any environment. It is the natural shape of a future CI job once a database is reachable from CI.

## 6. Relates to

- [ADR-0043 — Home out-of-band migrations into git's replay folder](0043-home-out-of-band-migrations-into-git-replay-folder.md) — establishes that `migrations/` is a replay artifact and that git and the deployed database are correlated by object name, not version key. This ADR extends that separation: for functions, the repo becomes the asserted end state rather than a replay of increments.
- [`supabase/README.md`](../../supabase/README.md) — the deny-all-RLS + RPC-door model that makes function bodies the authorisation layer, and the deploy model this decision had to fit.
- `supabase/migrations/0088_join_click_receive_scope_default.sql` — the repair that motivated this ADR, and the clearest written account of the trap.
- [`scripts/sql_functions.py`](../../scripts/sql_functions.py) — the extractor and the verification gate described in §2.6.
