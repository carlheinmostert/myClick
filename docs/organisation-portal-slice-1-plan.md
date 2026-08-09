# Organisation Portal Slice 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the Organisation as a first-class commercial entity — its membership, its seats, its shared Flow pool, school-sponsored parent receive licences, and the salesperson commission ledger — as data model and RPC surface only, exercised by SQL tests.

**Architecture:** Everything lands in Postgres behind `SECURITY DEFINER` RPCs. Tables, columns, types, indexes, policies and backfills go in numbered migrations; every function is edited in place as a canonical file under `supabase/schema/functions/` per [ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md). The organisation sits entirely outside the encryption boundary — no group key, no ciphertext, no Click relationship. Seats reuse the existing `licence` entity rather than a parallel one. The Flow pool hangs off the existing `_flow_debit` seam, so the delivery hot path is not touched.

**Tech Stack:** Postgres 15 (Supabase), plpgsql, plain transactional psql test scripts with `assert` and a `pg_temp.become()` impersonation helper. No pgTAP in this repo.

## Global Constraints

- **Migration ordinals are allocated explicitly:** 0104, 0105, 0106, 0107, 0108, 0109 — unique and sequential, one per task that adds a migration (Task 1 → 0104, Task 2 → 0105, Task 3 → 0106, Task 4 → 0107, Task 5 → 0108, Task 6 → 0109). If tasks are fanned out to parallel agents, each agent uses only the ordinal named in its task — never "the next free one".
- **Why the range starts at 0104 and not 0099.** The highest ordinal on this branch is `0098_optin_consent_marker_guard.sql`, so 0099 looks free and is not. `origin/feat/a-b-automated-testing` already claims **0099, 0100 and 0101**, is based on `staging` and targets `staging` exactly as this branch does, and is unmerged — so both branches would land colliding ordinals in the same directory. `scripts/check-migration-ordinals.py` fails the build on a duplicate ordinal and allowlists only `{0065_revoke_capture.sql, 0065_stream_notification_delivery.sql}`; nothing here qualifies for that exception. 0102 and 0103 are left as headroom for that branch. Before writing the first migration, re-check with `git ls-tree -r --name-only origin/feat/a-b-automated-testing -- supabase/migrations/ | tail` and `python3 scripts/check-migration-ordinals.py`; if another branch has since taken 0104-0109, renumber this whole plan upward as a block rather than interleaving.
- **Functions are never changed by a migration.** Edit the canonical file in `supabase/schema/functions/` in place ([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)). Rebuild from the true-latest definition, never a stale one.
- **Two different mechanisms apply the canonical function set, and they read different sources.** CI (`.github/workflows/supabase-sql-tests.yml`, the "Apply canonical schema/functions (ADR-0050)" step) applies them via `python3 scripts/sql_functions.py apply-order`, which emits all `language plpgsql` files first (alphabetically) and then **topologically sorts** the `language sql` files by scanning each body for `public.<name>(` references. The Supabase CLI's `[db.seed] sql_paths` list in `supabase/config.toml` is a separate, hand-maintained list. A function file that is missing from `config.toml` is invisible to the CLI seed path; a file missing from the repo is invisible to both.
- **Keep `config.toml` byte-order-identical to `apply-order`.** It is today — all 147 entries, same set and same order. That identity is what makes the two paths equivalent, and it is the reason no hand-placed ordering exception is needed: `apply-order` derives the topological order itself, so `is_organisation_admin.sql` lands before `is_licence_owner.sql` (which calls it) with no manual intervention. Do **not** assume the groups are alphabetical — they are not, and already are not today (`is_admin` precedes `fetch_rotation_reseal_inputs`) precisely because the topological sort demands it. After adding any function file, add its line to `config.toml` and then run the sync check below; if it prints anything other than `IN SYNC`, move your lines to match `apply-order`'s output.
- **Every table is deny-all:** `enable row level security`, no policies, `revoke all ... from anon, authenticated`.
- **Every function** is `security definer`, `set search_path = ''`, fully schema-qualified, with `revoke execute ... from public, anon` and `grant execute ... to authenticated` — except operator-only and internal functions, which are granted to nobody.
- **Idempotent and state-stamped.** No exception-driven control flow. Re-calling an RPC with the same inputs is a safe no-op.
- **Every `psql` invocation carries `-v ON_ERROR_STOP=1`.** Without it `psql` exits **0** on a failed `plpgsql` `assert`: the assert aborts the transaction, but the trailing `rollback` succeeds and becomes the exit status. A test suite driven by exit codes is therefore green while asserting nothing. This is not optional anywhere in this plan.
- **No emojis** in code, comments, or commit messages.
- **Branch:** `feat/org-portal`, based on `staging`, merging back to `staging`. Migrations are additive and idempotent.
- **Spelling:** `organisation` in SQL identifiers, comments and docs, matching the existing `licence` / `recognise` forms.

### Verify commands

`supabase db reset` **cannot work in this repo** and must not appear in any step. It was measured, not inferred: it dies at the duplicate `0065` ordinal (#757) with `duplicate key value violates unique constraint "schema_migrations_pkey"`, and even past that it re-seeds cluster globals and revokes the `supabase_auth_admin` membership that migration 0072 needs (measured: `pg_auth_members` 1 → 0), leaving a half-applied schema under a green exit. Use the two blocks below.

**Cold rebuild — run once at the start of the slice, and any time you want a virgin database.**

> **WARNING:** step 0 destroys the local stack's volume for whatever `project_id` `config.toml` names — in this repo that is `myclick`, i.e. Carl's actual local Supabase. Any data in it is gone. Warn before running it. It is unavoidable: a warm volume makes `supabase start` restore from backup, skip migrations and exit 0, which is worse than failing.

```bash
set -euo pipefail

export PATH="/opt/homebrew/opt/libpq/bin:$PATH"        # brew libpq is keg-only; psql lives here
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"
SUPER_URL="postgresql://supabase_admin:postgres@127.0.0.1:54322/postgres"
PARK=/tmp/mc-migrations-parked

# 0. Guarantee a cold volume.
supabase stop --no-backup

# 1. Park the migration chain and disable [db.seed], then bring the stack up EMPTY.
rm -rf "$PARK"; mkdir -p "$PARK"
mv supabase/migrations/*.sql "$PARK"/
cp supabase/config.toml /tmp/mc-config.toml.orig
trap 'mv -f /tmp/mc-config.toml.orig supabase/config.toml 2>/dev/null || true; mv -f "$PARK"/*.sql supabase/migrations/ 2>/dev/null || true' EXIT
python3 - <<'PY'
import re, pathlib
p = pathlib.Path("supabase/config.toml"); t = p.read_text()
t = re.sub(r"(?ms)^(\[db\.seed\]\n)(.*?)^enabled = true$", r"\1\2enabled = false", t, count=1)
p.write_text(t)
PY
supabase start -x studio,imgproxy,edge-runtime,logflare,vector,mailpit,realtime,postgres-meta
mv -f /tmp/mc-config.toml.orig supabase/config.toml

# 2. Refuse to build on anything but an empty database.
leftover="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -t -A -c "select count(*) from pg_tables where schemaname='public';")"
if [ "$leftover" != "0" ]; then
  echo "Expected an empty public schema, found $leftover tables. Refusing to continue."; exit 1
fi

# 3. The three bootstrap deviations the committed chain cannot replay without (#826).
psql "$SUPER_URL" -v ON_ERROR_STOP=1 -c 'grant supabase_auth_admin to postgres;'
psql "$DB_URL"   -v ON_ERROR_STOP=1 -c 'create schema if not exists private;'
psql "$DB_URL"   -v ON_ERROR_STOP=1 -c 'create or replace function private.dispatch_stream_notifications_from_cron() returns bigint language sql as $stub$ select 0::bigint $stub$;'

# 4. Apply the chain in filename order. Do NOT rename the two 0065 files.
count=0
for m in $(ls -1 "$PARK"/*.sql | sort); do
  if ! psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$m" > /tmp/mc-migration.log 2>&1; then
    echo "MIGRATION FAILED: $(basename "$m")"; cat /tmp/mc-migration.log; exit 1
  fi
  count=$((count + 1))
done
mv -f "$PARK"/*.sql supabase/migrations/
trap - EXIT
echo "Applied $count migrations from zero."

# 5. Re-apply the ADR-0050 canonical function set, exactly as deploy and CI do.
files=()
while IFS= read -r line; do files+=("$line"); done < <(python3 scripts/sql_functions.py apply-order)
if [ "${#files[@]}" -eq 0 ]; then echo "apply-order returned nothing. Refusing to continue."; exit 1; fi
count=0
for f in "${files[@]}"; do
  if ! psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" > /tmp/mc-canonical.log 2>&1; then
    echo "CANONICAL APPLY FAILED: $f"; cat /tmp/mc-canonical.log; exit 1
  fi
  count=$((count + 1))
done
echo "Applied $count canonical function files (ADR-0050 apply-order)."
```

**Config sync check — run after every `config.toml` edit.** Self-verifying; it cannot rot the way a hand-written ordering rationale can.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```

**Fast inner loop — the per-task verify.** Every test file opens a transaction and ends in `rollback`, and every migration in this plan is idempotent, so one cold rebuild serves the whole slice and each task re-applies only what it changed. Each task below spells out its own copy with its own filenames.

A passing test prints its own `NOTICE` lines and ends with `ROLLBACK`. A failing `assert` aborts with a non-zero exit under `-v ON_ERROR_STOP=1`. **The message it prints is the assert's own message and nothing else.** `plpgsql`'s `ASSERT` raises `errmsg_internal("%s", message)` when a message is supplied, so the supplied text *replaces* the default primary message rather than being appended to it: an assert written `assert cond, 'B: sponsor_stream_seat is missing'` prints `ERROR:  B: sponsor_stream_seat is missing` plus a `CONTEXT:  PL/pgSQL function inline_code_block line N at ASSERT` line, with no `assertion failed` prefix anywhere. The bare text `ERROR: assertion failed` appears only when an assert supplies **no** message, and every one of the asserts in this plan's six test files supplies one. Expected strings below are written accordingly.

## Founder decisions binding on this plan (2026-07-28)

Nine decisions were taken after the third, fourth and fifth review gates — D1 to D8 at the third and fourth, D9 at the fifth. They are binding, they are implemented below, and the design document has been amended to match each one. They are listed here first because seven of them change behaviour the earlier drafts of this plan shipped.

**D1 — Removal frees the seat and releases the sponsorship.** `remove_organisation_member` sweeps every organisation licence assigned to the removed account: each seat is unassigned and routed through `_release_sponsored_receive`, so a streaming seat releases the sponsorship riding on it and a photographer seat is simply returned to the pool. The sweep is added by **Task 5**, not Task 2, because it needs `licence.organisation_id`, `licence.product` and the release helper — none of which exist until Tasks 3 and 5. Task 2 ships the governance body; Task 5 rebuilds the same canonical file in place and asserts the sweep.

**D2 — Withdrawal restores the pre-sponsorship state. It never hard-codes `lapsed`.** `lapsed` is strictly *below* where an untouched parent sits: `_stream_entitlement_admits` admits an account with no row at all and admits `status = 'none'` with a null `trial_started_at`, but denies `lapsed`; and the latent-trial bootstrap in `fetch_stream_blob_ciphertext` sits behind that predicate's raise and only fires on `status = 'none'`, so a lapsed row can never climb back. Sponsoring a parent and then stopping must therefore not burn the free trial they held before the school touched them. `stream_entitlement` gains two snapshot columns — `pre_sponsorship_status` and `pre_sponsorship_source` — written on the transition *into* sponsorship and cleared on release, and the release restores: **never started a trial → back to the latent state (`none`, `trial_started_at` still null); trial still in window → `trial`; trial genuinely expired → `lapsed`.** The snapshot is what stops a row that was `lapsed` before sponsorship being restored *upward* to the latent-trial arm.

**D3 — Two organisations may sponsor the same parent.** Siblings at different schools is ordinary. `stream_entitlement` is one row per account (PK is `account_id`, `0042_stream_entitlement.sql`), so the release helper is **not** scoped to one organisation: any still-assigned streaming seat, from any organisation, keeps the entitlement active, and the helper re-points `sponsoring_organisation_id` at the surviving seat's organisation. Only when no seat anywhere still funds the account does it restore per D2. `sponsor_stream_seat` does not silently clobber an existing sponsor either — it preserves the D2 snapshot and writes a distinct audit event naming the organisation it displaced.

**D4 — Cancelling assigned seats raises.** `sync_organisation_subscription` does not silently under-delete. When the requested count for a product is below the number of **assigned** seats of that product, it raises, naming the product and how many seats must be withdrawn or revoked first. No silent fallback; the admin fixes it.

**D5 — Reinstatement returns a plain member and does not reset `joined_at`.** `joined_at` means original tenure, so a reinstated member does not sort as a fresh joiner in `list_organisation_members`. The `admin` role is still never restored automatically; an admin re-grants it through `set_organisation_role`. If a rejoin instant is genuinely wanted later, that is a separate `reinstated_at` column, not a clobber of `joined_at`.

**D6 — The Flow pool ships whole, and slice 1 WIRES the overflow behaviour.**

> **The delegated judgement call, stated plainly: slice 1 builds the predicate AND wires it into `publish_stream_blob`.** A pool nothing enforces is a number nobody obeys, and the wiring does not destabilise the publish path. Three reasons, each checkable: (1) `publish_stream_blob` is a once-per-photo call, not the delivery hot path — the hot path is `fetch_stream_blob_ciphertext`, which this slice still does not edit; (2) the guard is organisation-only, so `_flow_pool_for_publisher` returns NULL and the guard is skipped for every personal publisher, which is the entire existing user base; (3) it is structurally identical to the `streaming_enabled` guard that migration 0097 already added to the same function, and it is placed **after** the `publish_batch_id` idempotency short-circuit so an already-published blob's retry can never be turned into an error by a pool that filled up in between. Capture keeps working, published photos stay live, and only a *new* publish is refused, exactly as [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) §2.5 specifies.

The pool itself is built in full, not as a byte counter. `organisation_flow_period` carries the month: `organisation_id`, `period_start`, `period_end`, `bytes_used`, `consumed_gb`, `bundled_gb` and `exhausted_at`. The prepaid Flow Expansion Pack sits in `organisation_flow_pack` — **one row per organisation, not per month** (founder decision D9) — holding `balance_gb`, `expires_at` and `charged_from`, because ADR-0042's runway is roughly twelve months and a pack kept on the monthly row was destroyed at every calendar-month boundary. `bundled_gb` is derived from the organisation's **assigned** photographer seats at 200 GB each per ADR-0042 and is recomputed on every debit; the pack balance is drawn down only after the bundle is spent, and only by the overflow of periods from `charged_from` onwards; and `get_organisation_flow_pool` returns everything the portal gauge needs — allowance, consumption, remaining, utilisation percent and a state of `ok` / `warning` / `critical` / `grace` / `paused`.

**What "wired" covers, precisely, because the word is doing a lot of work.** The **grace window** and the **publishing pause** are wired into `publish_stream_blob`: `_organisation_flow_admits_publish` is consulted on every new organisation publish and refuses one once the seven days from `exhausted_at` have run out. The **80% and 90% warnings are not wired to any recipient in slice 1**, and saying otherwise would be an overstatement of what ships. What they get here is the thing they previously lacked — a denominator — and a computed home: `get_organisation_flow_pool` returns `warning` at 80% and `critical` at 90% for the portal gauge to render. Nothing in slice 1 calls that RPC outside its own tests, because there is no portal UI and no email provider; **actually notifying a school belongs to the slice that adds the portal UI and the email delivery.** So a school reaches the pause without an advance warning having been sent to anybody, and that is a stated, accepted consequence of slice 1 having no delivery channel rather than an oversight.

**D7 — a suspended organisation loses its write surface immediately; sweeping its live sponsorships is deferred.** `organisation.state` (`active` / `suspended` / `closed`) was modelled in migration 0104 and read by nothing but the invitation peek and accept. That is closed here in one line: `is_organisation_admin` gains `and o.state = 'active'`, and because that predicate gates every organisation-scoped call, a suspended or closed organisation instantly loses all of them — no seat minting, no sponsoring, no withdrawal, no governance, no invitations, no subscription reconcile, and no seat operations at all, because Task 3's widened `is_licence_owner` reaches organisation seats *through* this predicate. Its admin **reads** go with them: `list_organisation_members`, `list_organisation_invitations`, `list_organisation_seats` and `get_organisation_flow_pool` are all gated inside their own queries, so they return empty rather than raising. Task 1 implements it and Task 1's case E asserts it.

**What is deliberately NOT built here, and the exposure that leaves.** There is no `suspend_organisation` RPC in slice 1 and no sweep of a suspended organisation's live sponsorships. Suspension is a **billing** act — it only becomes meaningful when a processor can tell us a payment failed — so both belong to **the payments slice: the same later slice that wires Stripe, the self-serve seat purchase and the Flow Expansion Pack purchase rail.** That slice owns `suspend_organisation`, and it owns routing every streaming seat of a suspended organisation through `_release_sponsored_receive`.

Until it ships, the accepted exposure is stated plainly rather than implied. **A suspended school's already-sponsored parents keep receiving**, because the entitlement follows the *seat* and nothing in slice 1 frees a seat on a state change — the entitlements stay `active` with `source = 'school_sponsored'` and still name the school that has stopped paying. **Its seated photographers also keep publishing against its Flow pool**, because `_flow_pool_for_publisher` and `_organisation_flow_bundled_gb` resolve on the assigned seat and never read organisation state. The exposure is bounded rather than growing: nothing new can be sponsored, seated or bought while the state is anything but `active`.

**And the remedy today is a sequence, not a single call — say so, because the obvious guess is wrong.** Suspending an organisation also takes away the very RPCs an operator would use to unwind it: with `state <> 'active'` nobody passes `is_organisation_admin`, so `withdraw_stream_sponsorship`, `revoke_licence` on an organisation seat, and `sync_organisation_subscription` all refuse — for administrators and for the service role alike, since the predicate reads `auth.uid()` and a service-role caller has none. An operator who needs to stop the receiving before the payments slice ships therefore has to **return the organisation to `active`, withdraw the seats, and then suspend it again.** That is clumsy, it is the honest description of what slice 1 ships, and it is the strongest argument that the sweep belongs inside the suspension act rather than beside it.

**D8 — a seat or sponsorship target must hold an active organisation membership.** `sponsor_stream_seat` and the **organisation arm** of `assign_licence` both require an `organisation_membership` row for that organisation with `state = 'active'`. This is what turns D1 from a one-shot sweep into an invariant the schema holds on those two paths: removal frees the seats, and a removed account cannot be sponsored or handed an organisation seat again until an administrator reinstates them **by name** through `reinstate_organisation_member`. The personal arm of `assign_licence` is untouched — a `free_personal` or personally-owned seat has no `organisation_id`, so the guard never fires and the existing behaviour is byte-for-byte what it is today. **Both guards are taken under the ORGANISATION row lock**, because each reads `organisation_membership` and then writes rows that table does not cover, and `remove_organisation_member` locks only the seats *already assigned* to the account it removes — leaving an unassigned seat outside its lock set and the guard a read-then-write against a stale snapshot. The lock hierarchy subsection in Task 5 states the acquisition order and the two-phase read that keeps it. Task 5 implements both, and case O proves the refusal, the reinstatement and the untouched personal arm.

**D9 — the prepaid Flow Expansion Pack moves to its own per-organisation row.** `organisation_flow_period` is keyed `(organisation_id, period_start)` and lives one calendar month; ADR-0042's Expansion Pack has a runway of roughly twelve. Holding `pack_balance_gb` and `pack_expires_at` on that monthly row therefore destroyed a live pack at every month boundary — `_flow_debit` minted the next month with both columns at their defaults, `credit_organisation_flow_pack` only ever wrote the current month, `get_organisation_flow_pool` only ever read it, and nothing carried a balance forward, so a school that bought 20 GB on 20 August silently lost the remainder on 1 September. **The alternative — seeding the balance forward into each new period row — was considered and rejected**: it makes every monthly row a copy of a fact that belongs to the organisation, and a copy is a thing that can drift. So Task 4 builds `public.organisation_flow_pack`, one row per organisation, holding `balance_gb`, `expires_at` and `charged_from`; the period row keeps only that month's usage and that month's bundled allowance; and `credit_organisation_flow_pack`, `get_organisation_flow_pool` and the exhaustion reconcile all read the live balance from there. Design §4.4 states the same split. **This is the one defect in the slice that no acceptance criterion could see**, because every test file is a single `begin ... rollback` with `now()` frozen, so Task 4 reported green with the pack broken; case L of `0107_organisation_flow_pool.test.sql` reaches the boundary by stamping a previous-month period row directly and is the assertion that closes it.

## Corrections to the design document

Seven things the design document got wrong or has since been overruled on. The plan below is built on the corrected picture; the design document has been amended to match, and ADR-0055 still needs the same amendments (Task 8 names every location).

1. **The sponsored-receive enum value already exists.** `stream_entitlement_source` already contains `school_sponsored`, and the table already carries a `sponsoring_click_id`. No new enum value is needed — only a new `sponsoring_organisation_id` column. The existing `sponsoring_click_id` stays unused.
2. **The delivery gate does not change.** Migration 0076 already added the Flow meter, and it debits through `_flow_debit(account, bytes)` — a deliberately stable seam whose own comment says the pricing implementation can back it "without touching the hot path". The organisation pool is therefore implemented *inside* `_flow_debit`, and `fetch_stream_blob_ciphertext` is not edited at all. This removes the riskiest item named in the design.
3. **`flow_usage_period` already exists** as a per-account, per-month byte rollup. The organisation pool is a sibling table, not a replacement.
4. **The seat lifecycle DOES change.** Design §4.3 said `assign_licence`, `accept_licence`, `revoke_licence` and `transfer_licence` "need no behavioural change", and named `revoke_licence` as the seat-return path. Both are false once a seat can fund a receive entitlement: none of those four functions touches `stream_entitlement`, there is no trigger on `public.licence`, and `_stream_entitlement_admits` gates on `status` alone. So revoking a sponsored seat and re-sponsoring from it lets **one billed seat back an unlimited number of live entitlements**, and transferring it leaves the *old* assignee still entitled. Task 5 closes this by routing every seat re-point path through one shared helper.
5. **Organisation invitations are token invitations, not account-id invitations.** Founder decision, 2026-07-27, recorded below.
6. **Removal is terminal.** Founder decision, 2026-07-27. An earlier draft let a removed member walk back in by presenting an invitation minted *after* the removal, comparing `organisation_invitation.created_at` against `organisation_membership.removed_at`. That comparison is **deleted, not repaired**: `accept_organisation_invitation` now refuses outright whenever the caller's prior membership state is `removed`, with no timestamp comparison of any kind. This mirrors `join_click`, where an admin-removed member likewise stays removed for every token. Readmission is a named admin act — `reinstate_organisation_member(p_organisation_id, p_account_id)`, `is_organisation_admin`-gated, the only path from `removed` back to `active`. It also closes a privilege escalation the timestamp design carried: removal does **not** reset `role`, and the accept path deliberately does not overwrite `role`, so under the old rule a removed **admin** presenting any later member-role cohort link came back as an active admin with seat and sponsorship control. `reinstate_organisation_member` therefore restores membership as `member` and an admin must re-grant `admin` deliberately through `set_organisation_role`. Task 2 implements and tests all three halves.
7. **`propose_capture` is a fifth seat re-point path, and it was unrouted.** It updates `licence.assignee_id` directly as the bundled assign half of the photographer offer, with no product check and no release call, and its only seat gate is `is_licence_owner` — which Task 3 widens to admit organisation admins. Founder decision, 2026-07-27: it gets **both** fixes. It raises when the offered licence has `product = 'streaming'`, because offering a receive-only seat as a capture licence is meaningless; and it captures the previous assignee before re-pointing `assignee_id` and calls the shared release helper when the assignee actually changes. Task 5 rebuilds it in place from its true-latest definition and adds it to the invariant.

## Invitations in slice 1: what ships and what does not

**Slice 1 ships token invitations. Slice 2 adds only the email delivery.** An organisation invitee does **not** need an existing myClick account. The flow is the same one a Click invite already uses: the invitee receives a link, installs the app or opens the portal, registers if they have not already, and then presents the token. Binding happens at accept time from `auth.uid()` — the invitation row never names the invitee, carries no email address, and has no `accepted_by` column.

This replaces the earlier invite-by-account-id design, which could not express the case that matters most — a school inviting four hundred parents, most of whom have never installed myClick. There is nothing to point an account id at.

The machinery is mirrored from the Click invite rather than invented a second time: `public.invite` (migration `0016_clicks_read_and_durable_invite.sql`) plus the `create_invite` / `peek_invite` / `join_click` / `revoke_invite` family. Task 2 carries over the row id being the token, deny-all RLS with zero policies, the identical liveness predicate duplicated between a silent peek and a loud accept, redemption counted only on a genuinely new membership row, idempotent revoke, **`removed` being terminal for every token**, and `authenticated`-only grants with `anon` revoked everywhere. It deliberately does **not** carry over the Click-specific crypto scaffolding — no `inviter_name_ciphertext`, no `inviter_identity_pubkey`, no `set_pending_name`, no `'Click <id-stub>'` name placeholder, no group-key rotation mass-revoke — because an organisation has no group key and its name is plaintext by design. Task 2 says which of those it drops and why, so nobody reinstates a privacy workaround as if it were house style.

**A removed member never rejoins on a token, and that is the same rule the Click uses.** Founder decision, 2026-07-27. `join_click` readmits a voluntary leaver to `pending` and leaves an admin-removed member removed, for every token, not merely for stale ones. The organisation copies that exactly: `accept_organisation_invitation` refuses outright on a prior state of `removed`, and there is **no timestamp comparison of any kind** in the accept path. Readmission is `reinstate_organisation_member`, admin-gated, and it restores the account as a plain `member` — Task 2 explains why an earlier "a fresh invitation reinstates them" rule was both unimplementable and a privilege escalation.

What is genuinely slice 2 is the **delivery**: there is no email provider in the backend at all. Slice 1 mints the token and returns it; something has to carry the link to a human, and today that is a person copying it out of the portal.

---

### Task 1: Organisation and membership tables

**Files:**
- Create: `supabase/migrations/0104_organisation_foundation.sql`
- Create: `supabase/schema/functions/is_organisation_admin.sql`
- Create: `supabase/schema/functions/create_organisation.sql`
- Test: `supabase/tests/0104_organisation_foundation.test.sql`

**Interfaces:**
- Consumes: `public.account(id)` and `public.create_account(text)` from the existing schema.
- Produces:
  - `public.organisation` table with columns `id, name, billing_email, discount_percent, salesperson_account_id, state, created_at, created_by`
  - `public.organisation_membership` table with columns `organisation_id, account_id, role, state, joined_at, removed_at`
  - `public.organisation_state` enum: `active | suspended | closed`
  - `public.organisation_role` enum: `admin | member`
  - `public.organisation_member_state` enum: `active | removed`
  - `public.is_organisation_admin(p_organisation_id uuid) returns boolean`
  - `public.create_organisation(p_name text, p_billing_email text) returns uuid`

**There is no `invited` membership state, and that is a consequence of token invitations, not an oversight.** An invitation is a bearer capability that names nobody, so there is no account to write an `invited` row for — the membership row is minted at accept time, from `auth.uid()`. The portal's "who have we invited and not heard back from" view reads outstanding rows from `public.organisation_invitation` (Task 2), not from membership. The column is `joined_at` rather than `invited_at`/`accepted_at` for the same reason: for a token join those three instants are the same instant, and carrying all three would be inheriting a shape the data cannot fill.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0104_organisation_foundation.test.sql`:

```sql
-- 0104_organisation_foundation.test.sql
--
-- Contract under test:
--   A. create_organisation mints the organisation AND the caller's admin membership.
--   B. is_organisation_admin is true for the creator, false for a stranger.
--   C. The tables are deny-all: authenticated has no direct select.
--   D. create_organisation is self-scoped: an unauthenticated caller raises.
--   E. A SUSPENDED ORGANISATION HAS NO ADMINS (founder decision D7). The state
--      guard lives in is_organisation_admin, which gates every organisation-scoped
--      write, so suspending an organisation removes its whole write surface in one
--      predicate. Closing it does the same. The guard is scoped to the
--      ORGANISATION, not to the account, and it changes no membership row: the
--      same admin still passes for a DIFFERENT organisation, and the suspended
--      organisation's own membership row is still active/admin throughout. That is
--      what "one line, no sweep, no second code path" means, and it is the half
--      Task 1 can reach. The other half — that every function gated on the
--      predicate therefore refuses — needs the whole surface and is asserted in
--      case O of 0108_organisation_sponsored_receive.test.sql.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_a       uuid := gen_random_uuid();
    v_b       uuid := gen_random_uuid();
    v_org     uuid;
    v_org2    uuid;
    v_role    public.organisation_role;
    v_state   public.organisation_member_state;
    v_raised  boolean := false;
begin
    insert into auth.users (id, email) values
        (v_a, 'org-a@test.local'), (v_b, 'org-b@test.local');
    perform pg_temp.become(v_a); perform public.create_account('org-a@test.local');
    perform pg_temp.become(v_b); perform public.create_account('org-b@test.local');

    -- A. Creation mints the org and the creator's admin membership.
    perform pg_temp.become(v_a);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    assert v_org is not null, 'A: create_organisation returned null';

    select m.role, m.state into v_role, v_state
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_a;
    assert v_role = 'admin', 'A: creator is not admin';
    assert v_state = 'active', 'A: creator membership is not active';

    -- B. Admin predicate.
    perform pg_temp.become(v_a);
    assert public.is_organisation_admin(v_org), 'B: creator not seen as admin';
    perform pg_temp.become(v_b);
    assert not public.is_organisation_admin(v_org), 'B: stranger seen as admin';

    -- C. Deny-all.
    assert not has_table_privilege('authenticated', 'public.organisation', 'SELECT'),
        'C: authenticated can select organisation directly';
    assert not has_table_privilege('authenticated', 'public.organisation_membership', 'SELECT'),
        'C: authenticated can select organisation_membership directly';

    -- D. No principal -> raise.
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claims', '', true);
    begin
        perform public.create_organisation('Nobody', 'n@test.local');
    exception when others then
        v_raised := true;
    end;
    assert v_raised, 'D: create_organisation did not raise without a principal';

    -- E. A SUSPENDED ORGANISATION HAS NO ADMINS (founder decision D7). There is no
    --    suspend_organisation RPC in slice 1 — suspension is a billing act and
    --    belongs to the payments slice — so the column is stamped directly here.
    --    That is the same device the plan uses everywhere a state cannot be reached
    --    through an RPC that does not exist yet, and it writes exactly the column
    --    the guard reads.
    perform pg_temp.become(v_a);
    assert public.is_organisation_admin(v_org), 'E: precondition — the creator should still be admin';
    update public.organisation set state = 'suspended' where id = v_org;
    assert not public.is_organisation_admin(v_org),
        'E: an admin of a SUSPENDED organisation still passes the gate';

    --    The guard is on the ORGANISATION, not on the account. The same admin
    --    opening a second organisation still passes for that one, so suspending a
    --    school does not disable the human — which is what makes one predicate a
    --    safe place to put a billing state.
    v_org2 := public.create_organisation('Riverside School', 'billing@riverside.test');
    assert public.is_organisation_admin(v_org2),
        'E: suspending one organisation took the admin''s rights over another';
    assert not public.is_organisation_admin(v_org),
        'E: opening a second organisation restored the suspended one';

    --    And it changes NO membership row. The suspended organisation's admin is
    --    still an active admin of it; only the organisation's own state moved. That
    --    is the whole of D7's "one line, no sweep, no second code path to keep in
    --    step" — if this ever needed a membership sweep, reinstating a school would
    --    need one too, and neither exists.
    select m.role, m.state into v_role, v_state
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_a;
    assert v_role = 'admin' and v_state = 'active',
        'E: suspension rewrote the membership row instead of gating on organisation.state';

    update public.organisation set state = 'closed' where id = v_org;
    assert not public.is_organisation_admin(v_org),
        'E: an admin of a CLOSED organisation still passes the gate';
    update public.organisation set state = 'active' where id = v_org;
    assert public.is_organisation_admin(v_org),
        'E: reactivating the organisation did not restore its admin';

    raise notice '0104 organisation foundation: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

Run the cold rebuild from Global Constraints once (this is the start of the slice), then:

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0104_organisation_foundation.test.sql
```
Expected: FAIL with `type "public.organisation_role" does not exist`, and a **non-zero exit**.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0104_organisation_foundation.sql`:

```sql
-- 0104_organisation_foundation.sql
--
-- ADR-0055 — the Organisation is a commercial entity OUTSIDE the encryption
-- boundary. It holds no group key, no ciphertext, no roster, no premises, and
-- has no relationship to any Click. The server reads it in full because it must
-- invoice against it.
--
-- Tables only; the functions live in supabase/schema/functions (ADR-0050).

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_state'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.organisation_state as enum ('active', 'suspended', 'closed');
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_role'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.organisation_role as enum ('admin', 'member');
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'organisation_member_state'
                    and t.typnamespace = 'public'::regnamespace) then
    -- No 'invited' value. An organisation invitation is a bearer token that names
    -- nobody (migration 0105), so no membership row exists until the invitee
    -- presents it; there is never an account to hold an 'invited' state. The
    -- outstanding-invitation view reads public.organisation_invitation instead.
    --
    -- 'removed' is TERMINAL for every token, however fresh (founder decision,
    -- 2026-07-27), exactly as it is for join_click. accept_organisation_invitation
    -- refuses a removed account outright; reinstate_organisation_member is the
    -- ONLY path from 'removed' back to 'active', and it is admin-gated.
    create type public.organisation_member_state as enum ('active', 'removed');
  end if;
end $$;

create table if not exists public.organisation (
    id                     uuid primary key default gen_random_uuid(),
    -- A business name, not PII of a child. The server needs it to invoice.
    name                   text not null,
    billing_email          text not null,
    -- Operator-set only (set_organisation_discount, granted to nobody).
    discount_percent       numeric(5,2) not null default 0,
    salesperson_account_id uuid references public.account (id) on delete set null,
    state                  public.organisation_state not null default 'active',
    created_by             uuid references public.account (id) on delete set null,
    created_at             timestamptz not null default now(),
    constraint organisation_discount_range check (discount_percent >= 0 and discount_percent <= 100)
);

create index if not exists organisation_salesperson_idx
    on public.organisation (salesperson_account_id);

create table if not exists public.organisation_membership (
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    account_id      uuid not null references public.account (id) on delete cascade,
    role            public.organisation_role not null default 'member',
    state           public.organisation_member_state not null default 'active',
    -- The moment the account FIRST joined: for a token accept, minting and joining
    -- are the same instant, so there is one stamp and not an invited/accepted pair.
    -- ORIGINAL TENURE, never current tenure (founder decision D5, 2026-07-28).
    -- reinstate_organisation_member deliberately does NOT rewrite this, so a
    -- readmitted member keeps their place in list_organisation_members' ordering
    -- rather than sorting as a fresh joiner. If a rejoin instant is ever wanted it
    -- is a separate reinstated_at column, not a clobber of this one.
    joined_at       timestamptz not null default now(),
    -- When the admin removed them. A RECORD, never a comparison operand: removal
    -- is terminal for every token, so no accept path compares an invitation's
    -- created_at against this. reinstate_organisation_member clears it.
    removed_at      timestamptz,
    primary key (organisation_id, account_id)
);

create index if not exists organisation_membership_account_idx
    on public.organisation_membership (account_id);

alter table public.organisation            enable row level security;
alter table public.organisation_membership enable row level security;
revoke all on public.organisation            from anon, authenticated;
revoke all on public.organisation_membership from anon, authenticated;

comment on table public.organisation is
    'ADR-0055 — commercial entity outside the encryption boundary. Owns subscriptions, pools Flow, may sponsor receive licences. Never a Click; holds no key and no ciphertext.';
comment on table public.organisation_membership is
    'ADR-0055 — who belongs to an organisation and in what role. Carries no cryptographic meaning; holding a seat is a separate fact (public.licence).';
```

- [ ] **Step 4: Write the admin predicate**

Create `supabase/schema/functions/is_organisation_admin.sql`:

```sql
-- public.is_organisation_admin
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE (ADR-0050). Do NOT add a migration to change it.

-- ---------------------------------------------------------------------------
-- is_organisation_admin(organisation_id) — is the caller an ACTIVE admin of an
-- ACTIVE organisation?
--
-- Gates every organisation-scoped write. A 'removed' membership never admits,
-- whatever its role, and a non-member has no row at all.
--
-- THE ORGANISATION'S OWN STATE IS PART OF THE GATE (founder decision D7,
-- 2026-07-28). organisation.state is active / suspended / closed. Because this one
-- predicate stands in front of seat minting, sponsoring, withdrawal, governance,
-- the subscription reconcile and the seat inventory read, putting the check here
-- means a suspended or closed organisation loses its entire write surface the
-- instant the column changes — one line, no sweep, no second code path to keep in
-- step. Slice 1 deliberately ships no suspend_organisation RPC and does NOT sweep
-- a suspended organisation's live sponsorships; suspension is a billing act and
-- both belong to the payments slice that wires the processor. The accepted
-- consequence in the meantime is written down in the plan and in design section
-- 4.5: a suspended school's already-sponsored parents keep receiving until that
-- slice ships, because the entitlement follows the SEAT and nothing here frees a
-- seat on a state change.
-- ---------------------------------------------------------------------------
create or replace function public.is_organisation_admin(p_organisation_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.organisation_membership m
        join public.organisation o
          on o.id = m.organisation_id
        where m.organisation_id = p_organisation_id
          and m.account_id = auth.uid()
          and m.role = 'admin'
          and m.state = 'active'
          and o.state = 'active'
    );
$$;

comment on function public.is_organisation_admin(uuid) is
    'ADR-0055 — true when the caller is an active admin of an ACTIVE organisation. The gate for every organisation-scoped write, so a suspended or closed organisation loses that whole surface in one predicate (founder decision D7). It does NOT lapse live sponsorships: that sweep belongs to the payments slice.';

revoke execute on function public.is_organisation_admin(uuid) from public, anon;
grant execute on function public.is_organisation_admin(uuid)  to authenticated;
```

- [ ] **Step 5: Write create_organisation**

Create `supabase/schema/functions/create_organisation.sql`:

```sql
-- public.create_organisation
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE (ADR-0050). Do NOT add a migration to change it.

-- ---------------------------------------------------------------------------
-- create_organisation(name, billing_email) -> organisation id
-- Self-scoped: the caller becomes the organisation's first ACTIVE admin, by
-- construction. Not gated on the salesperson flag — a salesperson opening an
-- organisation and an operator doing it are the same act.
-- ---------------------------------------------------------------------------
create or replace function public.create_organisation(
    p_name          text,
    p_billing_email text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account uuid := auth.uid();
    v_org     uuid;
begin
    if v_account is null then
        raise exception 'create_organisation: no authenticated principal';
    end if;
    if p_name is null or btrim(p_name) = '' then
        raise exception 'create_organisation: name must be non-empty';
    end if;
    if p_billing_email is null or btrim(p_billing_email) = '' then
        raise exception 'create_organisation: billing_email must be non-empty';
    end if;

    insert into public.organisation (name, billing_email, created_by)
    values (btrim(p_name), btrim(p_billing_email), v_account)
    returning id into v_org;

    insert into public.organisation_membership
        (organisation_id, account_id, role, state, joined_at)
    values
        (v_org, v_account, 'admin', 'active', now());

    perform public._audit_append(
        null, 'organisation.created', 'organisation', v_org,
        jsonb_build_object('name', btrim(p_name))
    );

    return v_org;
end;
$$;

comment on function public.create_organisation(text, text) is
    'ADR-0055 — mints an organisation and the caller''s active admin membership. Self-scoped.';

revoke execute on function public.create_organisation(text, text) from public, anon;
grant execute on function public.create_organisation(text, text)  to authenticated;
```

- [ ] **Step 6: Register both function files in `supabase/config.toml`**

Add both lines to the `[db.seed] sql_paths` list:

```toml
  "./schema/functions/create_organisation.sql",
```
```toml
  "./schema/functions/is_organisation_admin.sql",
```

`create_organisation.sql` is `language plpgsql` and belongs in the first group; `is_organisation_admin.sql` is `language sql` and belongs in the second. Do not hand-reason about where inside each group — place them, then let the sync check decide:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`. If it prints a diff, move your two lines to the positions `apply-order` chose and re-run. `apply-order` topologically sorts the `language sql` files, so it places `is_organisation_admin.sql` ahead of `is_licence_owner.sql` (which will call it from Task 3) on its own — there is no ordering exception to hand-place and no comment to write.

- [ ] **Step 7: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/migrations/0104_organisation_foundation.sql
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0104_organisation_foundation.test.sql
```
Expected: PASS, ending with `NOTICE: 0104 organisation foundation: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0104_organisation_foundation.sql supabase/schema/functions/is_organisation_admin.sql supabase/schema/functions/create_organisation.sql supabase/tests/0104_organisation_foundation.test.sql
git commit -m "feat(org): organisation and membership tables, admin predicate, create_organisation"
```

---

### Task 2: Organisation invitations and membership RPCs

**Files:**
- Create: `supabase/migrations/0105_organisation_invitation.sql`
- Create: `supabase/schema/functions/create_organisation_invitation.sql`
- Create: `supabase/schema/functions/peek_organisation_invitation.sql`
- Create: `supabase/schema/functions/accept_organisation_invitation.sql`
- Create: `supabase/schema/functions/revoke_organisation_invitation.sql`
- Create: `supabase/schema/functions/list_organisation_invitations.sql`
- Create: `supabase/schema/functions/set_organisation_role.sql`
- Create: `supabase/schema/functions/remove_organisation_member.sql`
- Create: `supabase/schema/functions/reinstate_organisation_member.sql`
- Create: `supabase/schema/functions/list_organisation_members.sql`
- Test: `supabase/tests/0105_organisation_invitation.test.sql`

**One file in this task is rebuilt again later, and that is deliberate.** Founder decision D1 requires `remove_organisation_member` to sweep the removed account's organisation seats and release any sponsorship riding on them. That sweep reads `licence.organisation_id` and `licence.product` and calls `_release_sponsored_receive` — a column, a column and a function that do not exist until Tasks 3 and 5. Writing it here would make this task's own green phase fail with `column l.organisation_id does not exist` the first time a test removes anybody. So Task 2 ships the governance body, **Task 5 rebuilds the same canonical file in place** to add the sweep, and Task 5's test is where the seat-and-sponsorship assertions live. The header comment written here says so, naming the functions rather than plan task numbers, which are meaningless once this plan is merged.

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)`, `public.organisation`, `public.organisation_membership` from Task 1.
- Produces:
  - `public.organisation_invitation` table with columns `id, organisation_id, created_by, role, expiry, max_uses, used_count, revoked_at, created_at`
  - `public.create_organisation_invitation(p_organisation_id uuid, p_role public.organisation_role, p_expiry timestamptz, p_max_uses integer) returns text`
  - `public.peek_organisation_invitation(p_invitation_token text) returns table(organisation_id uuid, organisation_name text, offered_role public.organisation_role, member_count integer)`
  - `public.accept_organisation_invitation(p_invitation_token text) returns uuid`
  - `public.revoke_organisation_invitation(p_invitation_token text) returns void`
  - `public.list_organisation_invitations(p_organisation_id uuid) returns table(invitation_id uuid, offered_role public.organisation_role, expiry timestamptz, max_uses integer, used_count integer, revoked_at timestamptz, created_at timestamptz, created_by uuid)`
  - `public.set_organisation_role(p_organisation_id uuid, p_account_id uuid, p_role public.organisation_role) returns void`
  - `public.remove_organisation_member(p_organisation_id uuid, p_account_id uuid) returns void`
  - `public.reinstate_organisation_member(p_organisation_id uuid, p_account_id uuid) returns void`
  - `public.list_organisation_members(p_organisation_id uuid) returns table(account_id uuid, role public.organisation_role, state public.organisation_member_state, joined_at timestamptz, removed_at timestamptz)`

**The row id IS the token.** There is no separate token column, no invitee column, no email column. Everything about the shape is lifted from `public.invite` in `0016_clicks_read_and_durable_invite.sql`.

**Still two-sided.** The admin's act is minting an invitation scoped to one organisation and one offered role; the invitee's act is presenting the token. Nobody is dropped into a role without doing something themselves, which is the whole point of the propose-and-accept discipline. What changes is only that the propose half no longer has to name a person who may not exist yet.

**What is carried over from the Click invite, deliberately:** id-as-token; deny-all RLS with zero policies; no invitee binding at mint; the identical liveness predicate duplicated between a silent peek and a loud accept; redemption counted only on a genuinely new membership row (the `xmax = 0` idiom, adapted below); idempotent revoke; **removal terminal for every token**; `authenticated`-only grants with `anon` revoked everywhere; and empty-result-not-exception for the preview.

**Removal is terminal, and readmission is a named admin act.** Founder decision, 2026-07-27. `join_click`'s conflict path says it in one line — "an admin-removed (`'removed'`) member stays removed (cannot self-rejoin)" — and it holds for *every* token there, not just stale ones. The organisation copies that rule exactly: `accept_organisation_invitation` refuses outright whenever the caller's prior membership state is `removed`, with **no timestamp comparison of any kind**. An earlier draft compared `organisation_invitation.created_at` against `organisation_membership.removed_at` so that a *fresh* invitation could reinstate; that comparison is deleted rather than repaired, for two reasons.

The first is that it could not work. `now()` is `transaction_timestamp()` and is frozen for the whole transaction, so in a single-transaction test an invitation minted after a removal carries a `created_at` bit-identical to the `removed_at` it is compared against, and no operator — `>`, `>=`, `<`, `<=` — distinguishes them. A rule that cannot be expressed in the test that guards it is a rule nobody can hold.

The second is that it was a privilege escalation. Removal deliberately does not reset `role`, and the accept path deliberately does not overwrite `role` either (case H). Under the timestamp rule a removed **admin** who presented any later member-role cohort link came back `active` with `role = 'admin'` — full seat and sponsorship control, recovered by clicking a link meant for parents.

So readmission is `reinstate_organisation_member(p_organisation_id, p_account_id)`: `is_organisation_admin`-gated, idempotent, and the only path from `removed` back to `active`. **It restores membership as `member`**, whatever the role was at removal, and an admin must re-grant `admin` deliberately through `set_organisation_role`. That is stated in the function's own comment, because it is the kind of default a later reader will otherwise assume goes the other way.

**Reinstatement does not reset `joined_at`.** Founder decision D5, 2026-07-28. `joined_at` means original tenure. An earlier draft of this function stamped it `now()` alongside the state, which silently destroyed the only record of when a member first joined and pushed every readmitted member to the end of `list_organisation_members`' `order by m.joined_at` carrying a timestamp indistinguishable from a fresh join. It also contradicted this task's own sibling: `remove_organisation_member` preserves `role` on the removed row precisely because "the row is a record of what this account was", and the same argument applies verbatim to `joined_at`. The reset is dropped, the function comment says so, and case J asserts the stamp survives a removal-and-reinstatement round trip.

**Three governance guards read state and then write it, so they take a row lock first.** `set_organisation_role`, `remove_organisation_member` and `reinstate_organisation_member` all mutate the same membership set, and the first two protect the last active admin with a `count(*)` of the *other* admins followed by an UPDATE of a *different* row. That is textbook write skew: the rows counted are not the rows written, so nothing conflicts at the storage layer and READ COMMITTED cannot see it — two admins removing each other concurrently each count one survivor, both commit, and the organisation ends with zero active admins. Because `is_organisation_admin` gates invite, role-set and reinstate alike, that state is unrecoverable through the RPC surface. All three therefore take `select 1 from public.organisation o where o.id = p_organisation_id for update` as the first statement after the admin gate, which makes governance writes mutually exclusive per organisation at negligible cost — these are low-frequency acts, not a hot path. The lock is taken in the same order by all three, so they cannot deadlock against each other, and `accept_organisation_invitation` never takes it, so a join can block behind a governance change but never cycle with one. `for update` is already the house idiom here: eleven existing function files use it (`grep -l "for update" supabase/schema/functions/*.sql | wc -l`).

**`accept_organisation_invitation` locks the invitation row too, and after the membership short-circuit.** An unlocked read of `used_count` followed by an unlocked increment is not single-use under concurrency: the `on conflict (organisation_id, account_id) do nothing` only absorbs the *same* account racing itself, so two different accounts redeeming a `max_uses = 1` link each insert a different membership row, each see `used_count = 0` at the guard, and both are admitted on a link the design sells as single-use by default. The same window lets an accept already in flight beat a `revoke_organisation_invitation` that commits between the read and the insert. The fix is a re-read `for update` — placed **after** the prior-membership short-circuit, so the documented no-op for an already-active member still runs first and never blocks on the row.

**Two governance functions also stopped reporting success for writes that did not happen.** `set_organisation_role`'s UPDATE gains `and state = 'active'` plus a row-count check, so granting a role to a mistyped account id, to somebody who has not yet redeemed their invitation, or to a removed member now raises instead of returning void and writing a corroborating audit entry. `remove_organisation_member` resolves the prior membership state first and raises when there is no row at all, returns silently when the member is already removed (idempotent, and no second audit event), and appends the audit entry only when a row actually changed. Both now match `remove_member.sql`, which gates every side effect on `get diagnostics`, and their own sibling `reinstate_organisation_member`, which has always read the prior row and raised when it was absent.

**What is deliberately NOT carried over, and why:**
1. `inviter_name_ciphertext` and `inviter_identity_pubkey` — AES-GCM sealed under the *Click group key* and an ECIES wrap target respectively. An organisation has no group key. The column is already dead even for Clicks (the invite link never carries the group key, so no previewer can decrypt it).
2. `set_pending_name` — pure key-distribution machinery, so the admitting admin can read a joiner's name before the group key is shared. No analogue.
3. The `'Click <id-stub>'` name placeholder — that exists only because `click.name` became ciphertext (0023) and a non-member holds no group key (0024). An organisation name is plaintext and, for an invite preview, is the entire point. `peek_organisation_invitation` returns the **real** name. Shipping a portal that previews "Org 7QF2" would be copying a privacy workaround as if it were house style.
4. The `&c=` / `&i=` link parameters in `InviteLinks.swift` — compensation for `peek_invite` being unable to name anything. Unnecessary once the peek returns a real name.
5. `rotate_group_key`'s blanket invite revocation — fires because the invite ciphertext is bound to the old key version. No key, no rotation, nothing to mass-revoke.
6. A `pending` membership state — in a Click that is crypto sequencing (admission is when the group key is distributed, PROTOCOL.md §6.2), not a governance preference. An organisation has no key to distribute, so accepting a token makes you `active` immediately.

**Three rough edges in the Click flow that are fixed rather than inherited:**
- `max_uses` is enforced by both `peek_invite` and `join_click` but is **never written** by `create_invite`, so it is dead code. Here it is written: `p_max_uses` defaults to **1**, so a link handed to one person is single-use; passing `null` makes it a reusable link, which is what a school wants for a parent cohort.
- `create_invite` is `is_member`-gated while `revoke_invite` is `is_admin`-gated, so an ordinary member can mint an invite they cannot kill. Both organisation functions are `is_organisation_admin`-gated. Admission to a commercial entity is not a peer act.
- **The guard order makes idempotence real.** `join_click` checks `max_uses` before it ever looks at the caller's existing membership, which is harmless there only because it never claims to be idempotent. Here it would be a contradiction: a single-use link redeemed by its intended holder is immediately "fully used", so that same holder re-presenting it — the exact case a documented no-op promises to absorb — would raise `invitation fully used`. So `accept_organisation_invitation` resolves the caller's prior membership state **first**, and an already-active member returns the organisation id straight away, before any liveness guard and without touching `used_count`. Whether the token is still live is irrelevant to somebody who is already in; nothing about their membership changes either way.

**One client-side consequence to hold onto, though it is not slice 1's code.** Every RPC here is `authenticated`-only, including the peek — `anon` gets nothing. So an invitee must sign in or register *before* the token can be presented at all, which means the token has to survive the sign-in detour. iOS already solves this with `ios/myClick/Clicks/PendingInviteStore.swift` (Keychain-backed, TTL'd, cleared on sign-out and on successful join). The web portal needs the same durability in its own storage. Not built here; recorded so it is not discovered late.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0105_organisation_invitation.test.sql`:

```sql
-- 0105_organisation_invitation.test.sql
--
-- Contract under test:
--   A. An admin mints an invitation. No membership row is created, and the
--      returned token IS the row id.
--   B. peek returns the REAL organisation name and the offered role, to a caller
--      who is not a member of anything.
--   C. An account that DID NOT EXIST when the invitation was minted can register
--      and then accept. That is the whole point of the founder decision.
--   D. Re-accepting is a safe no-op and does not double-count the redemption,
--      EVEN on a single-use token the caller has already spent. This is why the
--      existing-membership short-circuit runs BEFORE the liveness guards.
--   E. A single-use invitation is spent: peek goes empty, a second account raises.
--   F. Revoked, expired and malformed tokens: peek returns ZERO ROWS and never
--      raises; accept raises loudly.
--   G. A non-admin can neither mint nor revoke.
--   H. Accepting does not silently change an existing member's role.
--   I. REMOVAL IS TERMINAL. Removal stamps 'removed' and strips the admin
--      predicate, and a removed account is refused on ANY token — the one minted
--      before the removal AND one minted after it. No timestamp comparison
--      exists to satisfy, and a refused accept mutates nothing and counts nothing.
--   J. reinstate_organisation_member is the ONLY way back, it is admin-gated, and
--      it does NOT reset joined_at (founder decision D5): joined_at is original
--      tenure, so a readmitted member does not sort as a fresh joiner.
--   K. A removed ADMIN who is reinstated comes back as a plain MEMBER. Removal
--      does not reset role, so reinstatement is what normalises it; re-granting
--      admin is a separate, deliberate set_organisation_role call.
--   L. Both admin reads are gated: a stranger gets zero rows, not an error.
--   M. The last active admin cannot be demoted or removed.
--   N. Neither governance write reports success for a write that did not happen:
--      set_organisation_role raises on an account with no membership row and on a
--      REMOVED member, remove_organisation_member raises on a non-member, and
--      neither writes an audit entry for a change that never landed. Re-removing
--      an already-removed member stays a silent no-op and audits nothing.
--   O. Revoking an invitation is audited, the way minting one is.
--   P. STRUCTURAL: the three governance writers and the accept path take a row
--      lock before they act. A single-transaction test cannot exhibit write skew
--      or a concurrent redemption — there is only one session — so the shipped
--      definitions are asserted instead. That is the same honest device case L in
--      0108 uses, and it fails in the red phase like every other assertion here.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_staff   uuid := gen_random_uuid();
    v_late    uuid := gen_random_uuid();
    v_other   uuid := gen_random_uuid();
    v_org     uuid;
    v_token   text;
    v_token2  text;
    v_token3  text;
    v_dead    text;
    v_back    uuid;
    v_state   public.organisation_member_state;
    v_role    public.organisation_role;
    v_name    text;
    v_joined  timestamptz;
    v_joined0 timestamptz;
    v_removed timestamptz;
    v_used    integer;
    v_audit   int;
    v_n       int;
    v_raised  boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'i-admin@test.local'),
        (v_staff, 'i-staff@test.local'),
        (v_other, 'i-other@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('i-admin@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('i-staff@test.local');
    perform pg_temp.become(v_other); perform public.create_account('i-other@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');

    -- A. Mint. No membership row appears; the token is the row id.
    v_token := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    assert v_token is not null, 'A: create_organisation_invitation returned null';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org;
    assert v_n = 1, 'A: minting an invitation created a membership row (should be creator only)';
    select count(*) into v_n from public.organisation_invitation i
      where i.id = v_token::uuid and i.organisation_id = v_org and i.role = 'member';
    assert v_n = 1, 'A: the returned token is not the invitation row id';

    -- B. Peek, as a total stranger. The REAL name, not a placeholder.
    perform pg_temp.become(v_other);
    select p.organisation_name, p.offered_role, p.member_count
      into v_name, v_role, v_n
      from public.peek_organisation_invitation(v_token) p;
    assert v_name = 'Greenfield School', 'B: peek did not return the real organisation name';
    assert v_role = 'member', 'B: peek did not return the offered role';
    assert v_n = 1, 'B: peek member_count wrong, got ' || v_n;

    -- C. An account that did not exist at mint time registers, then accepts.
    --    auth.users row + create_account happen AFTER the invitation was minted.
    insert into auth.users (id, email) values (v_late, 'i-late@test.local');
    perform pg_temp.become(v_late); perform public.create_account('i-late@test.local');
    v_back := public.accept_organisation_invitation(v_token);
    assert v_back = v_org, 'C: accept did not return the organisation id';
    select m.state, m.role, m.joined_at into v_state, v_role, v_joined
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'active', 'C: accept did not activate the membership';
    assert v_role  = 'member', 'C: accept did not take the offered role';
    assert v_joined is not null, 'C: joined_at not stamped';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token::uuid;
    assert v_used = 1, 'C: redemption not counted, used_count = ' || v_used;

    -- D. Re-accepting is idempotent and does not double-count.
    --    NOTE THE TRAP THIS PINS DOWN. v_token was minted with max_uses = 1 and
    --    case C spent it, so the token is now "fully used". If accept checked the
    --    liveness guards before it looked at the caller's membership, this call
    --    would raise 'invitation fully used' and the documented no-op would be a
    --    lie. The existing-membership short-circuit runs FIRST, so an account
    --    that is already active gets its organisation id back regardless of the
    --    token's liveness, and used_count is not touched.
    v_back := public.accept_organisation_invitation(v_token);
    assert v_back = v_org, 'D: idempotent re-accept did not return the organisation id';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token::uuid;
    assert v_used = 1, 'D: re-accept double-counted the redemption, used_count = ' || v_used;
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org;
    assert v_n = 2, 'D: re-accept changed the membership set, count = ' || v_n;

    -- E. Single-use invitation is spent: peek empty, a second account raises.
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_token);
    assert v_n = 0, 'E: peek still returns a spent single-use invitation';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'E: a second account redeemed a single-use invitation';

    -- F. Revoked / expired / malformed. Peek stays silent; accept is loud.
    perform pg_temp.become(v_admin);
    v_dead := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', null);
    perform public.revoke_organisation_invitation(v_dead);
    perform public.revoke_organisation_invitation(v_dead);   -- idempotent, must not raise

    -- O. Killing a bearer credential is audited, exactly as minting one is, and
    --    the idempotent second revoke changes nothing, so it audits nothing. The
    --    token itself is never in the detail: the audit log is read by more eyes
    --    than the invitation is, and a logged bearer token is a live credential.
    select count(*) into v_audit from public.audit_log a
     where a.action = 'organisation.invitation_revoked' and a.target_id = v_org;
    assert v_audit = 1,
        'O: revoke did not audit exactly once, rows = ' || v_audit;
    assert not exists (select 1 from public.audit_log a
                        where a.action = 'organisation.invitation_revoked'
                          and a.detail::text like '%' || v_dead || '%'),
        'O: the revoke audit entry leaked the bearer token';

    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_dead);
    assert v_n = 0, 'F: peek returned a revoked invitation';
    select count(*) into v_n from public.peek_organisation_invitation('not-a-uuid');
    assert v_n = 0, 'F: a malformed token did not return an empty result';
    select count(*) into v_n from public.peek_organisation_invitation(gen_random_uuid()::text);
    assert v_n = 0, 'F: an unknown token did not return an empty result';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation('not-a-uuid');
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept swallowed a malformed token';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_dead);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept honoured a revoked invitation';

    -- Expired: mint with a past expiry, then check both halves.
    perform pg_temp.become(v_admin);
    v_dead := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() - interval '1 minute', null);
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_dead);
    assert v_n = 0, 'F: peek returned an expired invitation';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_dead);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept honoured an expired invitation';

    -- G. A non-admin can neither mint nor revoke.
    perform pg_temp.become(v_late);          -- an active plain member
    v_raised := false;
    begin
        perform public.create_organisation_invitation(
            v_org, 'admin'::public.organisation_role, now() + interval '1 day', 1);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a plain member minted an invitation';
    perform pg_temp.become(v_admin);
    v_token2 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', null);
    perform pg_temp.become(v_late);
    v_raised := false;
    begin
        perform public.revoke_organisation_invitation(v_token2);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a plain member revoked an invitation';

    -- H. Accepting does not silently change an existing member's role. v_token2 is
    --    a reusable 'member' invitation; the admin accepting it stays an admin,
    --    and because the short-circuit fires the redemption is not counted either.
    perform pg_temp.become(v_admin);
    perform public.accept_organisation_invitation(v_token2);
    select m.role into v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_role = 'admin', 'H: accepting a member invitation demoted an existing admin';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token2::uuid;
    assert v_used = 0, 'H: an already-active member counted a redemption, used_count = ' || v_used;

    -- Set up a SECOND admin, so cases I and K can remove people without tripping
    -- the last-active-admin guard. v_staff joins on the reusable link (a genuine
    -- new join, so this one DOES count) and is then promoted.
    perform pg_temp.become(v_staff);
    perform public.accept_organisation_invitation(v_token2);
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token2::uuid;
    assert v_used = 1, 'H: a genuine new join did not count a redemption, used_count = ' || v_used;
    perform pg_temp.become(v_admin);
    perform public.set_organisation_role(v_org, v_staff, 'admin'::public.organisation_role);
    perform pg_temp.become(v_staff);
    assert public.is_organisation_admin(v_org), 'H: promotion did not take effect';

    -- I. REMOVAL IS TERMINAL. Both halves are asserted: the token that predates
    --    the removal AND a token minted after it. There is deliberately no
    --    timestamp comparison in accept_organisation_invitation to satisfy, and
    --    there could not be one that works here: now() is transaction_timestamp()
    --    and is frozen for this whole transaction, so v_token3.created_at is
    --    bit-identical to v_late's removed_at. That is not a limitation of the
    --    test — it is why the founder deleted the comparison rather than repairing
    --    it, and why the rule is instead "removed means removed".
    --
    --    BACKDATE v_late's joined_at FIRST, and the reason is the same frozen
    --    clock. now() is transaction_timestamp() and does not advance inside this
    --    transaction, so a reinstatement that wrongly wrote joined_at = now()
    --    would write back the identical value the accept in case C wrote, and case
    --    J's assertion would pass while the defect shipped. Ageing the row by 90
    --    days is what makes that assertion mean something: a real membership has a
    --    joined_at in the past, and this is the only way to express that in a
    --    single-transaction test. It is a direct table write and it is the only
    --    one in this file; everything else goes through an RPC.
    perform pg_temp.become(v_admin);
    update public.organisation_membership
       set joined_at = now() - interval '90 days'
     where organisation_id = v_org and account_id = v_late;
    select m.joined_at into v_joined0 from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;

    perform public.remove_organisation_member(v_org, v_late);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: removal did not stamp removed';
    perform pg_temp.become(v_late);
    assert not public.is_organisation_admin(v_org), 'I: removed member still admits';

    -- I.1 The PRE-removal token. v_token2 is still live: reusable, unrevoked,
    --     unexpired. Liveness is irrelevant; the membership state decides.
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token2);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a removed account self-rejoined on a pre-removal token';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: a refused rejoin still mutated the membership row';

    -- I.2 A FRESH token, minted AFTER the removal. This is the case the old
    --     design let through, and it is now refused too.
    perform pg_temp.become(v_admin);
    v_token3 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_late);
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token3);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a removed account rejoined on a POST-removal token';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: a refused post-removal rejoin mutated the membership row';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token3::uuid;
    assert v_used = 0, 'I: a refused accept counted a redemption, used_count = ' || v_used;

    -- J. reinstate_organisation_member is the ONLY way back, and it is admin-gated.
    perform pg_temp.become(v_late);
    v_raised := false;
    begin
        perform public.reinstate_organisation_member(v_org, v_late);   -- self-service
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: a removed account reinstated itself';
    perform pg_temp.become(v_other);
    v_raised := false;
    begin
        perform public.reinstate_organisation_member(v_org, v_late);   -- a stranger
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: a stranger reinstated a removed member';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'J: a refused reinstatement still changed the state';

    perform pg_temp.become(v_admin);
    perform public.reinstate_organisation_member(v_org, v_late);
    select m.state, m.role, m.removed_at, m.joined_at
      into v_state, v_role, v_removed, v_joined
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'active', 'J: reinstatement did not reactivate the membership';
    assert v_role  = 'member', 'J: reinstatement did not restore the member role';
    assert v_removed is null, 'J: reinstatement left removed_at stamped';
    -- Founder decision D5: joined_at is ORIGINAL tenure and reinstatement must not
    -- rewrite it. v_joined0 is the backdated stamp taken in case I, 90 days behind
    -- this transaction's frozen now(), so a reinstatement carrying
    -- `joined_at = now()` fails this line loudly instead of silently writing back
    -- the same value.
    assert v_joined = v_joined0,
        'J: reinstatement rewrote joined_at and destroyed the original tenure stamp';

    -- Idempotent, and it never touches a member who is already active. That
    -- second half matters: the UPDATE is filtered on state = 'removed', so
    -- reinstating an ACTIVE ADMIN cannot silently demote them.
    perform public.reinstate_organisation_member(v_org, v_late);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'active', 'J: a repeat reinstatement disturbed an active membership';
    perform public.reinstate_organisation_member(v_org, v_admin);
    select m.state, m.role into v_state, v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_state = 'active' and v_role = 'admin',
        'J: reinstating an already-active admin demoted them';

    -- It fails loud on somebody who was never a member, rather than minting one.
    v_raised := false;
    begin
        perform public.reinstate_organisation_member(v_org, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: reinstatement minted a membership for a non-member';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_other;
    assert v_n = 0, 'J: reinstatement created a membership row out of nothing';

    -- K. A removed ADMIN comes back as a plain MEMBER. Removal deliberately does
    --    not reset role, so without this the old timestamp design handed a
    --    departed admin their governance rights back on any later cohort link.
    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_staff);
    select m.state, m.role into v_state, v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'removed', 'K: removal did not stamp the admin removed';
    assert v_role  = 'admin', 'K: removal reset the role, which reinstatement is supposed to do';

    perform public.reinstate_organisation_member(v_org, v_staff);
    select m.state, m.role into v_state, v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'active', 'K: reinstatement did not reactivate the removed admin';
    assert v_role  = 'member', 'K: a reinstated admin came back as an admin';
    perform pg_temp.become(v_staff);
    assert not public.is_organisation_admin(v_org), 'K: a reinstated admin still admits as admin';

    -- Re-granting admin is a separate, deliberate act, and it works.
    perform pg_temp.become(v_admin);
    perform public.set_organisation_role(v_org, v_staff, 'admin'::public.organisation_role);
    perform pg_temp.become(v_staff);
    assert public.is_organisation_admin(v_org), 'K: the deliberate re-grant did not restore admin';
    -- Put the organisation back to a single active admin so case M can assert the
    -- last-admin protection at all.
    perform pg_temp.become(v_admin);
    perform public.set_organisation_role(v_org, v_staff, 'member'::public.organisation_role);

    -- L. Both admin reads are gated, and return empty rather than raising.
    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 3, 'L: admin should see all three membership rows, got ' || v_n;
    select count(*) into v_n from public.list_organisation_invitations(v_org);
    assert v_n >= 1, 'L: admin sees no invitations';
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0, 'L: a stranger saw organisation members';
    select count(*) into v_n from public.list_organisation_invitations(v_org);
    assert v_n = 0, 'L: a stranger saw organisation invitations';

    -- M. The last active admin is protected on both paths.
    perform pg_temp.become(v_admin);
    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_admin, 'member'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'M: the last active admin was demoted';
    v_raised := false;
    begin
        perform public.remove_organisation_member(v_org, v_admin);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'M: the last active admin was removed';

    -- N. No governance write reports success for a write that did not happen.
    --    v_other has an account but has never joined this organisation.
    perform pg_temp.become(v_admin);
    select count(*) into v_audit from public.audit_log a
     where a.action in ('organisation.role_set', 'organisation.member_removed')
       and a.target_id = v_org;

    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_other, 'admin'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: set_organisation_role succeeded against a non-member';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_other;
    assert v_n = 0, 'N: set_organisation_role minted a membership row out of nothing';

    v_raised := false;
    begin
        perform public.remove_organisation_member(v_org, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: remove_organisation_member succeeded against a non-member';

    --    A REMOVED member cannot be handed a role either: state='removed' with
    --    role='admin' is the combination remove_organisation_member's comment
    --    declares unreachable, and list_organisation_members would render it.
    perform public.remove_organisation_member(v_org, v_late);
    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_late, 'admin'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: set_organisation_role stamped a role onto a REMOVED row';
    select m.role into v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_role = 'member', 'N: the refused role-set still wrote role, got ' || v_role;

    --    Re-removing an already-removed member stays a silent no-op.
    perform public.remove_organisation_member(v_org, v_late);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'N: the idempotent re-removal disturbed the row';

    --    Exactly ONE new audit row across all five calls above: the single genuine
    --    removal. The three raising calls contribute nothing because plpgsql's
    --    BEGIN/EXCEPTION is a savepoint and rolls their writes back — so the row
    --    that actually pins the defect down is the IDEMPOTENT RE-REMOVAL, which
    --    returns success and must still audit nothing. That is the case an
    --    unconditional _audit_append gets wrong, and it commits.
    select count(*) - v_audit into v_n from public.audit_log a
     where a.action in ('organisation.role_set', 'organisation.member_removed')
       and a.target_id = v_org;
    assert v_n = 1,
        'N: governance audited ' || v_n || ' changes where only one actually happened';

    -- P. STRUCTURAL: the row locks are in the shipped definitions. A single
    --    transaction has one session, so write skew and a concurrent redemption
    --    are not expressible behaviourally here; asserting the shipped text is the
    --    honest alternative, and it is red until the locks are written.
    assert pg_get_functiondef(to_regprocedure('public.set_organisation_role(uuid, uuid, public.organisation_role)'))
             like '%for update%',
        'P: set_organisation_role does not lock the organisation row before counting admins';
    assert pg_get_functiondef(to_regprocedure('public.remove_organisation_member(uuid, uuid)'))
             like '%for update%',
        'P: remove_organisation_member does not lock the organisation row before counting admins';
    assert pg_get_functiondef(to_regprocedure('public.reinstate_organisation_member(uuid, uuid)'))
             like '%for update%',
        'P: reinstate_organisation_member does not lock the organisation row';
    assert pg_get_functiondef(to_regprocedure('public.accept_organisation_invitation(text)'))
             like '%for update%',
        'P: accept_organisation_invitation redeems an unlocked invitation snapshot';

    -- The tables stay deny-all.
    assert not has_table_privilege('authenticated', 'public.organisation_invitation', 'SELECT'),
        'M: authenticated can select organisation_invitation directly';

    raise notice '0105 organisation invitation: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0105_organisation_invitation.test.sql
```
Expected: FAIL at case A with `function public.create_organisation_invitation(uuid, organisation_role, timestamp with time zone, integer) does not exist`, and a non-zero exit. The arguments are cast in the test precisely so the error names the signature rather than rendering unresolved literals as `unknown`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0105_organisation_invitation.sql`:

```sql
-- 0105_organisation_invitation.sql
--
-- ADR-0055 — the organisation invitation. Founder decision, 2026-07-27: an
-- organisation invitee does NOT need an existing account. The invitee receives a
-- link, registers if they have not already, and then presents the token; binding
-- happens at accept time from auth.uid(). This replaces the earlier
-- invite-by-account-id design, which could not express a school inviting four
-- hundred parents who have never installed myClick.
--
-- Shape mirrored from public.invite (0016_clicks_read_and_durable_invite.sql):
-- the row id IS the shareable bearer token, deny-all RLS with zero policies, and
-- no invitee column of any kind. What is NOT mirrored is the Click's crypto
-- scaffolding — no inviter_name_ciphertext (sealed under a group key that does
-- not exist here, and already dead even for Clicks) and no pending-name path.
--
-- Table only; the functions live in supabase/schema/functions (ADR-0050).

create table if not exists public.organisation_invitation (
    -- The id IS the shareable invitation token: a random, unguessable uuid. The
    -- holder presents it to peek_organisation_invitation /
    -- accept_organisation_invitation; revoke_organisation_invitation kills it.
    -- There is deliberately no separate token column, and no invitee column: no
    -- email, no phone, no accepted_by, no used_at. Nothing at mint time
    -- identifies who the invitation is for.
    id              uuid primary key default gen_random_uuid(),
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    created_by      uuid not null references public.account (id) on delete cascade,
    -- The OFFERED role. Accepting takes it on a fresh join ONLY. An existing
    -- member's role is never changed by presenting a token (set_organisation_role
    -- is the admin path), and a REMOVED account is refused outright whatever the
    -- token says — removal is terminal, and reinstate_organisation_member is the
    -- only way back. No column here is ever compared against removed_at.
    role            public.organisation_role not null default 'member',
    expiry          timestamptz not null,
    -- null = unlimited (a reusable cohort link). Unlike the Click's create_invite,
    -- which never writes this column and leaves the enforcement path dead,
    -- create_organisation_invitation defaults it to 1 so a link handed to one
    -- person is single-use.
    max_uses        integer,
    used_count      integer not null default 0,
    -- null = live; revoke_organisation_invitation stamps it.
    revoked_at      timestamptz,
    created_at      timestamptz not null default now(),
    constraint organisation_invitation_max_uses_positive
        check (max_uses is null or max_uses > 0)
);

create index if not exists organisation_invitation_org_idx
    on public.organisation_invitation (organisation_id);

alter table public.organisation_invitation enable row level security;
revoke all on public.organisation_invitation from anon, authenticated;

comment on table public.organisation_invitation is
    'ADR-0055 — durable, revocable, redemption-tracked organisation invitation. The row id IS the shareable bearer token; possession is the whole of the authorisation. Names no invitee: binding happens at accept time from auth.uid(), so somebody with no account when the link was sent can register and then present it. Deny-all RLS, RPC-only access.';
```

- [ ] **Step 4: Write create_organisation_invitation**

Create `supabase/schema/functions/create_organisation_invitation.sql`:

```sql
-- public.create_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- create_organisation_invitation(organisation_id, role, expiry, max_uses)
--   -> the token, as text
--
-- The PROPOSE half of the two-sided grant. Admin-gated: unlike the Click's
-- create_invite, which was widened to is_member by 0061, admission to a
-- commercial entity is not a peer act — and the same gate applies to the revoke
-- half, so nobody can mint an invitation they cannot subsequently kill.
--
-- NOT idempotent, by design and matching create_invite: every call mints a new
-- row and returns a new token. There is no "reuse the live invitation" path,
-- because two admins sharing a cohort link must be able to revoke independently.
--
-- max_uses defaults to 1 (single-use, the staff case). Pass NULL for a reusable
-- cohort link (the four-hundred-parents case).
-- ---------------------------------------------------------------------------
create or replace function public.create_organisation_invitation(
    p_organisation_id uuid,
    p_role            public.organisation_role default 'member',
    p_expiry          timestamptz default (now() + interval '7 days'),
    p_max_uses        integer default 1
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_token uuid;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'create_organisation_invitation: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_expiry is null then
        raise exception 'create_organisation_invitation: expiry must be non-null';
    end if;
    if p_max_uses is not null and p_max_uses < 1 then
        raise exception 'create_organisation_invitation: max_uses must be null (unlimited) or >= 1';
    end if;

    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses)
    values
        (p_organisation_id, auth.uid(), coalesce(p_role, 'member'), p_expiry, p_max_uses)
    returning id into v_token;

    -- The token itself is NEVER audited: the audit log is readable by more eyes
    -- than the invitation is, and a logged bearer token is a live credential.
    perform public._audit_append(
        null, 'organisation.invitation_created', 'organisation', p_organisation_id,
        jsonb_build_object('role', coalesce(p_role, 'member'), 'max_uses', p_max_uses)
    );

    return v_token::text;
end;
$$;

comment on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) is
    'ADR-0055 — mints a durable, revocable organisation invitation and returns the row id as the shareable token. Admin-gated on both mint and revoke. max_uses defaults to 1; NULL means a reusable cohort link. Names no invitee: binding happens at accept time.';

revoke execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer) from public, anon;
grant execute on function public.create_organisation_invitation(uuid, public.organisation_role, timestamptz, integer)  to authenticated;
```

- [ ] **Step 5: Write peek_organisation_invitation**

Create `supabase/schema/functions/peek_organisation_invitation.sql`:

```sql
-- public.peek_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- peek_organisation_invitation(token) -> zero or one row
--
-- Preview before joining. NO membership gate — the invitee is not a member yet,
-- so no gate could apply: a live token IS the authorisation.
--
-- FAILURE IS AN EMPTY RESULT, NEVER AN EXCEPTION. Invalid, unknown, malformed,
-- expired, revoked and used-up all return zero rows, exactly as peek_invite does.
-- A preview must not let a caller distinguish "wrong token" from "expired token".
--
-- WHY plpgsql RATHER THAN language sql. An organisation token arrives from a web
-- URL, so it can be arbitrary text. peek_invite casts straight to uuid and a
-- malformed token therefore raises 22P02 invalid_text_representation — a real
-- error where the contract promises silence. The shape guard below is checked
-- BEFORE the cast, which a WHERE-clause regex could not guarantee.
--
-- THE NAME IS THE REAL NAME. peek_invite returns a derived 'Click <id-stub>'
-- placeholder only because click.name became ciphertext (0023) and a non-member
-- holds no group key (0024). An organisation name is plaintext business
-- information and is the entire point of previewing an invitation. Do not copy
-- the placeholder here.
-- ---------------------------------------------------------------------------
create or replace function public.peek_organisation_invitation(p_invitation_token text)
returns table (
    organisation_id   uuid,
    organisation_name text,
    offered_role      public.organisation_role,
    member_count      integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        return;   -- not a well-formed token: empty result, never an exception
    end if;

    return query
    select o.id,
           o.name,
           i.role,
           (select count(*)::integer
              from public.organisation_membership m
             where m.organisation_id = o.id and m.state = 'active')
      from public.organisation_invitation i
      join public.organisation o on o.id = i.organisation_id
     -- The liveness predicate. accept_organisation_invitation re-checks this
     -- identical set and raises on each clause; keep the two in step.
     where i.id = p_invitation_token::uuid
       and i.revoked_at is null
       and i.expiry >= now()
       and (i.max_uses is null or i.used_count < i.max_uses)
       and o.state = 'active';
end;
$$;

comment on function public.peek_organisation_invitation(text) is
    'ADR-0055 — previews an organisation invitation before joining. No membership gate: a live token is the authorisation. Returns the REAL organisation name (an organisation is outside the encryption boundary; the Click id-stub placeholder is a group-key workaround and is not copied). Invalid, malformed, expired, revoked or used-up all yield ZERO ROWS, never an exception.';

revoke execute on function public.peek_organisation_invitation(text) from public, anon;
grant execute on function public.peek_organisation_invitation(text)  to authenticated;
```

- [ ] **Step 6: Write accept_organisation_invitation**

Create `supabase/schema/functions/accept_organisation_invitation.sql`:

```sql
-- public.accept_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- accept_organisation_invitation(token) -> organisation id
--
-- The ACCEPT half. THIS IS WHERE BINDING HAPPENS: the invitation row names
-- nobody, so the membership is created here, once, from auth.uid() at accept
-- time. That is what lets somebody who had no account when the link was sent
-- register first and then present it. The invitation row only ever learns that
-- SOMEONE redeemed (used_count), never who.
--
-- Loud where the peek is silent: every clause of the peek's liveness predicate
-- raises here with its own message.
--
-- REMOVAL IS TERMINAL (founder decision, 2026-07-27). A removed account is
-- refused on ANY token, however fresh — there is no timestamp comparison here
-- and there must never be one. join_click says the same thing in one line: "an
-- admin-removed ('removed') member stays removed (cannot self-rejoin)". The only
-- way back is reinstate_organisation_member, which is a named admin act.
--
-- An earlier draft compared this invitation's created_at against the membership's
-- removed_at so that a POST-removal invitation could reinstate. It was deleted,
-- not repaired, for two reasons. It could not work: now() is
-- transaction_timestamp() and is frozen for a transaction, so an invitation
-- minted after a removal in the same transaction carries a created_at
-- bit-identical to removed_at and no operator separates them. And it was a
-- privilege escalation: removal does not reset role and the bind below
-- deliberately never overwrites role, so a removed ADMIN presenting any later
-- member-role cohort link came back as an active admin.
--
-- GUARD ORDER IS PART OF THE CONTRACT. The caller's prior membership is resolved
-- BEFORE any liveness guard, so an already-active member gets a true no-op even
-- on a single-use token they themselves spent. Checking max_uses first — which is
-- what join_click does, harmlessly, because it promises no idempotence — would
-- make the documented no-op raise 'invitation fully used' for the one person it
-- was written for.
--
-- SINGLE-USE IS A REAL GUARANTEE, SO THE REDEMPTION IS SERIALISED. The first read
-- below is unlocked on purpose: it only has to name the organisation so the prior
-- membership can be resolved. The liveness guards then run against a SECOND read
-- taken FOR UPDATE, and that ordering is the whole point. An unlocked read of
-- used_count followed by an unlocked increment is not single-use: the ON CONFLICT
-- below arbitrates on (organisation_id, account_id), so it only absorbs the SAME
-- account racing itself — two DIFFERENT accounts redeeming a max_uses = 1 link
-- concurrently insert two different membership rows, both see used_count = 0, and
-- both are admitted on a link the design sells as single-use by default. The same
-- window lets an accept already in flight beat a revoke_organisation_invitation
-- that commits between the read and the insert. The lock is taken AFTER the
-- membership short-circuit so an already-active member never blocks on the row,
-- and after the 'removed' raise so a refused rejoin never waits either.
--
-- Idempotent: an already-active member re-presenting a token is a no-op that
-- returns the same organisation id, does not re-count the redemption, and does
-- not touch the membership row.
-- ---------------------------------------------------------------------------
create or replace function public.accept_organisation_invitation(p_invitation_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account     uuid := auth.uid();
    v_invitation  public.organisation_invitation%rowtype;
    v_org_state   public.organisation_state;
    v_prior_state public.organisation_member_state;
    v_inserted    boolean;
begin
    if v_account is null then
        raise exception 'accept_organisation_invitation: no authenticated principal';
    end if;
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;

    select * into v_invitation
      from public.organisation_invitation
     where id = p_invitation_token::uuid;
    if not found then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;

    -- Membership state FIRST, before every liveness guard. See the guard-order
    -- note above: this is what makes the no-op and the terminal refusal both
    -- independent of whether the token happens to still be live.
    select m.state into v_prior_state
      from public.organisation_membership m
     where m.organisation_id = v_invitation.organisation_id
       and m.account_id = v_account;

    if v_prior_state = 'active' then
        return v_invitation.organisation_id;   -- already in: no-op, no redemption
    end if;

    if v_prior_state = 'removed' then
        raise exception 'accept_organisation_invitation: this account was removed from % and cannot rejoin on any invitation; an admin must reinstate it',
            v_invitation.organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    -- Re-read the invitation UNDER LOCK, and run every liveness guard against the
    -- locked copy. From here to commit, no other transaction can redeem this
    -- token, so the max_uses guard below and the increment at the end are one
    -- atomic claim rather than a check and a hope.
    select * into v_invitation
      from public.organisation_invitation
     where id = v_invitation.id
       for update;
    if not found then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;

    if v_invitation.revoked_at is not null then
        raise exception 'accept_organisation_invitation: invitation revoked';
    end if;
    if v_invitation.expiry < now() then
        raise exception 'accept_organisation_invitation: invitation expired';
    end if;
    if v_invitation.max_uses is not null
       and v_invitation.used_count >= v_invitation.max_uses then
        raise exception 'accept_organisation_invitation: invitation fully used';
    end if;

    select o.state into v_org_state
      from public.organisation o where o.id = v_invitation.organisation_id;
    if v_org_state is distinct from 'active' then
        raise exception 'accept_organisation_invitation: organisation % is not active',
            v_invitation.organisation_id;
    end if;

    -- THE BIND. Reached only when there is no membership row at all: 'active'
    -- returned above and 'removed' raised above, and those are the only two enum
    -- values. So this is always a fresh join taking the offered role, and an
    -- existing member's role can never be rewritten by presenting a token.
    -- DO NOTHING rather than DO UPDATE, because there is no state left to
    -- reconcile; it exists only to absorb a concurrent duplicate accept, which
    -- must not count a second redemption. With DO NOTHING the RETURNING clause
    -- emits a row only for a genuine insert, so v_inserted is TRUE on a real join
    -- and NULL when the concurrent insert won.
    insert into public.organisation_membership
        (organisation_id, account_id, role, state, joined_at)
    values
        (v_invitation.organisation_id, v_account, v_invitation.role, 'active', now())
    on conflict (organisation_id, account_id) do nothing
    returning (xmax = 0) into v_inserted;

    -- used_count means "distinct accounts that ever joined on this token", not
    -- "attempts": a no-op re-accept, a refused rejoin and a lost concurrent race
    -- all count nothing.
    if coalesce(v_inserted, false) then
        update public.organisation_invitation
           set used_count = used_count + 1
         where id = v_invitation.id;

        perform public._audit_append(
            null, 'organisation.member_joined', 'organisation', v_invitation.organisation_id,
            jsonb_build_object('account_id', v_account, 'role', v_invitation.role)
        );
    end if;

    return v_invitation.organisation_id;
end;
$$;

comment on function public.accept_organisation_invitation(text) is
    'ADR-0055 — redeems an organisation invitation token and returns the organisation id. The ONLY place an invitee is bound: the membership is minted here from auth.uid() at accept time, so somebody with no account when the link was sent can register first. REMOVAL IS TERMINAL: a removed account is refused on any token, however fresh, and only reinstate_organisation_member can bring it back. Idempotent — an already-active member short-circuits before the liveness guards and counts no redemption. The redemption itself is serialised on the invitation row (FOR UPDATE, taken after that short-circuit), so single-use really is single-use under concurrency.';

revoke execute on function public.accept_organisation_invitation(text) from public, anon;
grant execute on function public.accept_organisation_invitation(text)  to authenticated;
```

- [ ] **Step 7: Write revoke_organisation_invitation and list_organisation_invitations**

Create `supabase/schema/functions/revoke_organisation_invitation.sql`:

```sql
-- public.revoke_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- revoke_organisation_invitation(token)
-- Admin-gated kill switch. Idempotent: re-revoking matches zero rows, raises
-- nothing, and preserves the ORIGINAL revoked_at stamp. A revoked invitation
-- fails peek (silently) and accept (loudly).
--
-- KILLING A BEARER CREDENTIAL IS AUDITED, exactly as minting one is. Every other
-- admin act in this task appends (created, member_joined, role_set,
-- member_removed, member_reinstated); an earlier draft left revoke as the single
-- unaudited one, so "was that leaked link ever killed, and by whom" was
-- unanswerable — revoked_at records the instant but there is no revoked_by column
-- and the audit log is the surface built for exactly that question. The append is
-- gated on a row actually changing, so the idempotent second revoke records
-- nothing, and the TOKEN IS NEVER IN THE DETAIL: the audit log is read by more
-- eyes than the invitation is, and a logged bearer token is a live credential.
-- The role and the redemption count are enough to identify which link was killed
-- without handing anybody a working one.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_organisation_invitation(p_invitation_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org     uuid;
    v_role    public.organisation_role;
    v_used    integer;
    v_revoked boolean := false;
begin
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'revoke_organisation_invitation: invalid invitation';
    end if;

    select i.organisation_id, i.role, i.used_count
      into v_org, v_role, v_used
      from public.organisation_invitation i
     where i.id = p_invitation_token::uuid;
    if not found then
        raise exception 'revoke_organisation_invitation: invalid invitation';
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'revoke_organisation_invitation: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;

    update public.organisation_invitation
       set revoked_at = now()
     where id = p_invitation_token::uuid
       and revoked_at is null;   -- idempotent: re-revoke is a no-op

    get diagnostics v_revoked = row_count;

    if v_revoked then
        perform public._audit_append(
            null, 'organisation.invitation_revoked', 'organisation', v_org,
            jsonb_build_object('role', v_role, 'used_count', v_used)
        );
    end if;
end;
$$;

comment on function public.revoke_organisation_invitation(text) is
    'ADR-0055 — revokes an organisation invitation (admin-gated, idempotent). Unlike the Click pair, mint and revoke carry the SAME gate, so nobody can create an invitation they cannot kill. Audited on a genuine revoke only, and never with the token in the detail.';

revoke execute on function public.revoke_organisation_invitation(text) from public, anon;
grant execute on function public.revoke_organisation_invitation(text)  to authenticated;
```

Create `supabase/schema/functions/list_organisation_invitations.sql`:

```sql
-- public.list_organisation_invitations
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_invitations(organisation_id)
-- The portal's outstanding-invitations view. This is what replaces the 'invited'
-- membership state a bearer token cannot produce: the answer to "who have we
-- invited and not heard back from" is a list of live invitations, not a list of
-- half-joined people.
--
-- Returns invitation_id, which IS the token. That is deliberate: an admin who
-- minted a link needs to re-share or revoke it, and the gate below already
-- restricts this to admins of that organisation.
--
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_pending_capture_requests.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_invitations(p_organisation_id uuid)
returns table (
    invitation_id uuid,
    offered_role  public.organisation_role,
    expiry        timestamptz,
    max_uses      integer,
    used_count    integer,
    revoked_at    timestamptz,
    created_at    timestamptz,
    created_by    uuid
)
language sql
stable
security definer
set search_path = ''
as $$
    select i.id, i.role, i.expiry, i.max_uses, i.used_count,
           i.revoked_at, i.created_at, i.created_by
      from public.organisation_invitation i
     where i.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by i.created_at desc;
$$;

comment on function public.list_organisation_invitations(uuid) is
    'ADR-0055 — the admin view of outstanding organisation invitations, replacing the invited-member list a bearer token cannot produce. Returns the token itself so an admin can re-share or revoke. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_invitations(uuid) from public, anon;
grant execute on function public.list_organisation_invitations(uuid)  to authenticated;
```

- [ ] **Step 8: Write set_organisation_role, remove_organisation_member, reinstate_organisation_member and list_organisation_members**

Create `supabase/schema/functions/set_organisation_role.sql`:

```sql
-- public.set_organisation_role
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_role(organisation_id, account_id, role)
-- Admin-gated. Refuses to remove the LAST active admin — an organisation with
-- no admin is unmanageable and has a live subscription attached to it.
--
-- THE ORGANISATION ROW IS LOCKED BEFORE THE COUNT. The last-admin guard counts
-- rows it does not write, which is textbook write skew: under READ COMMITTED (and
-- under REPEATABLE READ — Postgres detects write skew only at SERIALIZABLE) two
-- concurrent calls demoting or removing DIFFERENT admins each see one survivor,
-- both pass, and the organisation lands on zero active admins. Since
-- is_organisation_admin gates invite, role-set, reinstate and every seat write,
-- that state cannot be recovered through any RPC. Locking the organisation row
-- makes set_organisation_role, remove_organisation_member and
-- reinstate_organisation_member mutually exclusive per organisation; all three
-- take the SAME lock FIRST, so they cannot deadlock against one another.
--
-- IT ONLY TOUCHES AN ACTIVE MEMBER, AND IT SAYS SO WHEN IT TOUCHES NOBODY. The
-- state filter and the row-count check are one fix seen from two sides. Without
-- the filter, granting 'admin' to a REMOVED account writes role = 'admin' onto
-- the removed row — the state='removed'/role='admin' combination that
-- remove_organisation_member's comment declares unreachable and that
-- list_organisation_members hands straight to the portal. Without the row-count
-- check, a mistyped account id or a grant to somebody who has not yet redeemed
-- their invitation matches zero rows, returns void, and writes an audit entry
-- corroborating a change that never happened. The audit append moves inside the
-- success branch for the same reason.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_role(
    p_organisation_id uuid,
    p_account_id      uuid,
    p_role            public.organisation_role
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_admins  int;
    v_changed boolean := false;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'set_organisation_role: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    if p_role = 'member' then
        select count(*) into v_admins
          from public.organisation_membership m
         where m.organisation_id = p_organisation_id
           and m.role = 'admin' and m.state = 'active'
           and m.account_id <> p_account_id;
        if v_admins = 0 then
            raise exception 'set_organisation_role: refusing to demote the last active admin';
        end if;
    end if;

    update public.organisation_membership
       set role = p_role
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state = 'active';

    get diagnostics v_changed = row_count;
    if not v_changed then
        raise exception 'set_organisation_role: % has no ACTIVE membership row in %; mint an invitation or reinstate them instead',
            p_account_id, p_organisation_id;
    end if;

    perform public._audit_append(
        null, 'organisation.role_set', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id, 'role', p_role)
    );
end;
$$;

comment on function public.set_organisation_role(uuid, uuid, public.organisation_role) is
    'ADR-0055 — admin grants or revokes organisation governance. Refuses to demote the last active admin, under a lock on the organisation row so two concurrent demotions cannot leave zero admins. Only ever touches an ACTIVE membership row, and raises rather than reporting success when it changed nothing.';

revoke execute on function public.set_organisation_role(uuid, uuid, public.organisation_role) from public, anon;
grant execute on function public.set_organisation_role(uuid, uuid, public.organisation_role)  to authenticated;
```

Create `supabase/schema/functions/remove_organisation_member.sql`:

```sql
-- public.remove_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- remove_organisation_member(organisation_id, account_id)
-- Admin-gated. Stamps 'removed'. Refuses to remove the last active admin.
-- Idempotent.
--
-- THIS BODY IS REBUILT IN PLACE LATER IN THE SLICE, and that is deliberate.
-- Founder decision D1, 2026-07-28: removal frees the seat AND releases the
-- sponsorship riding on it. The sweep that does so reads licence.organisation_id
-- and licence.product and calls _release_sponsored_receive — none of which exist
-- yet. The rebuild adds the sweep between the state stamp and the audit append;
-- nothing written here is removed by it.
--
-- THE ORGANISATION ROW IS LOCKED BEFORE THE COUNT, for the same write-skew reason
-- spelled out in set_organisation_role: the last-admin guard counts rows it does
-- not write, so two concurrent removals of DIFFERENT admins both pass and leave
-- zero active admins — a state no RPC can recover from, because
-- is_organisation_admin gates reinstatement, invitation and every seat write.
--
-- IT NEVER REPORTS SUCCESS FOR A REMOVAL THAT DID NOT HAPPEN. The prior state is
-- resolved first: no membership row at all raises (a mistyped account id, or an
-- account belonging to a different organisation, must not come back as success
-- with a corroborating audit entry); an already-removed member returns silently,
-- which is what idempotent means here and is why it audits nothing the second
-- time. Only a genuine state change appends. That is remove_member.sql's pattern,
-- and reinstate_organisation_member's.
--
-- REMOVAL IS TERMINAL, and it deliberately does NOT reset role. The removed row
-- keeps whatever role it held, because the row is a record of what this account
-- was, and rewriting it would lose that. Normalising the role is
-- reinstate_organisation_member's job — it brings the account back as 'member'
-- whatever it was, so a departed admin cannot recover governance by being let
-- back in. Nothing else in the system reads role on a 'removed' row:
-- is_organisation_admin requires state = 'active', set_organisation_role only
-- ever touches an ACTIVE row, and accept_organisation_invitation refuses a
-- removed account outright.
-- ---------------------------------------------------------------------------
create or replace function public.remove_organisation_member(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_admins      int;
    v_prior_state public.organisation_member_state;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'remove_organisation_member: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    select m.state into v_prior_state
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.account_id = p_account_id;
    if v_prior_state is null then
        raise exception 'remove_organisation_member: % has no membership row in %',
            p_account_id, p_organisation_id;
    end if;
    if v_prior_state = 'removed' then
        return;   -- idempotent: already gone, nothing changed, nothing audited
    end if;

    select count(*) into v_admins
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.role = 'admin' and m.state = 'active'
       and m.account_id <> p_account_id;
    if v_admins = 0 then
        raise exception 'remove_organisation_member: refusing to remove the last active admin';
    end if;

    update public.organisation_membership
       set state = 'removed', removed_at = now()
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state <> 'removed';

    perform public._audit_append(
        null, 'organisation.member_removed', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id)
    );
end;
$$;

comment on function public.remove_organisation_member(uuid, uuid) is
    'ADR-0055 — admin removes a member (state -> removed; terminal for every invitation token). Role is deliberately NOT reset: reinstate_organisation_member normalises it to member on the way back in. Raises on an account with no membership row; an already-removed member is a silent no-op. Locks the organisation row so two concurrent removals cannot strand the organisation with zero admins.';

revoke execute on function public.remove_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.remove_organisation_member(uuid, uuid)  to authenticated;
```

Create `supabase/schema/functions/reinstate_organisation_member.sql`:

```sql
-- public.reinstate_organisation_member
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- reinstate_organisation_member(organisation_id, account_id)
--
-- THE ONLY PATH FROM 'removed' BACK TO 'active'. Founder decision, 2026-07-27:
-- removal is terminal for every invitation token, however fresh, so readmission
-- has to be a named admin act rather than something a departed member can do to
-- themselves by finding a link. accept_organisation_invitation refuses a removed
-- account outright and has no timestamp comparison to game.
--
-- IT RESTORES MEMBERSHIP AS 'member', WHATEVER THE ROLE WAS AT REMOVAL. This is
-- the safe default and it is deliberate. Removal does not reset role, so a
-- removed admin's row still reads 'admin'; if reinstatement preserved that, an
-- admin who was removed for cause would recover full seat and sponsorship
-- control the moment somebody let them back in. Re-granting admin is a separate,
-- deliberate set_organisation_role call, which is audited on its own.
--
-- IT DOES NOT RESET joined_at. Founder decision D5, 2026-07-28: joined_at means
-- ORIGINAL TENURE. An earlier draft stamped it now() alongside the state, which
-- destroyed the only record of when the member first joined and pushed every
-- readmitted member to the end of list_organisation_members' `order by
-- m.joined_at` carrying a timestamp indistinguishable from a fresh join. It also
-- contradicted the sibling function: remove_organisation_member preserves role on
-- the removed row precisely because "the row is a record of what this account
-- was", and the same argument applies verbatim here. If a rejoin instant is ever
-- genuinely wanted, it is a separate reinstated_at column, not a clobber of this
-- one. removed_at IS cleared, because it is a record of a removal that has been
-- undone; joined_at is a record of a join that still stands.
--
-- Admin-gated, and idempotent in both directions: the UPDATE is filtered on
-- state = 'removed', so re-calling it on somebody already active changes
-- nothing — in particular it cannot demote an active admin to 'member'. It takes
-- the same organisation-row lock its two siblings take, in the same order, so a
-- reinstatement cannot interleave with a concurrent removal or demotion and the
-- three can never deadlock against one another.
--
-- Fails loud when there is no membership row at all. Reinstatement readmits
-- somebody who was in; it is not a back door for minting a membership without an
-- invitation. Use create_organisation_invitation for that.
-- ---------------------------------------------------------------------------
create or replace function public.reinstate_organisation_member(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prior_state public.organisation_member_state;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'reinstate_organisation_member: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    select m.state into v_prior_state
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.account_id = p_account_id;
    if v_prior_state is null then
        raise exception 'reinstate_organisation_member: % has no membership row in %; mint an invitation instead',
            p_account_id, p_organisation_id;
    end if;

    update public.organisation_membership
       set state      = 'active',
           removed_at = null,
           role       = 'member'
           -- joined_at is deliberately NOT written. See the note above.
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state = 'removed';   -- idempotent, and never touches an active admin

    if v_prior_state = 'removed' then
        perform public._audit_append(
            null, 'organisation.member_reinstated', 'organisation', p_organisation_id,
            jsonb_build_object('account_id', p_account_id, 'role', 'member')
        );
    end if;
end;
$$;

comment on function public.reinstate_organisation_member(uuid, uuid) is
    'ADR-0055 — admin readmits a removed member. The ONLY path from removed back to active, because removal is terminal for every invitation token. Restores the membership as ''member'' whatever the role was at removal, so a removed admin does not recover governance by being let back in; re-granting admin is a separate set_organisation_role call. Does NOT reset joined_at: that stamp is original tenure, so a readmitted member does not sort as a fresh joiner. Admin-gated and idempotent; raises when there is no membership row.';

revoke execute on function public.reinstate_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.reinstate_organisation_member(uuid, uuid)  to authenticated;
```

Create `supabase/schema/functions/list_organisation_members.sql`:

```sql
-- public.list_organisation_members
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_members(organisation_id)
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_pending_capture_requests.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_members(p_organisation_id uuid)
returns table (
    account_id uuid,
    role       public.organisation_role,
    state      public.organisation_member_state,
    joined_at  timestamptz,
    removed_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id, m.role, m.state, m.joined_at, m.removed_at
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by m.joined_at;
$$;

comment on function public.list_organisation_members(uuid) is
    'ADR-0055 — the admin roster read. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_members(uuid) from public, anon;
grant execute on function public.list_organisation_members(uuid)  to authenticated;
```

- [ ] **Step 9: Register the nine function files in `supabase/config.toml`**

Seven are `language plpgsql` and belong in the first group: `accept_organisation_invitation.sql`, `create_organisation_invitation.sql`, `peek_organisation_invitation.sql`, `reinstate_organisation_member.sql`, `remove_organisation_member.sql`, `revoke_organisation_invitation.sql`, `set_organisation_role.sql`. Two are `language sql` and belong in the second: `list_organisation_invitations.sql`, `list_organisation_members.sql`.

Note that `peek_organisation_invitation` is `plpgsql` even though its Click counterpart `peek_invite` is `language sql` — the token-shape guard has to run before the uuid cast, which a `language sql` body cannot express. That also means it carries no topological ordering constraint at all.

All seven `plpgsql` files here call `public.is_organisation_admin`, which is `language sql`, but `apply-order` emits **every** `plpgsql` file before **any** `sql` file and a `plpgsql` body resolves its references at run time, not at definition time — so none of them imposes an ordering constraint on it.

The ordering rule that does bite is `sql`-calls-`sql`, and **both `language sql` files added here are subject to it**: `list_organisation_invitations` and `list_organisation_members` each call `public.is_organisation_admin` in their `where` clause, and `is_organisation_admin` is itself `language sql` (Task 1). A `language sql` body is fully parsed and its function references resolved at CREATE time, so `is_organisation_admin.sql` genuinely must be emitted before both — place either of them above it by hand and a fresh `[db.seed] sql_paths` apply dies with `function public.is_organisation_admin(uuid) does not exist`. That edge is already handled and nobody has to reason about it: `apply_order()` scans every body for `public.<name>(` and topologically sorts the `sql` group, so it derives the placement itself. **The sync check below is the authority, not this paragraph** — run it after every `config.toml` edit and move your lines to whatever positions `apply-order` chose.

Place the nine lines, then let the sync check decide the exact positions:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 10: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/migrations/0104_organisation_foundation.sql
psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/migrations/0105_organisation_invitation.sql
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0105_organisation_invitation.test.sql
```
Expected: PASS, ending with `NOTICE: 0105 organisation invitation: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 11: Commit**

```bash
git add supabase/config.toml supabase/migrations/0105_organisation_invitation.sql supabase/schema/functions/create_organisation_invitation.sql supabase/schema/functions/peek_organisation_invitation.sql supabase/schema/functions/accept_organisation_invitation.sql supabase/schema/functions/revoke_organisation_invitation.sql supabase/schema/functions/list_organisation_invitations.sql supabase/schema/functions/set_organisation_role.sql supabase/schema/functions/remove_organisation_member.sql supabase/schema/functions/reinstate_organisation_member.sql supabase/schema/functions/list_organisation_members.sql supabase/tests/0105_organisation_invitation.test.sql
git commit -m "feat(org): token-based organisation invitations with terminal removal and admin-gated reinstatement"
```

---

### Task 3: Organisation-owned seats

**Files:**
- Create: `supabase/migrations/0106_organisation_owned_seats.sql`
- Modify: `supabase/schema/functions/is_licence_owner.sql`
- Modify: `supabase/schema/functions/_licence_applies_to_click.sql`
- Create: `supabase/schema/functions/sync_organisation_subscription.sql`
- Create: `supabase/schema/functions/list_organisation_seats.sql`
- Test: `supabase/tests/0106_organisation_owned_seats.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)` from Task 1, the invitation RPCs from Task 2; existing `public.subscription`, `public.licence`, `public.assign_licence(uuid, uuid)`, `public.accept_licence(uuid)`, `public.revoke_licence(uuid)`, `public.create_click(text, public.click_category)`, `public.create_invite(uuid, timestamptz, text)`, `public.join_click(text)`, `public.accept_capture(uuid)`.
- Produces:
  - `public.licence_product` enum: `photographer | streaming`
  - `public.licence.product` column, `public.licence.organisation_id` column, `public.subscription.organisation_id` column
  - `public.is_licence_owner(p_licence_id uuid) returns boolean` — now also true for an admin of the owning organisation
  - `public._licence_applies_to_click(p_account_id uuid, p_click_id uuid) returns boolean` — the paid arm now requires `product = 'photographer'`
  - `public.sync_organisation_subscription(p_organisation_id uuid, p_external_ref text, p_photographer_seats int, p_streaming_seats int, p_tier text, p_renews_at timestamptz) returns uuid`
  - `public.list_organisation_seats(p_organisation_id uuid) returns table(licence_id uuid, product public.licence_product, assignee_id uuid)`

The existing `owner_id` columns become nullable, with a check that exactly one owner is set. Every existing row keeps an account owner and is backfilled `product = 'photographer'`, because every seat that exists today is a capture seat.

**Adding a product axis silently escalates receive seats into capture seats, and that must be closed in the same task that opens it.** `_licence_applies_to_click` grants capture on **any** `kind = 'paid'` row assigned to the account, with no product predicate. `accept_capture` is granted to `authenticated` and gated only on membership, so the moment a `streaming` seat exists, a sponsored parent admitted to any Click can call `accept_capture` and self-grant `can_capture` — a receive-only R49 licence buying the R99 photographer role, in every Click they are a member of. The predicate is therefore rebuilt here, in place, from its true-latest definition (`0007_clicks_membership_optin.sql`), adding `product = 'photographer'` to the paid arm. Task 5's test asserts the escalation is actually closed; this task's test asserts a real photographer seat still works, so the tightening cannot go too far unnoticed.

**Apply order matters for the `language sql` files, and it is worth knowing which ones.** Three functions in this slice reference columns migration 0106 creates, and they fail in two different ways depending on their language.

The **`language sql`** files fail at CREATE time, loudly, because a SQL-language body is fully parsed and analysed when the function is created: `is_licence_owner.sql` (rebuilt in Step 4, references `l.organisation_id`), `list_organisation_seats.sql` (Step 6, references `l.product` and `l.organisation_id`) and `_flow_pool_for_publisher.sql` (Task 4, references both). Applying those ahead of 0106 dies with `column l.organisation_id does not exist` / `column l.product does not exist`, naming the file. That is the correct failure — no silent fallbacks.

`_licence_applies_to_click` is **`language plpgsql`**, so its body is not resolved at definition time: applied ahead of 0106 it is created cleanly and fails only at the first call, at runtime. That is the quieter failure and the one worth being warned about, because the file that *looks* implicated applies without complaint.

None of this bites when the plan is followed: every verify block below applies migrations before the canonical function set, and both the CI bootstrap and the CLI seed path do the same. It is written down so a deploy-ordering failure is diagnosed at the file that actually raised it.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0106_organisation_owned_seats.test.sql`:

```sql
-- 0106_organisation_owned_seats.test.sql
--
-- Contract under test:
--   A. sync_organisation_subscription mints the right seat counts per product.
--   B. It is idempotent on (provider, external_ref) — a replay does not duplicate.
--   C. An organisation ADMIN passes is_licence_owner for an org-owned seat;
--      a plain member and a stranger do not.
--   D. An admin can assign an org seat, and the assignee can accept it.
--   E. Reducing the seat count to at least the ASSIGNED count reclaims only
--      UNASSIGNED seats.
--   E2. Reducing a PHOTOGRAPHER count BELOW the assigned count RAISES, names the
--      product, and changes nothing (founder decision D4).
--   E3. The same for STREAMING, so the two products cannot diverge.
--   F. A non-admin cannot sync the organisation's subscription.
--   G. REGRESSION on the capture-escalation fix: adding product='photographer' to
--      the paid arm of _licence_applies_to_click must not break the thing it is
--      supposed to allow. A staffer holding an org PHOTOGRAPHER seat can still
--      accept_capture in a school Click. (The negative half — a streaming seat
--      must NOT admit — is asserted in 0108, where a sponsored parent exists.)
--   H. STRUCTURAL: sync_organisation_subscription locks the organisation row and
--      then the seat rows, in that order, so D4's pre-flight and the surplus
--      DELETE cannot be raced by a concurrent seat assignment.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_staff  uuid := gen_random_uuid();
    v_other  uuid := gen_random_uuid();
    v_org    uuid;
    v_token  text;
    v_sub    uuid;
    v_sub2   uuid;
    v_lic    uuid;
    v_lic2   uuid;
    v_click  uuid;
    v_ctok   text;
    v_cap    boolean;
    v_n      int;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 's-admin@test.local'),
        (v_staff, 's-staff@test.local'),
        (v_other, 's-other@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('s-admin@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('s-staff@test.local');
    perform pg_temp.become(v_other); perform public.create_account('s-other@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    v_token := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_staff);
    perform public.accept_organisation_invitation(v_token);

    -- A. Mint seats.
    perform pg_temp.become(v_admin);
    v_sub := public.sync_organisation_subscription(v_org, 'web-greenfield-001', 3, 5, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 3, 'A: expected 3 photographer seats, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming';
    assert v_n = 5, 'A: expected 5 streaming seats, got ' || v_n;

    -- B. Idempotent replay.
    v_sub2 := public.sync_organisation_subscription(v_org, 'web-greenfield-001', 3, 5, 'org', null);
    assert v_sub2 = v_sub, 'B: replay minted a second subscription';
    select count(*) into v_n from public.licence l where l.organisation_id = v_org;
    assert v_n = 8, 'B: replay duplicated seats, total is ' || v_n;

    -- C. Ownership predicate.
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' limit 1;
    perform pg_temp.become(v_admin);
    assert public.is_licence_owner(v_lic), 'C: org admin does not own an org seat';
    perform pg_temp.become(v_staff);
    assert not public.is_licence_owner(v_lic), 'C: plain member owns an org seat';
    perform pg_temp.become(v_other);
    assert not public.is_licence_owner(v_lic), 'C: stranger owns an org seat';

    -- D. Assign and accept.
    perform pg_temp.become(v_admin);
    perform public.assign_licence(v_lic, v_staff);
    perform pg_temp.become(v_staff);
    perform public.accept_licence(v_lic);
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'D: seat not assigned to the staffer';

    -- E. Shrink DOWN TO the assigned count: the assigned seat survives and an
    --    unassigned one is reclaimed. One photographer seat is assigned (v_lic,
    --    case D), so 3 -> 2 is legal and deletes exactly one unassigned seat.
    perform pg_temp.become(v_admin);
    perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 5, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 2, 'E: expected 2 photographer seats after shrink, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.id = v_lic and l.assignee_id = v_staff;
    assert v_n = 1, 'E: shrink reclaimed the ASSIGNED seat';

    -- E2. Shrink BELOW the assigned count: raise, name the product, change
    --     nothing. Founder decision D4 — an in-use seat is not silently left
    --     behind while the subscription records a count it does not hold. One
    --     photographer seat is assigned, so 2 -> 0 must be refused.
    v_raised := false;
    begin
        perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 0, 5, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'E2: a downgrade below the assigned photographer count did not raise';
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer';
    assert v_n = 2, 'E2: the refused downgrade still deleted photographer seats, got ' || v_n;
    select s.paid_seat_count into v_n from public.subscription s where s.id = v_sub;
    assert v_n = 7, 'E2: the refused downgrade still rewrote paid_seat_count, got ' || v_n;

    -- E3. The same rule for STREAMING. Assign one streaming seat first, then try
    --     to cancel every streaming seat. Both products must behave identically;
    --     streaming is the one that funds a receive entitlement, so this is the
    --     half that would otherwise leave a parent receiving for nothing.
    --
    --     THE SEAT IS ASSIGNED BY A DIRECT COLUMN WRITE, AND IT HAS TO BE. There is
    --     no RPC that can assign an organisation streaming seat at this point in
    --     the slice, and there deliberately never will be a generic one: Task 5
    --     makes assign_licence and transfer_licence REFUSE an organisation
    --     streaming seat, because handing one out without the matching entitlement
    --     write bills the school for a seat that funds nothing. sponsor_stream_seat
    --     is the only path that may assign one, and it does not exist until Task 5.
    --     Stamping the column writes exactly what the D4 pre-flight reads, which is
    --     all this case is about. (revoke_licence still frees a streaming seat and
    --     is used below — freeing one is not handing one out.)
    select l.id into v_lic2 from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    update public.licence set assignee_id = v_staff where id = v_lic2;
    v_raised := false;
    begin
        perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 0, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'E3: a downgrade below the assigned streaming count did not raise';
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming';
    assert v_n = 5, 'E3: the refused downgrade still deleted streaming seats, got ' || v_n;
    --     And the legal shrink still works: 5 -> 1 leaves the one assigned seat.
    perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 1, 'org', null);
    select count(*) into v_n from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming';
    assert v_n = 1, 'E3: the legal streaming shrink did not reclaim, got ' || v_n;
    select count(*) into v_n from public.licence l
      where l.id = v_lic2 and l.assignee_id = v_staff;
    assert v_n = 1, 'E3: the legal streaming shrink reclaimed the ASSIGNED seat';
    --     Put the streaming seat back so case F and case G start from a clean
    --     inventory: revoke it and restore the original counts.
    perform public.revoke_licence(v_lic2);
    perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 2, 5, 'org', null);

    -- F. Non-admin cannot sync.
    perform pg_temp.become(v_staff);
    v_raised := false;
    begin
        perform public.sync_organisation_subscription(v_org, 'web-greenfield-001', 9, 9, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: a plain member synced the organisation subscription';

    -- G. A real photographer seat still admits capture. The staffer accepted
    --    v_lic (an org photographer seat) in case D. Put them in a SCHOOL Click
    --    so the free_personal arm (family-category only) cannot mask the result:
    --    if this passes, it passed on the paid+photographer arm and nothing else.
    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('greenfield-3b'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '1 day', null);
    perform pg_temp.become(v_staff);
    perform public.join_click(v_ctok);
    perform public.accept_capture(v_click);
    select m.can_capture into v_cap from public.membership m
      where m.click_id = v_click and m.account_id = v_staff;
    assert v_cap, 'G: an org photographer seat no longer admits capture';

    -- H. STRUCTURAL: the reconcile takes its row locks, in the order the lock
    --    hierarchy names — the ORGANISATION row first, then the seat rows. A single
    --    transaction has one session, so the write skew this prevents (a concurrent
    --    sponsor_stream_seat assigning one of the seats the pre-flight counted as
    --    unassigned, making the surplus DELETE under-run after paid_seat_count has
    --    already been lowered) cannot be exhibited behaviourally here. Asserting the
    --    shipped text is the honest alternative, and it is the same device 0105 case
    --    P uses for the governance trio. The doubled pattern requires BOTH locks:
    --    the organisation lock alone would leave the seat rows unprotected.
    assert pg_get_functiondef(to_regprocedure(
             'public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz)'))
             like '%for update%for update%',
        'H: sync_organisation_subscription does not lock the organisation row and then the seat rows';

    raise notice '0106 organisation owned seats: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0106_organisation_owned_seats.test.sql
```
Expected: FAIL at case A with `function public.sync_organisation_subscription(uuid, unknown, integer, integer, unknown, unknown) does not exist`, and a non-zero exit. Note that this is the first failure, **not** `column l.organisation_id does not exist`: the `sync_organisation_subscription` call runs before any statement that touches `l.organisation_id`, so the missing function is what aborts the block. The argument list in that message is what Postgres prints, not the declared signature — `v_org` is a `uuid` variable and the two seat counts are integer literals, but `'web-greenfield-001'`, `'org'` and `null` are unresolved literals and render as `unknown`.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0106_organisation_owned_seats.sql`:

```sql
-- 0106_organisation_owned_seats.sql
--
-- ADR-0055 — a subscription and a seat may be owned by an ORGANISATION rather
-- than by one human account, so a school's licensing outlives whoever bought it.
--
-- owner_id becomes nullable and a check enforces EXACTLY ONE owner. Every
-- existing row keeps its account owner untouched.
--
-- licence gains a product axis. The existing `kind` carries free-vs-paid; the
-- new `product` carries WHAT the seat entitles you to (ADR-0042: the R99
-- photographer licence, or the R49 streaming licence). Existing seats are all
-- capture seats and backfill to 'photographer'.

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'licence_product'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.licence_product as enum ('photographer', 'streaming');
  end if;
end $$;

-- ON DELETE RESTRICT, NOT CASCADE, ON BOTH, AND THAT IS A CORRECTNESS CHOICE.
-- A cascade here would be a seat-destroying path that no function in
-- supabase/schema/functions can see: deleting one organisation row would remove
-- every funding seat without any release, leaving each sponsored parent at
-- status='active', source='school_sponsored' with nothing paying for them and no
-- way back — _release_sponsored_receive needs a licence row to work from, and by
-- then there is none. The organisation lifecycle is modelled as `state`
-- (active/suspended/closed), not as row deletion, and nothing in this slice
-- deletes an organisation, so the cascade bought nothing and cost the invariant.
-- RESTRICT makes the attempt fail loudly instead. Closure is what state='closed'
-- is for.
alter table public.subscription
    add column if not exists organisation_id uuid references public.organisation (id) on delete restrict;

alter table public.licence
    add column if not exists organisation_id uuid references public.organisation (id) on delete restrict,
    add column if not exists product public.licence_product not null default 'photographer';

-- Backfill is implicit in the DEFAULT above; state it for the reader.
update public.licence set product = 'photographer' where product is null;

alter table public.subscription alter column owner_id drop not null;
alter table public.licence      alter column owner_id drop not null;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'subscription_exactly_one_owner') then
    alter table public.subscription add constraint subscription_exactly_one_owner check (
        (owner_id is not null and organisation_id is null) or
        (owner_id is null and organisation_id is not null)
    );
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'licence_exactly_one_owner') then
    alter table public.licence add constraint licence_exactly_one_owner check (
        (owner_id is not null and organisation_id is null) or
        (owner_id is null and organisation_id is not null)
    );
  end if;
end $$;

create index if not exists subscription_organisation_idx on public.subscription (organisation_id);
create index if not exists licence_organisation_idx      on public.licence (organisation_id);
create index if not exists licence_product_idx           on public.licence (product);

comment on column public.licence.product is
    'ADR-0042 / ADR-0055 — what the seat entitles you to: photographer (R99, shoot and publish, 200 GB of Flow into the pool) or streaming (R49, receive only). Orthogonal to kind, which carries free-vs-paid.';
comment on column public.licence.organisation_id is
    'ADR-0055 — the owning organisation when the seat is institutional. Exactly one of owner_id / organisation_id is set. ON DELETE RESTRICT deliberately: cascading would destroy funding seats without routing them through _release_sponsored_receive, which is the one non-function path that could strand a sponsored entitlement. An organisation is closed by state, never by deletion.';
```

- [ ] **Step 4: Rebuild is_licence_owner from its true-latest definition**

Replace the body of `supabase/schema/functions/is_licence_owner.sql` (keep the file's existing ADR-0050 header comment block above it):

```sql
-- ---------------------------------------------------------------------------
-- is_licence_owner(licence_id) — may the caller assign / revoke / transfer it?
-- Two arms (ADR-0055):
--   personal seat — the caller IS the owner account
--   organisation seat — the caller is an ACTIVE ADMIN of the owning organisation
-- A plain organisation member is not an owner.
-- ---------------------------------------------------------------------------
create or replace function public.is_licence_owner(p_licence_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.licence l
        where l.id = p_licence_id
          and (
                l.owner_id = auth.uid()
             or (l.organisation_id is not null
                 and public.is_organisation_admin(l.organisation_id))
          )
    );
$$;

comment on function public.is_licence_owner(uuid) is
    'data-model.md §8.2 / ADR-0055 — true when the caller owns the seat: the owning account, or an active admin of the owning organisation.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.is_licence_owner(uuid)    from public, anon;
grant execute on function public.is_licence_owner(uuid)     to authenticated;
```

- [ ] **Step 5: Rebuild _licence_applies_to_click and close the capture escalation**

Replace the function body in `supabase/schema/functions/_licence_applies_to_click.sql`, keeping the file's existing ADR-0050 header block above it. The base is its true-latest definition (`0007_clicks_membership_optin.sql` — it has been defined exactly once and never revised), and the **only** change is the `product` predicate on the paid arm:

```sql
-- ---------------------------------------------------------------------------
-- _licence_applies_to_click(account_id, click_id) — internal helper.
--   The deferred capture-licence rule (§6.1): does the account hold a licence
--   APPLICABLE to this Click?
--     * paid PHOTOGRAPHER (assigned to, or owned by, the account) → any Click.
--     * free_personal (owned by the account) → family-category Click only.
--
--   ADR-0055: the product predicate on the paid arm is load-bearing, not tidying.
--   Before migration 0106 every paid seat was a capture seat, so `kind = 'paid'`
--   was a complete test. It is not any more. A school-sponsored parent holds a
--   paid STREAMING seat — a receive-only R49 licence — and accept_capture is
--   granted to `authenticated` and gated only on membership. Without this
--   predicate that parent could self-grant can_capture in every Click they
--   belong to, buying the R99 photographer role for R49. Removing this line
--   re-opens a privilege escalation; it is not a performance filter.
--
--   Existing rows are unaffected: 0106 backfills product = 'photographer' for
--   every seat that predates it, because every seat that predates it is a
--   capture seat.
--   SECURITY DEFINER helper, search_path-pinned, internal (no client grant).
-- ---------------------------------------------------------------------------
create or replace function public._licence_applies_to_click(
    p_account_id uuid,
    p_click_id   uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    select c.category into v_category from public.click c where c.id = p_click_id;
    if v_category is null then
        return false;
    end if;

    -- A paid PHOTOGRAPHER licence assigned to (or owned by) the account applies
    -- to any Click. A paid STREAMING licence applies to none: it is a receive
    -- entitlement and confers no capture right anywhere.
    if exists (
        select 1 from public.licence l
        where l.kind = 'paid'
          and l.product = 'photographer'
          and (l.assignee_id = p_account_id or l.owner_id = p_account_id)
    ) then
        return true;
    end if;

    -- A free_personal licence applies only to a family-category Click.
    if v_category = 'family' and exists (
        select 1 from public.licence l
        where l.kind = 'free_personal'
          and l.owner_id = p_account_id
    ) then
        return true;
    end if;

    return false;
end;
$$;

comment on function public._licence_applies_to_click(uuid, uuid) is
    'data-model.md §6.1 / ADR-0055 — the deferred capture-licence rule: paid PHOTOGRAPHER (any Click), free_personal (family-category Click only). A paid STREAMING seat confers no capture right anywhere; without that predicate a sponsored parent could self-grant can_capture through accept_capture.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _licence_applies_to_click is an internal helper: revoked from all client
-- roles (only the SECURITY DEFINER callers above invoke it).
-- ===========================================================================
revoke execute on function public._licence_applies_to_click(uuid, uuid)        from public, anon, authenticated;
```

- [ ] **Step 6: Write sync_organisation_subscription and list_organisation_seats**

Create `supabase/schema/functions/sync_organisation_subscription.sql`:

```sql
-- public.sync_organisation_subscription
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- sync_organisation_subscription(org, external_ref, photographer_seats,
--                                streaming_seats, tier, renews_at) -> sub id
-- The organisation sibling of sync_subscription. Admin-gated, idempotent on
-- (provider, external_ref), provider is always 'web'. Reconciles seat counts
-- PER PRODUCT: mints missing seats, and reclaims only UNASSIGNED surplus — an
-- in-use seat is never pulled out from under its holder.
--
-- A DOWNGRADE BELOW THE ASSIGNED COUNT RAISES. Founder decision D4, 2026-07-28.
-- The inherited sync_subscription deletes only surplus seats with a null
-- assignee_id and falls through silently when the surplus is smaller than the
-- shortfall. That was harmless while every seat was a capture seat: an unreclaimed
-- capture seat confers nothing the server pays for. It stops being harmless the
-- moment a seat funds a RECEIVE entitlement, because the delivery gate reads
-- entitlement status alone and never looks at a licence or a subscription. A
-- school syncing (org, ref, 0, 0) would record zero paid seats while five
-- sponsored parents kept receiving indefinitely, with nothing anywhere to
-- reconcile it later. So the shortfall is made explicit instead: the pre-flight
-- below counts assigned seats per product BEFORE anything is written and raises,
-- naming the product and the number that must be withdrawn or revoked first. No
-- silent fallback; the admin fixes it, and the same rule applies to photographer
-- seats so the two products do not diverge.
--
-- The pre-flight runs before the subscription upsert on purpose. A raise inside
-- the loop would roll the whole call back anyway, but validating first means the
-- error is about the request rather than about a half-applied reconcile.
--
-- IT LOCKS, IN THE ORDER THE HIERARCHY NAMES: ORGANISATION, THEN LICENCE. The D4
-- pre-flight counts rows it does not write and the surplus DELETE writes rows it
-- did not count, which is the same write-skew shape set_organisation_role is
-- locked against. Unlocked, a sponsor_stream_seat committing between the count and
-- the DELETE assigns one of the seats the pre-flight counted as free, the DELETE
-- matches fewer rows than the surplus, and paid_seat_count has already been
-- lowered by the upsert — precisely the state D4 exists to make impossible. So the
-- organisation row is locked first (which makes this mutually exclusive with the
-- governance trio and with the D1 seat sweep), and then every seat on this
-- subscription is locked in a stable id order before anything is counted.
--
-- AND THE DELETE CHECKS ITS OWN ROW COUNT ANYWAY. The lock is the fix; the count
-- check is what makes the failure LOUD rather than silent if the lock is ever
-- removed, reordered or defeated by a path nobody anticipated. An under-run raises
-- and the whole call rolls back. No silent fallback.
--
-- The audit append is unconditional, deliberately, and this differs from
-- revoke_organisation_invitation on purpose: a reconcile RECORDS THE ACT of an
-- administrator asserting a seat count, exactly as withdraw_stream_sponsorship
-- audits the act of withdrawing whether or not anything lapsed. "The admin asked
-- for 3 and 5 again" is a fact worth keeping; it is not a claim that anything
-- changed.
-- ---------------------------------------------------------------------------
create or replace function public.sync_organisation_subscription(
    p_organisation_id    uuid,
    p_external_ref       text,
    p_photographer_seats integer,
    p_streaming_seats    integer,
    p_tier               text default null,
    p_renews_at          timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sub_id   uuid;
    v_owner    uuid;
    v_product  public.licence_product;
    v_want     integer;
    v_have     integer;
    v_assigned integer;
    v_deleted  integer;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'sync_organisation_subscription: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_external_ref is null or btrim(p_external_ref) = '' then
        raise exception 'sync_organisation_subscription: external_ref must be non-empty'
            using errcode = '23502';
    end if;
    if p_photographer_seats < 0 or p_streaming_seats < 0 then
        raise exception 'sync_organisation_subscription: seat counts must be >= 0';
    end if;

    -- LOCK ORDER STEP 1 — ORGANISATION. Serialises this reconcile against the
    -- governance trio and against remove_organisation_member's D1 seat sweep.
    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    -- PRE-FLIGHT (D4): refuse a downgrade that would strand assigned seats.
    select s.id into v_sub_id
      from public.subscription s
     where s.provider = 'web' and s.external_ref = p_external_ref;

    if v_sub_id is not null then
        -- LOCK ORDER STEP 2 — LICENCE. Every seat on this subscription, in a stable
        -- id order so two reconciles can never take them in opposite orders, held
        -- from before the count until the transaction ends. This is what stops a
        -- concurrent assignment turning the surplus DELETE below into an under-run.
        perform 1 from public.licence l
          where l.subscription_id = v_sub_id
          order by l.id
            for update;

        foreach v_product in array array['photographer', 'streaming']::public.licence_product[]
        loop
            v_want := case when v_product = 'photographer'
                           then p_photographer_seats else p_streaming_seats end;

            select count(*) into v_assigned
              from public.licence l
             where l.subscription_id = v_sub_id
               and l.product = v_product
               and l.assignee_id is not null;

            if v_want < v_assigned then
                raise exception 'sync_organisation_subscription: cannot reduce % seats to % — % are still assigned; withdraw or revoke % of them first',
                    v_product, v_want, v_assigned, v_assigned - v_want
                    using errcode = 'check_violation';
            end if;
        end loop;
    end if;

    insert into public.subscription
        (organisation_id, provider, external_ref, paid_seat_count, tier, renews_at)
    values
        (p_organisation_id, 'web', p_external_ref,
         p_photographer_seats + p_streaming_seats, p_tier, p_renews_at)
    on conflict (provider, external_ref) do update
        set paid_seat_count = excluded.paid_seat_count,
            tier            = excluded.tier,
            renews_at       = excluded.renews_at
    returning id into v_sub_id;

    -- Owner immutability: refuse a replay that belongs to somebody else.
    select s.organisation_id into v_owner
      from public.subscription s where s.id = v_sub_id;
    if v_owner is distinct from p_organisation_id then
        raise exception 'sync_organisation_subscription: subscription % is not owned by %', v_sub_id, p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    foreach v_product in array array['photographer', 'streaming']::public.licence_product[]
    loop
        v_want := case when v_product = 'photographer'
                       then p_photographer_seats else p_streaming_seats end;

        select count(*) into v_have
          from public.licence l
         where l.subscription_id = v_sub_id and l.product = v_product;

        if v_have < v_want then
            insert into public.licence (kind, owner_id, organisation_id, assignee_id, subscription_id, product)
            select 'paid', null, p_organisation_id, null, v_sub_id, v_product
              from generate_series(1, v_want - v_have);
        elsif v_have > v_want then
            -- Only unassigned seats are ever deleted. The pre-flight above counted
            -- the assigned seats under the licence lock this function still holds,
            -- so the unassigned surplus is large enough and this delete does not
            -- under-run. The row-count check below is not redundant: it is what
            -- makes an under-run LOUD if that lock is ever removed, reordered or
            -- defeated by a path nobody anticipated. Silently deleting fewer rows
            -- than the surplus is the exact failure D4 exists to prevent — the
            -- subscription would record a seat count it does not hold while the
            -- leftover assigned seats kept funding live receive entitlements, and
            -- _stream_entitlement_admits reads entitlement status alone, so nothing
            -- anywhere would reconcile it later.
            delete from public.licence
             where id in (
                 select l.id from public.licence l
                  where l.subscription_id = v_sub_id
                    and l.product = v_product
                    and l.assignee_id is null
                  limit v_have - v_want
             );
            get diagnostics v_deleted = row_count;
            if v_deleted <> v_have - v_want then
                raise exception 'sync_organisation_subscription: could not reclaim % surplus % seats (only % were unassigned); a seat was assigned concurrently — retry',
                    v_have - v_want, v_product, v_deleted
                    using errcode = '40001';
            end if;
        end if;
    end loop;

    perform public._audit_append(
        null, 'organisation.subscription_synced', 'organisation', p_organisation_id,
        jsonb_build_object('photographer_seats', p_photographer_seats,
                           'streaming_seats', p_streaming_seats)
    );

    return v_sub_id;
end;
$$;

comment on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz) is
    'ADR-0055 — organisation seat reconcile. Admin-gated, idempotent on (provider, external_ref); reclaims only unassigned surplus seats, and RAISES rather than under-deleting when the requested count for a product is below the number still assigned. Locks the organisation row and then the subscription''s seat rows, in that order, so a concurrent assignment cannot make the surplus DELETE under-run; the DELETE checks its own row count and raises if it ever does. A seat that funds a receive entitlement must be withdrawn deliberately, not cancelled out from under a parent.';

revoke execute on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz) from public, anon;
grant execute on function public.sync_organisation_subscription(uuid, text, integer, integer, text, timestamptz)  to authenticated;
```

Create `supabase/schema/functions/list_organisation_seats.sql`:

```sql
-- public.list_organisation_seats
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_seats(organisation_id)
-- Admin-gated inside the query: a non-admin gets an empty result.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_seats(p_organisation_id uuid)
returns table (
    licence_id  uuid,
    product     public.licence_product,
    assignee_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
    select l.id, l.product, l.assignee_id
      from public.licence l
     where l.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by l.product, l.created_at;
$$;

comment on function public.list_organisation_seats(uuid) is
    'ADR-0055 — the admin seat inventory. Non-admins get an empty result, not an error.';

revoke execute on function public.list_organisation_seats(uuid) from public, anon;
grant execute on function public.list_organisation_seats(uuid)  to authenticated;
```

- [ ] **Step 7: Register the two new function files in `supabase/config.toml`**

`sync_organisation_subscription.sql` is `language plpgsql` and belongs in the first group; `list_organisation_seats.sql` is `language sql` and belongs in the second. `is_licence_owner.sql` and `_licence_applies_to_click.sql` are already listed — they were edited in place, so nothing about their registration changes.

**Two** `sql`-calls-`sql` edges are created here, not one. `is_licence_owner` now calls `is_organisation_admin` and both are `language sql`; `list_organisation_seats` is `language sql` and calls `is_organisation_admin` in its `where` clause, which is the identical edge. Both are real — a SQL-language body resolves its callees at CREATE time — and both are handled the same way: `apply-order` topologically sorts the `sql` group and places `is_organisation_admin.sql` ahead of every caller. Confirm with the sync check rather than by reading the list:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 8: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation 0106_organisation_owned_seats; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0106_organisation_owned_seats.test.sql
```
Expected: PASS, ending with `NOTICE: 0106 organisation owned seats: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 9: Run the existing commercial and capture regression tests**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for t in supabase/tests/0096_stream_subscription_owner_immutable.test.sql \
         supabase/tests/0061_create_invite_member_gated.test.sql; do
  echo "--- $t"
  psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$t" || { echo "FAILED: $t"; exit 1; }
done
```
Expected: both PASS. Relaxing `owner_id` to nullable must not have broken the personal subscription path, and tightening `_licence_applies_to_click` must not have broken the Click invite path.

- [ ] **Step 10: Commit**

```bash
git add supabase/config.toml supabase/migrations/0106_organisation_owned_seats.sql supabase/schema/functions/is_licence_owner.sql supabase/schema/functions/_licence_applies_to_click.sql supabase/schema/functions/sync_organisation_subscription.sql supabase/schema/functions/list_organisation_seats.sql supabase/tests/0106_organisation_owned_seats.test.sql
git commit -m "feat(org): organisation-owned subscriptions and seats with a product axis; close the streaming-seat capture escalation"
```

---

### Task 4: The organisation Flow pool

**Files:**
- Create: `supabase/migrations/0107_organisation_flow_pool.sql`
- Create: `supabase/schema/functions/_flow_pool_for_publisher.sql`
- Create: `supabase/schema/functions/_organisation_flow_bundled_gb.sql`
- Create: `supabase/schema/functions/_organisation_flow_pack_available.sql`
- Create: `supabase/schema/functions/_organisation_flow_reconcile_exhaustion.sql`
- Create: `supabase/schema/functions/_organisation_flow_grace_window.sql`
- Create: `supabase/schema/functions/_organisation_flow_admits_publish.sql`
- Create: `supabase/schema/functions/get_organisation_flow_pool.sql`
- Create: `supabase/schema/functions/credit_organisation_flow_pack.sql`
- Modify: `supabase/schema/functions/_flow_debit.sql`
- Modify: `supabase/schema/functions/publish_stream_blob.sql`
- Test: `supabase/tests/0107_organisation_flow_pool.test.sql`

**Interfaces:**
- Consumes: `public.licence` with `organisation_id` and `product` from Task 3; the existing `public.flow_usage_period`, `public._flow_debit(uuid, bigint)` and `public.publish_stream_blob(...)`.
- Produces:
  - `public.organisation_flow_period` table: `organisation_id, period_start, period_end, bytes_used, consumed_gb, bundled_gb, exhausted_at, updated_at` — one row per organisation per calendar month, carrying **only that month's usage and that month's bundled allowance**
  - `public.organisation_flow_pack` table: `organisation_id, balance_gb, expires_at, charged_from, credited_at, updated_at` — **one row per organisation, not per month**, because a prepaid Flow Expansion Pack has a twelve-month life of its own
  - `public._flow_pool_for_publisher(p_account uuid) returns uuid` — the owning organisation, or NULL for a personal publisher
  - `public._organisation_flow_bundled_gb(p_organisation_id uuid) returns numeric` — 200 GB per assigned photographer seat
  - `public._organisation_flow_pack_available(p_organisation_id uuid, p_period_start date) returns numeric` — the live pack headroom a given period may draw on: the balance on the pack row, net of the overflow of the periods since it was last credited
  - `public._organisation_flow_reconcile_exhaustion(p_organisation_id uuid, p_period_start date) returns void` — recomputes the bundle and stamps or clears `exhausted_at`
  - `public._organisation_flow_grace_window() returns interval` — ADR-0042 §2.5's seven-day grace window, as the single literal both the pause predicate and the gauge read
  - `public._organisation_flow_admits_publish(p_organisation_id uuid) returns boolean` — the overflow predicate: false only once the grace window after exhaustion has run out
  - `public.get_organisation_flow_pool(p_organisation_id uuid) returns table(...)` — the portal gauge read
  - `public.credit_organisation_flow_pack(p_organisation_id uuid, p_gb numeric, p_expires_at timestamptz) returns void` — **operator only, granted to nobody**
  - `public._flow_debit(p_account uuid, p_bytes bigint) returns void` — now routes to the organisation pool when one applies
  - `public.publish_stream_blob(...)` — unchanged signature; now refuses a **new** publish once the organisation pool's grace window has expired

The delivery gate `fetch_stream_blob_ciphertext` is **still not edited.** `_flow_debit` is the stable seam its own comment promised, and routing happens inside it.

#### The pool ships whole, and slice 1 enforces it

Founder decisions D6 and D9, 2026-07-28. An earlier draft of this task built a four-column byte counter — `organisation_id, period_start, bytes_used, updated_at` — and deferred allowances to "the pricing layer". That left ADR-0042's 80% and 90% warnings with no denominator, and left the design document specifying a table nobody had built. Slice 1 builds the whole thing.

**The columns, and why each one is there.** `bytes_used` is the exact accumulator, in bytes, because that is what `_flow_debit` is handed and rounding a byte count into gigabytes on every delivery would drift. `consumed_gb` is a **stored generated column** over it (`bytes_used / 1073741824.0`), so the design's named field exists, is always correct, and cannot fall out of step with the counter. `bundled_gb` is the allowance the organisation's seats confer: 200 GB per **assigned** photographer seat, per ADR-0042. `period_end` closes the window. `exhausted_at` is the instant consumption first crossed the allowance, and it is what makes a grace window expressible at all.

**The prepaid pack is NOT on the period row, and an earlier draft of this task had that wrong in a way no test in this plan could catch.** The period row is keyed `(organisation_id, period_start)` and lives one calendar month. A Flow Expansion Pack has a **roughly twelve-month runway of its own** (ADR-0042), so putting `pack_balance_gb` and `pack_expires_at` on a monthly row meant a school that bought 20 GB on 20 August with a 365-day expiry lost the remainder at midnight on 31 August: `_flow_debit` minted September's row without the pack columns, `credit_organisation_flow_pack` only ever wrote the current month, `get_organisation_flow_pool` only ever read it, and nothing carried a balance forward. Every test file in this plan is one `begin ... rollback` with `now()` frozen at `transaction_timestamp()`, so no case could cross a month boundary and Task 4 went green with the pack destroyed.

**Founder decision D9, 2026-07-28: the pack moves to its own per-organisation row rather than being seeded forward each month.** Seeding forward would have made every period row a copy of a fact that belongs to the organisation, and a copy is a thing that can drift. `public.organisation_flow_pack` is keyed on `organisation_id` alone: it holds the balance as at the last credit (`balance_gb`), the runway that credit set (`expires_at`), and `charged_from` — the first period whose overflow draws on that balance, which is the period of that same credit. The period row keeps only the month's usage and the month's bundled allowance. Design §4.4 states the same split.

**The pack is drawn down only after the bundle, and the arithmetic says so rather than a second counter doing it.** `organisation_flow_pack.balance_gb` is what the pack held at the last credit; what a given period may draw on is that balance net of the overflow of the periods **since** that credit, which is `_organisation_flow_pack_available(org, period_start)`. Within the period the balance *remaining* is then `greatest(available - greatest(consumed_gb - bundled_gb, 0), 0)` — exactly the formula the single-month version used, with `available` in place of a per-month copy. Consumption falls on the bundle first and only spills into the pack once the bundle is spent. There is still **one** accumulator — the `bytes_used` counters on the period rows — and no second ledger to disagree with it: no delivery decrements `balance_gb`, so a drawdown cannot be double-counted, lost, or applied twice by a retry. A pack past `expires_at` contributes nothing to the allowance, in any period.

**And a top-up settles rather than accumulates, which is what stops a school paying for headroom it never receives.** A month can overflow *further* than the pack that was funding it — the pause stops only new publishes and only seven days after exhaustion, while `_flow_debit` keeps rolling in bytes for photos already published — so the helper's subtrahend, which is overflow **incurred**, can exceed the balance. Floored at zero that is the right answer: the pack is spent. The danger is what happens when new money arrives. `credit_organisation_flow_pack` therefore writes `balance_gb` to the helper's own answer plus the gigabytes just bought, and moves `charged_from` to the current period, in one statement. Adding the purchase to the old balance while holding the anchor — the shape an earlier draft had — would subtract that unfunded excess from the new money as well: a 20 GB pack with 30 GB of overflow behind it, topped up by another 20 GB while still live, would have given the school 10 GB of headroom for a 20 GB purchase, with the gauge reporting the understated figure consistently because the pause and the screen read the same helper. Case L3 asserts the corrected number, and Task 4's Step 9 requires that assertion to be seen failing against the additive shape before the settling one is trusted.

**Which functions touch the pack row, named exactly.** `credit_organisation_flow_pack` **writes** it — it is the only writer, and it also reads it, through the helper, to work out what is still live before it rewrites the balance. `_organisation_flow_pack_available` is the only reader of the **balance**: `_organisation_flow_reconcile_exhaustion` goes through that helper, `_flow_debit` reaches it through the reconcile it already calls after every organisation debit, and `get_organisation_flow_pool` takes `pack_balance_gb` from it too. There is exactly **one** deliberate second read, and naming it is the point of this paragraph: `get_organisation_flow_pool` also `left join`s the pack row directly to project `expires_at` as `pack_expires_at`, raw and unfiltered by the runway check. That is wanted — the gauge should be able to say "your pack expired on 3 May" rather than showing a blank — and it is safe because every number that feeds the allowance, the pause or the utilisation percent still comes from the helper, which returns zero for a lapsed pack. No other function reads the row at all. `_flow_debit` deliberately does **not** read or write the pack itself: the reconcile is the single definition of "over the allowance", and computing pack headroom a second time inside the debit path is exactly the second ledger this design refuses to build.

**`bundled_gb` is recomputed on every debit and every pack credit, and is stored rather than derived at read time.** Storing it keeps the gauge and the pause predicate reading the same number — a derived-at-read bundle would let the portal show one allowance while the publish guard enforced another — and it leaves a truthful historical record on closed periods. The accepted cost is a bounded staleness: assigning a photographer seat mid-period raises the bundle at the next debit, so the figure can lag a seat assignment by at most one delivery. Publishing is what consumes the pool, so the lag closes itself.

**The overflow behaviour is wired, not just built.** See D6 at the top of this plan for the reasoning; in short, `publish_stream_blob` gains one guard, it is skipped entirely for personal publishers, and it sits after the idempotency short-circuit so a retry is never turned into an error. The grace window is **seven days** from `exhausted_at`. Two functions need that number and between them they need it three times — once in `_organisation_flow_admits_publish` to refuse the publish, and twice in `get_organisation_flow_pool`, for the `paused` state and for the `grace_expires_at` the portal renders — so it is **not** written as a literal in either of them. It lives in `_organisation_flow_grace_window()`, and changing it is a one-line edit in that file and nowhere else. Three copies would have been the way the enforcer and the gauge come to disagree: shorten one and the portal says `grace` while publishing is already refused; lengthen it and the portal says `paused` while publishing still works. The same seven days is written into design §4.4 so the two documents cannot drift either.

**The predicate fails OPEN, and that is not a violation of the fail-closed rule.** An organisation with no period row, no exhaustion, or a live grace window publishes normally. Fail-closed governs *security* decisions — who may read what — and every one of those is unchanged here. This is an allowance decision, and refusing a school's publishes because a counter row is missing would be a worse failure than letting one photo through.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0107_organisation_flow_pool.test.sql`:

```sql
-- 0107_organisation_flow_pool.test.sql
--
-- Contract under test:
--   A. A publisher with NO organisation seat debits the personal period, as before.
--   B. A publisher holding an ACCEPTED organisation photographer seat debits the
--      ORGANISATION pool, and not the personal period.
--   C. Two organisation photographers share one pool (the whole point).
--   D. A streaming-only organisation seat does NOT redirect the pool — receiving
--      is not publishing.
--   E. _flow_debit and the pool helpers are internal: authenticated has no
--      EXECUTE, and the pack credit is operator-only.
--   F. THE BUNDLE HAS A DENOMINATOR. bundled_gb is 200 GB per ASSIGNED
--      photographer seat, recomputed on every debit, and consumed_gb tracks
--      bytes_used exactly.
--   G. get_organisation_flow_pool returns what the gauge needs — allowance,
--      consumption, remaining, utilisation and a state — and it is admin-gated:
--      a stranger gets zero rows, not an error. It also returns a row for an
--      organisation that has never published.
--   H. The 80% and 90% warnings have a denominator to be computed against, and
--      the state moves ok -> warning -> critical as the pool fills.
--   I. OVERFLOW. Past the allowance the state becomes 'grace' and publishing
--      still works; past the grace window it becomes 'paused' and a NEW publish
--      is refused, while capture and already-published photos are untouched.
--   J. A prepaid pack extends the allowance, is drawn down only AFTER the bundle,
--      and an EXPIRED pack extends nothing.
--   J2. Crediting a pack AFTER the previous one expired REPLACES the dead balance
--      rather than summing into it, so the school gets the allowance it bought and
--      not the allowance it bought plus the one that lapsed.
--   K. A personal publisher is never affected by any of this.
--   L. THE PACK SURVIVES THE CALENDAR-MONTH BOUNDARY, because it lives on its own
--      per-organisation row and not on the monthly period row. A pack bought last
--      month still funds this month, net of what last month drew on it; its runway
--      is still the one it was bought with; an EXPIRED pack funds nothing across
--      the boundary either; and a credit after that expiry REPLACES the dead
--      balance and re-anchors it, so last month's overflow cannot eat the new pack.
--      Every other case in this file lives inside one period, which is precisely
--      why this defect shipped green once already.
--   L3. AND THE PACK IS NOT CHARGED FOR OVERFLOW IT NEVER FUNDED. A month can
--      overflow FURTHER than the pack behind it, because the pause refuses only new
--      publishes and only after the grace window while deliveries of already-
--      published photos keep debiting. A top-up bought while the runway is still
--      live must therefore hand the school the whole of what it paid for, and not
--      what is left after the unfunded excess has been subtracted a second time.
--   L4. AND THE OTHER HALF OF THAT RULE, WHICH IS THE HALF NOTHING ELSE REACHES.
--      Over-draw is written off only for months that CLOSED before the credit. When
--      the over-draw is in the month the credit lands in, the top-up settles it
--      first: the current period sits outside the settlement window and is
--      subtracted at read time from the combined balance. A 200 GB bundle 230 GB
--      spent against a 20 GB pack, topped up by 20 more, therefore reports an
--      allowance of 240, 10 GB of runway and publishing readmitted — the same
--      arithmetic case J asserts within one month. Founder decision, 2026-07-28.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_p1     uuid := gen_random_uuid();
    v_p2     uuid := gen_random_uuid();
    v_solo   uuid := gen_random_uuid();
    v_org    uuid;
    v_org2   uuid;
    v_org3   uuid;
    v_tok1   text;
    v_tok2   text;
    v_lic    uuid;
    v_click  uuid;
    v_gkv    uuid;
    v_blob   uuid;
    v_bytes  bigint;
    v_gb     numeric;
    v_alw    numeric;
    v_rem    numeric;
    v_pack   numeric;
    v_util   numeric;
    v_pend   date;
    v_pexp   timestamptz;
    v_anchor date;
    v_state  text;
    v_n      int;
    v_raised boolean;
    -- One gigabyte, so the arithmetic below is readable rather than clever.
    c_gb     constant bigint := 1073741824;
begin
    insert into auth.users (id, email) values
        (v_admin, 'f-admin@test.local'), (v_p1, 'f-p1@test.local'),
        (v_p2, 'f-p2@test.local'),       (v_solo, 'f-solo@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('f-admin@test.local');
    perform pg_temp.become(v_p1);    perform public.create_account('f-p1@test.local');
    perform pg_temp.become(v_p2);    perform public.create_account('f-p2@test.local');
    perform pg_temp.become(v_solo);  perform public.create_account('f-solo@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    v_tok1 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    v_tok2 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_p1); perform public.accept_organisation_invitation(v_tok1);
    perform pg_temp.become(v_p2); perform public.accept_organisation_invitation(v_tok2);

    perform pg_temp.become(v_admin);
    perform public.sync_organisation_subscription(v_org, 'web-flow-001', 2, 1, 'org', null);

    -- G.1 The gauge answers before anything has been published. A school that has
    --     just bought seats must see "0 of N", not an empty screen.
    select g.bundled_gb, g.consumed_gb, g.state into v_gb, v_util, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_gb = 0, 'G.1: an organisation with no ASSIGNED photographer seat has no bundle, got ' || v_gb;
    assert v_util = 0, 'G.1: an unused pool reports consumption, got ' || v_util;
    assert v_state = 'ok', 'G.1: a pool with no usage is not ok, got ' || v_state;

    -- A. Solo publisher -> personal period.
    perform public._flow_debit(v_solo, 1000);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1000, 'A: solo publisher did not debit the personal period';

    -- Assign photographer seats to p1 and p2.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p1);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p2);

    -- B. Organisation photographer -> organisation pool.
    perform public._flow_debit(v_p1, 5000);
    select p.bytes_used into v_bytes from public.organisation_flow_period p
      where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_bytes = 5000, 'B: organisation photographer did not debit the org pool';
    assert not exists (select 1 from public.flow_usage_period f where f.account_id = v_p1),
        'B: organisation photographer also debited a personal period';

    -- C. Two photographers, one pool.
    perform public._flow_debit(v_p2, 2500);
    select p.bytes_used into v_bytes from public.organisation_flow_period p
      where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_bytes = 7500, 'C: pool is not shared, got ' || v_bytes;

    -- D. A streaming seat does not redirect publishing.
    --
    --    The seat is assigned by a direct column write for the same reason Task 3's
    --    case E3 does it: Task 5 makes assign_licence and transfer_licence REFUSE an
    --    organisation streaming seat, so the only RPC that may assign one is
    --    sponsor_stream_seat, and that does not exist until Task 5. Stamping the
    --    column writes exactly what _flow_pool_for_publisher reads, which is all
    --    this case is about — and v_solo deliberately holds no organisation
    --    membership either, so nothing here depends on the D8 guard.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    update public.licence set assignee_id = v_solo where id = v_lic;
    perform public._flow_debit(v_solo, 40);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1040, 'D: a streaming seat wrongly redirected the pool';

    -- F. THE DENOMINATOR. Two assigned photographer seats at 200 GB each.
    select p.bundled_gb, p.consumed_gb, p.period_end
      into v_gb, v_util, v_pend
      from public.organisation_flow_period p
     where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_gb = 400, 'F: bundled_gb is not 200 GB per assigned photographer seat, got ' || v_gb;
    assert v_util = round(7500::numeric / 1073741824, 6),
        'F: consumed_gb does not track bytes_used, got ' || v_util;
    assert v_pend = (date_trunc('month', now()) + interval '1 month')::date,
        'F: period_end is not the start of the next month, got ' || v_pend;

    -- G.2 The gauge, and its gate.
    perform pg_temp.become(v_admin);
    select g.bundled_gb, g.allowance_gb, g.remaining_gb, g.state
      into v_gb, v_alw, v_rem, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_gb = 400, 'G.2: the gauge reports the wrong bundle, got ' || v_gb;
    assert v_alw = 400, 'G.2: allowance is not bundle plus pack, got ' || v_alw;
    assert v_rem > 399, 'G.2: remaining_gb is wrong on a nearly empty pool, got ' || v_rem;
    assert v_state = 'ok', 'G.2: a nearly empty pool is not ok, got ' || v_state;
    perform pg_temp.become(v_solo);
    select count(*) into v_n from public.get_organisation_flow_pool(v_org);
    assert v_n = 0, 'G.2: a stranger read the organisation Flow pool';

    -- H. The warnings have a denominator. Push consumption to 85% of 400 GB.
    perform public._flow_debit(v_p1, 340 * c_gb - 7500);
    perform pg_temp.become(v_admin);
    select g.state, g.utilisation_percent into v_state, v_util
      from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'warning', 'H: 85% of the pool is not a warning, got ' || v_state;
    assert v_util >= 84 and v_util <= 86, 'H: utilisation_percent is wrong, got ' || v_util;

    perform public._flow_debit(v_p1, 40 * c_gb);          -- 380 GB = 95%
    select g.state into v_state from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'critical', 'H: 95% of the pool is not critical, got ' || v_state;

    -- I. OVERFLOW. Cross the allowance: grace starts, publishing still works.
    perform public._flow_debit(v_p1, 30 * c_gb);          -- 410 GB, past 400
    select p.exhausted_at is not null into v_raised from public.organisation_flow_period p
     where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_raised, 'I: crossing the allowance did not stamp exhausted_at';
    select g.state into v_state from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'grace', 'I: an exhausted pool inside the grace window is not grace, got ' || v_state;
    assert public._organisation_flow_admits_publish(v_org),
        'I: publishing was paused inside the grace window';

    --    Now age the exhaustion past the seven-day grace window. now() is frozen
    --    for this transaction, so the only way to express elapsed time is to move
    --    the stamp. That is a direct table write and it is deliberate: the
    --    alternative is a test that cannot reach the branch it exists to check.
    update public.organisation_flow_period
       set exhausted_at = now() - interval '8 days'
     where organisation_id = v_org and period_start = date_trunc('month', now())::date;
    select g.state into v_state from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'paused', 'I: an expired grace window is not paused, got ' || v_state;
    assert not public._organisation_flow_admits_publish(v_org),
        'I: publishing was still admitted after the grace window expired';

    --    And the wiring: a NEW publish by an organisation photographer is refused,
    --    with the Click, the membership, the capture right and streaming all in
    --    order — so the only thing that can be refusing it is the pool. The setup
    --    is the recipe 0097's gate test already uses: a PEER Click (a family Click
    --    cannot enable streaming), can_capture stamped directly, and streaming
    --    turned on through its own RPC.
    perform pg_temp.become(v_p1);
    v_click := public.create_click(encode('greenfield-flow'::bytea, 'base64'), 'peer');
    select gkv.id into v_gkv from public.group_key_version gkv
     where gkv.click_id = v_click and gkv.version = 1;
    update public.membership
       set can_capture = true, capture_request_state = 'approved'
     where click_id = v_click and account_id = v_p1;
    perform public.set_streaming_enabled(v_click, true);

    v_raised := false;
    begin
        v_blob := public.publish_stream_blob(
            v_click, v_gkv, 'stream-blobs/test/flow-paused.bin',
            encode('wrap-key'::bytea, 'base64'),
            encode('face-regions'::bytea, 'base64'),
            array[]::uuid[], gen_random_uuid(), 1024);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a new publish was allowed after the grace window expired';
    select count(*) into v_n from public.stream_blob sb where sb.click_id = v_click;
    assert v_n = 0, 'I: the refused publish still wrote a blob row';

    -- J. A prepaid pack extends the allowance, and it is drawn down only after
    --    the bundle. 410 GB consumed against a 400 GB bundle: a 20 GB pack lifts
    --    the allowance to 420, so 10 GB of pack is already spent and 10 remain.
    perform public.credit_organisation_flow_pack(v_org, 20, now() + interval '365 days');
    perform pg_temp.become(v_admin);
    select g.allowance_gb, g.pack_balance_gb, g.state
      into v_alw, v_pack, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_alw = 420, 'J: the pack did not extend the allowance, got ' || v_alw;
    assert v_pack = 10, 'J: the pack was not drawn down after the bundle, got ' || v_pack;
    assert v_state = 'critical',
        'J: crediting a pack did not lift the pool out of pause, got ' || v_state;
    assert public._organisation_flow_admits_publish(v_org),
        'J: publishing is still paused after the pack restored headroom';

    --    And publishing works again, which is the half that matters to a school.
    perform pg_temp.become(v_p1);
    v_blob := public.publish_stream_blob(
        v_click, v_gkv, 'stream-blobs/test/flow-resumed.bin',
        encode('wrap-key'::bytea, 'base64'),
        encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], gen_random_uuid(), 1024);
    assert v_blob is not null, 'J: publishing did not resume once the pack restored headroom';

    --    An EXPIRED pack extends nothing. Age it out and the pool returns to
    --    exhausted. The runway lives on the per-organisation pack row, so that is
    --    the row this write moves.
    update public.organisation_flow_pack
       set expires_at = now() - interval '1 day'
     where organisation_id = v_org;
    perform public._flow_debit(v_p1, 1);   -- any debit re-reconciles the exhaustion
    perform pg_temp.become(v_admin);
    select g.allowance_gb, g.pack_balance_gb, g.state into v_alw, v_pack, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_alw = 400, 'J: an expired pack still counted towards the allowance, got ' || v_alw;
    assert v_pack = 0, 'J: an expired pack still reported a spendable balance, got ' || v_pack;
    assert v_state = 'grace',
        'J: an expired pack did not put the pool back into overflow, got ' || v_state;

    --    J2. AN EXPIRED PACK IS NOT RESURRECTED BY A LATER CREDIT. The 20 GB above
    --    is dead and contributes nothing. Crediting a fresh 10 GB pack must leave
    --    the allowance at 410, not 430: the conflict path REPLACES a lapsed balance
    --    rather than summing into it, because a school that buys 10 GB has bought
    --    10 GB. Summing would hand it 20 GB it never paid for and, worse, clear
    --    exhausted_at against headroom it does not own — un-pausing publishing on
    --    an allowance that is a fiction. This is deterministic on ANY second credit
    --    after an expiry, not a race.
    perform public.credit_organisation_flow_pack(v_org, 10, now() + interval '365 days');
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org) g;
    assert v_alw = 410,
        'J2: an expired pack balance was resurrected by a later credit, allowance is ' || v_alw;
    assert v_pack = 0,
        'J2: the resurrected balance was reported as spendable, got ' || v_pack;
    select k.balance_gb into v_gb from public.organisation_flow_pack k
     where k.organisation_id = v_org;
    assert v_gb = 10,
        'J2: the stored pack balance summed into an expired one, got ' || v_gb;

    -- K. None of this touched the personal publisher. v_solo holds a STREAMING
    --    organisation seat and nothing else, so they resolve to no pool at all
    --    and the publish guard is never even consulted for them.
    assert public._flow_pool_for_publisher(v_solo) is null,
        'K: a streaming-only seat holder was resolved onto an organisation pool';
    perform public._flow_debit(v_solo, 60);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1100, 'K: the personal period stopped tracking, got ' || v_bytes;

    -- L. THE PACK SURVIVES THE CALENDAR-MONTH BOUNDARY. Every case above lives
    --    inside a single period, which is exactly how a pack that died at the
    --    boundary shipped green once already. A SECOND organisation is used so none
    --    of the arithmetic above is disturbed, and v_admin holds its photographer
    --    seat: the creator of an organisation is already an active admin member of
    --    it, so D8's membership guard on assign_licence is satisfied by
    --    construction and nothing here depends on an invitation.
    perform pg_temp.become(v_admin);
    v_org2 := public.create_organisation('Riverside School', 'billing@riverside.test');
    perform public.sync_organisation_subscription(v_org2, 'web-flow-002', 1, 0, 'org', null);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_admin);
    perform public.credit_organisation_flow_pack(v_org2, 20, now() + interval '365 days');

    --    Now express "bought last month". now() is transaction_timestamp() and is
    --    frozen, so elapsed time is produced by moving the stamps — the same
    --    direct-write device cases I and J already use, writing exactly the columns
    --    the helper reads. charged_from moves back one month, and LAST month's period
    --    row is stamped with 205 GB drawn against a 200 GB bundle, so 5 GB of that
    --    month's overflow was charged to the pack before this month began.
    update public.organisation_flow_pack
       set charged_from = (date_trunc('month', now()) - interval '1 month')::date
     where organisation_id = v_org2;
    insert into public.organisation_flow_period
        (organisation_id, period_start, period_end, bytes_used, bundled_gb, updated_at)
    values
        (v_org2,
         (date_trunc('month', now()) - interval '1 month')::date,
         date_trunc('month', now())::date,
         205 * c_gb,
         200,
         now());

    --    THE ASSERTION THIS CASE EXISTS FOR. A debit in the CURRENT month must see
    --    what is left on the pack — 20 bought, 5 drawn last month, 15 live — and the
    --    runway it was bought with. With the pack columns on the period row, this
    --    month's row was minted with a zero balance and a null expiry, the allowance
    --    was 200 rather than 215, and the school silently lost 15 GB it had paid for
    --    on the first of the month.
    perform public._flow_debit(v_admin, 1 * c_gb);
    select g.bundled_gb, g.allowance_gb, g.pack_balance_gb, g.pack_expires_at, g.state
      into v_gb, v_alw, v_pack, v_pexp, v_state
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_gb = 200, 'L: the new period lost the seat bundle, got ' || v_gb;
    assert v_pack = 15,
        'L: the pack did not carry across the month boundary net of what last month drew, got ' || v_pack;
    assert v_alw = 215, 'L: the allowance did not include the surviving pack, got ' || v_alw;
    assert v_pexp > now() + interval '300 days',
        'L: the pack runway did not survive the month boundary';
    assert v_state = 'ok',
        'L: one gigabyte into a 215 GB allowance is not ok, got ' || v_state;

    --    AN EXPIRED PACK FUNDS NOTHING ACROSS THE BOUNDARY EITHER. Age the runway
    --    out and the surviving 15 GB stops counting in this period too.
    update public.organisation_flow_pack
       set expires_at = now() - interval '1 day'
     where organisation_id = v_org2;
    perform public._flow_debit(v_admin, 1);   -- any debit re-reconciles the exhaustion
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 200, 'L: an expired pack still funded a later period, got ' || v_alw;
    assert v_pack = 0, 'L: an expired pack still reported a spendable balance, got ' || v_pack;

    --    AND A CREDIT AFTER THAT EXPIRY REPLACES THE DEAD BALANCE AND RE-ANCHORS IT.
    --    Replacing is J2's rule. Re-anchoring is what the per-organisation row adds,
    --    and it can only be checked here: without moving charged_from, last month's
    --    5 GB of overflow would be charged against a pack bought this month and the
    --    school would get 5 GB less than it just paid for.
    perform public.credit_organisation_flow_pack(v_org2, 10, now() + interval '365 days');
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org2;
    assert v_gb = 10,
        'L: the expired balance was summed into rather than replaced, got ' || v_gb;
    assert v_anchor = date_trunc('month', now())::date,
        'L: replacing an expired pack did not re-anchor charged_from to the current period';
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 210, 'L: the replacement pack did not restore the allowance, got ' || v_alw;
    assert v_pack = 10,
        'L: last month''s overflow was charged against a pack bought this month, got ' || v_pack;

    --    L3. THE OVER-DRAW, AND IT IS THE ONE SHAPE EVERY CASE ABOVE MISSES. In all
    --    of them the earlier month's overflow is SMALLER than the pack funding it,
    --    so overflow incurred and overflow funded are the same number and the
    --    drawdown cannot be got wrong. They come apart the moment a month runs past
    --    its pack, which is routine rather than exotic: the pause refuses only NEW
    --    publishes and only seven days after exhaustion, while _flow_debit keeps
    --    rolling in delivery bytes for photos that are already published, with no
    --    allowance check at all. Reset this organisation to exactly that shape — a
    --    20 GB pack anchored last month, and 230 GB drawn last month against a
    --    200 GB bundle. Thirty gigabytes of overflow, of which the pack funded 20
    --    and nothing at all funded the other 10.
    update public.organisation_flow_pack
       set balance_gb   = 20,
           charged_from = (date_trunc('month', now()) - interval '1 month')::date,
           expires_at   = now() + interval '365 days'
     where organisation_id = v_org2;
    update public.organisation_flow_period
       set bytes_used = 230 * c_gb
     where organisation_id = v_org2
       and period_start = (date_trunc('month', now()) - interval '1 month')::date;

    --    The setup is right when this month may draw nothing, because the pack is
    --    spent. Asserting that BEFORE the top-up is what proves the block below
    --    reaches the over-draw branch rather than passing for an unrelated reason.
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 200, 'L3: a spent pack still funded this month, got ' || v_alw;
    assert v_pack = 0, 'L3: a spent pack still reported a spendable balance, got ' || v_pack;

    --    THE ASSERTION THIS BLOCK EXISTS FOR. The school buys another 20 GB while
    --    the runway is STILL LIVE, so this takes the live path and not the
    --    replace-an-expired-balance path that J2 and the block above already cover.
    --    It must receive 20 GB of headroom. Adding the purchase to the old balance
    --    while holding charged_from subtracts last month's 30 GB of INCURRED
    --    overflow from the combined 40 and leaves 10: the school pays for 20 GB and
    --    receives 10, and the gauge reports the understated figure consistently,
    --    because the pause and the screen both read the same helper.
    perform public.credit_organisation_flow_pack(v_org2, 20, now() + interval '365 days');
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 220,
        'L3: last month''s unfunded over-consumption was charged against a pack bought this month, allowance is ' || v_alw;
    assert v_pack = 20,
        'L3: the school did not receive the headroom it just paid for, got ' || v_pack;

    --    And the row says the same thing. The credit settled to the live remainder
    --    — nothing, because the pack was spent — plus the purchase, and re-anchored,
    --    exactly as it does after an expiry. One statement, no branch on expiry,
    --    both cases right.
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org2;
    assert v_gb = 20,
        'L3: the credit did not settle the over-drawn balance before adding to it, got ' || v_gb;
    assert v_anchor = date_trunc('month', now())::date,
        'L3: a credit on a LIVE runway did not re-anchor charged_from to the current period';

    --    L4. THE INTRA-MONTH TOP-UP, WHICH IS THE OTHER HALF OF THE SAME RULE AND
    --    the branch no case above can see. L3 settles over-draw that happened in a
    --    CLOSED month. Here the over-draw is in the month the credit lands in, and
    --    the answer is deliberately the opposite: the top-up settles the debt first.
    --    Founder decision, 2026-07-28. The helper's window is [charged_from, P) and
    --    excludes P, so the current month's overflow is never settled by the credit;
    --    every reader subtracts it from the COMBINED balance instead. A THIRD
    --    organisation is used rather than v_org2 because this shape is reachable
    --    from a clean start — the over-draw is in the current period, so no closed
    --    period has to be forged — and because rewriting v_org2 again would put the
    --    assertions above out of reach of anyone reading them.
    perform pg_temp.become(v_admin);
    v_org3 := public.create_organisation('Hillcrest School', 'billing@hillcrest.test');
    perform public.sync_organisation_subscription(v_org3, 'web-flow-003', 1, 0, 'org', null);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_admin);

    --    A 20 GB pack bought THIS month: the credit anchors charged_from to the
    --    current period, which is exactly the state that makes the settlement window
    --    empty on the next credit.
    perform public.credit_organisation_flow_pack(v_org3, 20, now() + interval '365 days');

    --    Then 230 GB spent against the 200 GB bundle: 30 GB of overflow, 20 of it
    --    funded by the pack and 10 funded by nothing. The bytes are stamped rather
    --    than published for the same frozen-clock reason as every case above, and
    --    the reconcile is called DIRECTLY rather than through _flow_debit, which is
    --    the one thing here that is not just convenience. v_admin now holds an
    --    organisation photographer seat in BOTH v_org2 and v_org3;
    --    _flow_pool_for_publisher breaks that tie on licence.created_at, and
    --    created_at defaults to now(), which is transaction_timestamp() and frozen —
    --    so both rows carry the identical stamp and which pool a debit by this
    --    account lands in is not determined. Calling the reconcile is what makes the
    --    case name its organisation explicitly instead of relying on an ordering the
    --    schema does not guarantee, and it is the only half of _flow_debit this
    --    block needs: the bytes are already in the row above it.
    update public.organisation_flow_period
       set bytes_used = 230 * c_gb
     where organisation_id = v_org3
       and period_start = date_trunc('month', now())::date;
    perform public._organisation_flow_reconcile_exhaustion(v_org3, date_trunc('month', now())::date);

    --    Age the exhaustion past the grace window so the pool is genuinely paused
    --    before the top-up, which is what makes "readmitted" below mean something.
    update public.organisation_flow_period
       set exhausted_at = now() - interval '8 days'
     where organisation_id = v_org3
       and period_start = date_trunc('month', now())::date;

    --    The setup is right when the pack is spent and publishing is refused.
    --    Asserting it BEFORE the top-up is what proves the block below reaches the
    --    over-draw branch rather than passing for an unrelated reason.
    select g.allowance_gb, g.pack_balance_gb, g.state into v_alw, v_pack, v_state
      from public.get_organisation_flow_pool(v_org3) g;
    assert v_alw = 220, 'L4: the pre-top-up allowance is not bundle plus pack, got ' || v_alw;
    assert v_pack = 0, 'L4: an over-drawn pack still reported a spendable balance, got ' || v_pack;
    assert v_state = 'paused', 'L4: the pool is not paused before the top-up, got ' || v_state;
    assert not public._organisation_flow_admits_publish(v_org3),
        'L4: publishing was still admitted on an exhausted pool past its grace window';

    --    THE ASSERTION THIS BLOCK EXISTS FOR. Another 20 GB, bought while the runway
    --    is live and while THIS month is already 10 GB past what anything funded.
    --    The settlement window is empty (charged_from is already this period), so the
    --    balance becomes 20 + 20 = 40 and the readers subtract this month's 30 GB of
    --    overflow from that: allowance 240 against 230 consumed, 10 GB of runway for
    --    a 20 GB purchase, and the pause lifted. Ten of the twenty went on photos the
    --    school had already sent. That is the decided rule, not a leak: forgiving it
    --    would make the same consumption free or charged according to nothing but a
    --    calendar boundary, and it would contradict case J, which asserts precisely
    --    this arithmetic for a first pack bought mid-month.
    perform public.credit_organisation_flow_pack(v_org3, 20, now() + interval '365 days');
    select g.allowance_gb, g.pack_balance_gb, g.remaining_gb, g.state
      into v_alw, v_pack, v_rem, v_state
      from public.get_organisation_flow_pool(v_org3) g;
    assert v_alw = 240,
        'L4: an intra-month top-up did not raise the allowance by what was bought, got ' || v_alw;
    assert v_pack = 10,
        'L4: the intra-month top-up did not settle this month''s over-draw first, got ' || v_pack;
    assert v_rem = 10, 'L4: remaining is not the allowance less consumption, got ' || v_rem;
    assert v_state = 'critical',
        'L4: the top-up did not lift the pool out of pause, got ' || v_state;
    assert public._organisation_flow_admits_publish(v_org3),
        'L4: publishing was not readmitted once the top-up restored headroom';

    --    And the row says the same thing: the credit ADDED to the live remainder,
    --    because there was no closed period to settle, and the anchor stayed on this
    --    period because it was already here.
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org3;
    assert v_gb = 40,
        'L4: the intra-month credit did not carry the live balance forward, got ' || v_gb;
    assert v_anchor = date_trunc('month', now())::date,
        'L4: an intra-month credit moved charged_from off the current period';

    -- E. Internal and operator-only postures.
    assert not has_function_privilege('authenticated', 'public._flow_debit(uuid, bigint)', 'EXECUTE'),
        'E: authenticated can call _flow_debit';
    assert not has_function_privilege('authenticated', 'public._flow_pool_for_publisher(uuid)', 'EXECUTE'),
        'E: authenticated can call _flow_pool_for_publisher';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_bundled_gb(uuid)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_bundled_gb';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_pack_available(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_pack_available';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_grace_window()', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_grace_window';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_admits_publish(uuid)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_admits_publish';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_reconcile_exhaustion(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_reconcile_exhaustion';
    assert not has_function_privilege('authenticated', 'public.credit_organisation_flow_pack(uuid, numeric, timestamptz)', 'EXECUTE'),
        'E: authenticated can credit a Flow Expansion Pack';
    assert not has_table_privilege('authenticated', 'public.organisation_flow_period', 'SELECT'),
        'E: authenticated can select organisation_flow_period directly';
    assert not has_table_privilege('authenticated', 'public.organisation_flow_pack', 'SELECT'),
        'E: authenticated can select organisation_flow_pack directly';

    raise notice '0107 organisation flow pool: all assertions passed';
end $$;

rollback;
```

Five notes on the test, because each looks like a shortcut and none is.

**The direct `update`s to `exhausted_at` and to the pack row's `expires_at`.** `now()` is `transaction_timestamp()` and is frozen for the whole transaction, so elapsed time cannot be produced by waiting. Moving `exhausted_at` back eight days and `expires_at` back one day is the only way a single-transaction test can reach the post-grace and expired-pack branches at all, and those two branches are the entire point of wiring the overflow behaviour.

**Case L's back-dated `charged_from` and its stamped previous-month period row.** Same constraint, one step further: a rollover cannot be reached by waiting either, so the *previous* period is written directly instead. Both writes touch exactly the columns the pack helper reads — the anchor it sums from, and a closed period's `bytes_used` / `bundled_gb` — and neither invents state no real month could produce. Without this case the pack's twelve-month runway is asserted in prose in two documents and exercised by nothing: every other case in the file runs inside one calendar month, which is precisely how a pack that died at the boundary passed a green suite once already. It is the one branch in Task 4 that the rest of the acceptance criteria cannot see.

**Case L3's reset of the pack row and rewrite of last month's `bytes_used`.** The same frozen-clock constraint again, and it is the reason this block re-uses `v_org2` rather than building a third organisation: reaching a month whose overflow *exceeds* its pack needs a closed period with a large `bytes_used` and an anchor behind it, and neither can be produced by publishing inside one transaction. Both writes touch only columns the pack helper reads, and 230 GB against a 200 GB bundle is a state a real school reaches by keeping on publishing through the grace window — the guard refuses new publishes, but deliveries of what is already published keep debiting, so consumption has no ceiling. The block matters more than it looks: without it the only credits in the file that follow an over-draw take the replace-an-expired-balance path, where the anchor moves anyway and the arithmetic error is invisible. **Step 9 requires this assertion to be seen failing before the corrected credit is trusted**, because an assertion nobody has watched go red is not evidence that it reaches the branch it names. **L4 does build a third organisation, and the difference is the point:** its over-draw is in the *current* period, so nothing has to be forged behind it and a clean organisation is the shortest way to the shape. It asserts the opposite outcome to L3 — an intra-month top-up settles this month's over-draw before it hands out headroom — and it is green under both the settling and the additive arms, because with the anchor already on the current period the two compute the same balance. Its job is to pin a decided rule, not to add a second red.

**The direct `update` to `membership`.** `can_capture` is granted by the two-sided `propose_capture` / `accept_capture` flow, which needs a second account and a licence that applies to the Click — none of which this test is about. Stamping the column is exactly what `0097_publish_stream_blob_streaming_enabled_gate.test.sql` already does for the same reason, and the point of case I is that everything *except* the pool is in order.

**Case I asserts a raise without matching its message, and case J asserts the positive.** Matching the text would pin the test to one wording; instead, case J publishes successfully through the identical call once the pack restores headroom, so the refusal in case I cannot be some other gate misfiring — the only thing that changed between them is the pool.

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0107_organisation_flow_pool.test.sql
```
Expected: FAIL at case G.1 with `function public.get_organisation_flow_pool(uuid) does not exist`, and a non-zero exit. G.1 runs before case A because the gauge must answer for an organisation that has never published, and putting it first also means the red phase names a missing function rather than a missing relation — a clearer signal than `relation "public.organisation_flow_period" does not exist`, which is what the next assertion would have produced. Case A would pass in the red phase and is supposed to: `_flow_debit` already exists and already writes the personal period, so A asserts the behaviour this task must **preserve**, not the behaviour it adds.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0107_organisation_flow_pool.sql`:

```sql
-- 0107_organisation_flow_pool.sql
--
-- ADR-0055 — the organisation is the Flow pooling unit. ADR-0042 pools Flow
-- across a household of up to six via Apple Family Sharing; a school is not a
-- household and routinely has more than six staff, so the institutional pool
-- has to be ours.
--
-- THIS IS THE WHOLE POOL, NOT A BYTE COUNTER. Founder decision D6, 2026-07-28.
-- flow_usage_period (migration 0076) is deliberately a bare counter and says so:
-- allowances and Expansion Packs are "the pricing layer, not this counter". The
-- organisation pool cannot be, because ADR-0042 §2.5's 80% and 90% warnings, its
-- grace window and its publishing pause all need a denominator, and the portal's
-- most important screen is the gauge that shows it. So the allowance lives here.
--
--   bytes_used      the exact accumulator, in bytes, because that is what
--                   _flow_debit is handed; rounding into gigabytes per delivery
--                   would drift.
--   consumed_gb     a STORED GENERATED column over bytes_used, so the design's
--                   named field exists, is always correct, and cannot fall out of
--                   step with the counter it summarises.
--   bundled_gb      the seat allowance: 200 GB per ASSIGNED photographer seat
--                   (ADR-0042). Recomputed on every debit and every pack credit
--                   by _organisation_flow_reconcile_exhaustion, and STORED rather
--                   than derived at read time so the portal gauge and the publish
--                   guard read the same number and closed periods keep a truthful
--                   record. Accepted cost: it can lag a mid-period seat
--                   assignment by at most one delivery.
--   exhausted_at    the instant consumption first crossed the allowance. It is
--                   what makes ADR-0042's grace window expressible at all, and it
--                   is cleared again if the allowance later covers consumption
--                   (a pack credit, or another photographer seat assigned).
--
-- THE PREPAID PACK IS NOT ON THIS ROW, AND THAT IS THE POINT (founder decision
-- D9, 2026-07-28). This row is keyed on a calendar month and lives one month. A Flow
-- Expansion Pack has a roughly twelve-month runway of ITS OWN (ADR-0042), so a
-- pack stored here died at midnight on the last day of the month it was bought
-- in: the next debit minted a fresh row with a zero balance and a null expiry,
-- the gauge read only the current month, and nothing carried a balance forward.
-- A school buying 20 GB on 20 August silently lost the remainder on 1 September.
-- The pack therefore has its own per-organisation row below. Seeding it forward
-- each month was the other option and was rejected: it makes every period row a
-- copy of a fact that belongs to the organisation, and a copy is a thing that can
-- drift.

create table if not exists public.organisation_flow_period (
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    period_start    date not null,
    period_end      date not null,
    bytes_used      bigint  not null default 0,
    consumed_gb     numeric(18,6) generated always as (bytes_used / 1073741824.0) stored,
    bundled_gb      numeric(12,2) not null default 0,
    exhausted_at    timestamptz,
    updated_at      timestamptz not null default now(),
    primary key (organisation_id, period_start),
    constraint organisation_flow_period_window check (period_end > period_start),
    constraint organisation_flow_period_non_negative
        check (bytes_used >= 0 and bundled_gb >= 0)
);

create index if not exists organisation_flow_period_exhausted_idx
    on public.organisation_flow_period (organisation_id, exhausted_at)
    where exhausted_at is not null;

-- THE PREPAID FLOW EXPANSION PACK, ONE ROW PER ORGANISATION.
--
--   balance_gb   the gigabytes on this runway as at the last credit: what was
--                still live then, plus what was bought then. No delivery ever
--                decrements it. What a given period may DRAW on is this balance
--                net of the overflow of the periods since that credit, computed by
--                _organisation_flow_pack_available — so the drawdown is
--                arithmetic over the one accumulator (the bytes_used counters on
--                the period rows) rather than a second ledger that could be
--                double-decremented by a retry or fall out of step with the first.
--   expires_at   ADR-0042's roughly twelve-month runway. A pack past this instant
--                contributes nothing to the allowance, in ANY period. It is
--                REPLACED by a later credit rather than accumulated, because a
--                balance has one runway and the newest purchase sets it.
--   charged_from the first period whose overflow draws on this balance: the period
--                of the most recent credit, ALWAYS. Every credit moves it there
--                and settles balance_gb to the live remainder in the same
--                statement, so the two always describe the same instant. That is
--                what stops overflow a previous pack could not fund being charged
--                against a later purchase — a school that buys a second pack gets
--                the headroom it paid for, whatever the months behind it did.

create table if not exists public.organisation_flow_pack (
    organisation_id uuid primary key references public.organisation (id) on delete cascade,
    balance_gb      numeric(12,2) not null default 0,
    expires_at      timestamptz,
    charged_from    date not null,
    credited_at     timestamptz not null default now(),
    updated_at      timestamptz not null default now(),
    constraint organisation_flow_pack_non_negative check (balance_gb >= 0)
);

alter table public.organisation_flow_period enable row level security;
alter table public.organisation_flow_pack   enable row level security;
revoke all on public.organisation_flow_period from anon, authenticated;
revoke all on public.organisation_flow_pack   from anon, authenticated;

comment on table public.organisation_flow_period is
    'ADR-0055 / ADR-0042 — the organisation Flow pool for one billing period: the bytes delivered, the seat bundle they are drawn against, and the instant the allowance was first crossed. The institutional counterpart of flow_usage_period, and unlike that counter it carries the allowance, because the warnings, the grace window and the publishing pause all need a denominator. It carries the month''s usage and the month''s bundle ONLY: a prepaid pack outlives the month and lives in organisation_flow_pack. One photographer can exhaust the pool for the whole organisation; that is the intended shared-pool behaviour.';
comment on column public.organisation_flow_period.consumed_gb is
    'Generated from bytes_used. Never written directly — the counter is bytes, this is the gigabyte view of it.';
comment on column public.organisation_flow_period.bundled_gb is
    'ADR-0042 — 200 GB per ASSIGNED photographer seat, recomputed on every debit and every pack credit.';
comment on column public.organisation_flow_period.exhausted_at is
    'ADR-0042 §2.5 — when consumption first crossed bundled_gb + the live pack headroom available to this period. The grace window runs from here; publishing pauses after it. Cleared if the allowance later covers consumption.';
comment on table public.organisation_flow_pack is
    'ADR-0042 / ADR-0055 — the organisation''s prepaid Flow Expansion Pack. ONE ROW PER ORGANISATION, deliberately not per period: the runway is roughly twelve months and a pack kept on the monthly period row was destroyed at every calendar-month boundary. Written only by credit_organisation_flow_pack. Every read of the BALANCE goes through _organisation_flow_pack_available, which is what enforces the expiry once for every caller; get_organisation_flow_pool is the one function that also reads expires_at straight off this row, deliberately and unfiltered, so the gauge can name the date a runway lapsed.';
comment on column public.organisation_flow_pack.balance_gb is
    'The gigabytes on this runway as at the last credit: what was still live then plus what was bought then. Never decremented by a delivery — the balance remaining is derived from the period rows'' overflow, so the pack is drawn down only after bundled_gb is spent — and rewritten only by credit_organisation_flow_pack.';
comment on column public.organisation_flow_pack.charged_from is
    'The first period whose overflow draws on this balance: the period of the most recent credit, always. Every credit moves it here and settles balance_gb to the live remainder in the same statement, so over-draw from a period that CLOSED before the credit is never charged against a later purchase. The period of the credit itself is deliberately outside that settlement: it is the lower bound of the window rather than a member of it, and every reader subtracts its own overflow from the combined balance, so a top-up pays off what the current month has already over-spent before it hands out headroom.';
```

- [ ] **Step 4: Write the pool resolver, the two allowance helpers, the reconcile and the overflow predicate**

Create `supabase/schema/functions/_flow_pool_for_publisher.sql`:

```sql
-- public._flow_pool_for_publisher
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_pool_for_publisher(account) -> organisation id, or NULL
-- Which pool does this publisher's Flow come out of? An organisation-owned
-- PHOTOGRAPHER seat assigned to them means the organisation pays; anything else
-- (no seat, a personal seat, a streaming-only seat) means they do.
-- A streaming seat is a RECEIVE licence and never redirects publishing.
-- If somebody holds seats from more than one organisation, the oldest assigned
-- photographer seat wins — deterministic, and noted in ADR-0055 as an accepted
-- ambiguity rather than an engineered rule.
-- Internal: no client EXECUTE.
-- ---------------------------------------------------------------------------
create or replace function public._flow_pool_for_publisher(p_account uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select l.organisation_id
      from public.licence l
     where l.assignee_id = p_account
       and l.organisation_id is not null
       and l.product = 'photographer'
     order by l.created_at
     limit 1;
$$;

comment on function public._flow_pool_for_publisher(uuid) is
    'ADR-0055 — resolves the Flow pool a publisher draws from: their organisation when they hold an org photographer seat, otherwise NULL (personal).';

revoke all on function public._flow_pool_for_publisher(uuid) from public, anon, authenticated;
```

Create `supabase/schema/functions/_organisation_flow_bundled_gb.sql`:

```sql
-- public._organisation_flow_bundled_gb
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_bundled_gb(organisation) -> gigabytes
-- The seat allowance: 200 GB per ASSIGNED photographer seat (ADR-0042). An
-- unassigned seat contributes nothing — the bundle follows the photographer, not
-- the purchase, so a school that has bought ten seats and handed out three has a
-- 600 GB pool until it hands out the rest. A streaming seat contributes nothing
-- at all: it is a receive licence and receiving is not publishing.
-- Internal: no client EXECUTE. The portal reads this through
-- get_organisation_flow_pool, which is admin-gated.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_bundled_gb(p_organisation_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(count(*), 0) * 200::numeric
      from public.licence l
     where l.organisation_id = p_organisation_id
       and l.product = 'photographer'
       and l.assignee_id is not null;
$$;

comment on function public._organisation_flow_bundled_gb(uuid) is
    'ADR-0042 / ADR-0055 — the organisation Flow bundle: 200 GB per ASSIGNED photographer seat. The denominator every warning, the grace window and the publishing pause are computed against.';

revoke all on function public._organisation_flow_bundled_gb(uuid) from public, anon, authenticated;
```

Create `supabase/schema/functions/_organisation_flow_pack_available.sql`:

```sql
-- public._organisation_flow_pack_available
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_pack_available(organisation, period_start) -> gigabytes
--
-- THE ONE PLACE THE PREPAID PACK IS TURNED INTO A NUMBER. Every caller goes
-- through it — _organisation_flow_reconcile_exhaustion when it decides whether a
-- period is over its allowance, get_organisation_flow_pool when it renders the
-- gauge, and credit_organisation_flow_pack when it works out what is still live
-- before it settles the balance — so the pause, the screen and the top-up can never
-- disagree about how much pack is left.
--
-- WHY IT TAKES A PERIOD AND NOT JUST AN ORGANISATION. The pack lives on its own
-- per-organisation row because its runway is roughly twelve months (ADR-0042) and
-- a pack kept on the monthly period row was destroyed at every calendar-month
-- boundary. But a balance that spans months has to be spent down across them too,
-- or a school would get its whole pack back every month. So what a given period
-- may draw on is the balance ON THE ROW, less the overflow that EARLIER periods in
-- the charged range ran up against it:
--
--     available(P) = greatest(balance_gb - sum(overflow of periods in
--                             [charged_from, P)), 0)
--
-- where a period's overflow is greatest(consumed_gb - bundled_gb, 0) — the same
-- expression the within-period arithmetic uses. No delivery ever decrements
-- balance_gb, so there is still exactly ONE accumulator in this design (bytes_used
-- on the period rows) and no second ledger that a retry could double-apply or
-- leave stale.
--
-- THE SUBTRAHEND IS OVERFLOW INCURRED, NOT OVERFLOW FUNDED, AND THAT IS ONLY SAFE
-- BECAUSE OF WHERE THE WINDOW STARTS. A month can overflow further than the pack
-- that was funding it — the publishing pause stops only NEW publishes and only
-- seven days after exhaustion, while _flow_debit keeps rolling in delivery bytes
-- for already-published photos with no allowance check — so this sum can exceed
-- balance_gb. When it does, greatest(..., 0) returns zero, which is the true
-- answer: the pack is spent and this period may draw nothing. The excess is not
-- carried anywhere, and it must not be, because it was never funded by anybody.
--
-- What stops a CLOSED period's excess resurfacing against a LATER purchase is that
-- credit_organisation_flow_pack settles on every credit: it writes balance_gb to
-- this helper's own answer plus the gigabytes just bought, and moves charged_from
-- to the current period. So the window [charged_from, P) only ever spans periods
-- since the most recent purchase, and the balance it is measured against is the
-- money that was actually still live when that purchase was made. Held the other
-- way — adding the purchase to the old balance and leaving the anchor behind — the
-- unfunded excess would be subtracted from the new money too, and a school that
-- bought a second pack would receive less headroom than it paid for. That is the
-- money bug this shape exists to prevent, and case L3 asserts it.
--
-- The summed range deliberately EXCLUDES P itself: this is the headroom the period
-- starts with, and the caller subtracts P's own overflow from it. Including P
-- would subtract that overflow twice. That exclusion is also why P's own over-draw
-- is charged against a pack bought DURING P rather than written off — a top-up
-- settles what this month has already over-spent before it adds headroom, which is
-- the decided rule (see credit_organisation_flow_pack) and is pinned by case L4.
-- It also excludes everything before charged_from, and that is right in both cases
-- the anchor can be in: on a FIRST
-- credit the overflow behind it happened before any pack existed and was never
-- funded by one, and on a LATER credit it was already settled against the remainder
-- that credit carried forward. Charging it again would charge it twice.
--
-- AN EXPIRED PACK RETURNS ZERO, not its balance — 'a pack past expires_at
-- contributes nothing to the allowance' is enforced here, once, for every reader.
-- A NULL expires_at means no runway was set and the balance never lapses.
-- AN ORGANISATION WITH NO PACK ROW RETURNS 0 rather than NULL: no pack is zero
-- headroom, and a NULL would silently null out the allowance sum at every call
-- site.
--
-- Internal: no client EXECUTE. The portal reaches it through
-- get_organisation_flow_pool, which is admin-gated.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_pack_available(
    p_organisation_id uuid,
    p_period_start    date
)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce((
        select case
                 when k.expires_at is not null and k.expires_at <= now() then 0::numeric
                 else greatest(
                        k.balance_gb - coalesce((
                            select sum(greatest(f.consumed_gb - f.bundled_gb, 0))
                              from public.organisation_flow_period f
                             where f.organisation_id = k.organisation_id
                               and f.period_start >= k.charged_from
                               and f.period_start <  p_period_start
                        ), 0),
                        0)
               end
          from public.organisation_flow_pack k
         where k.organisation_id = p_organisation_id
    ), 0);
$$;

comment on function public._organisation_flow_pack_available(uuid, date) is
    'ADR-0042 / ADR-0055 — the prepaid Flow Expansion Pack headroom one period may draw on: the balance on the pack row, less the overflow of the periods since it was last credited, floored at zero, or zero once the runway has expired. The single definition of "how much pack is left", shared by the exhaustion reconcile, the portal gauge and the credit that settles the balance, so the pause and the screen cannot disagree.';

revoke all on function public._organisation_flow_pack_available(uuid, date) from public, anon, authenticated;
```

Create `supabase/schema/functions/_organisation_flow_reconcile_exhaustion.sql`:

```sql
-- public._organisation_flow_reconcile_exhaustion
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_reconcile_exhaustion(organisation, period_start)
--
-- THE ONE PLACE "IS THIS POOL OVER ITS ALLOWANCE" IS DECIDED. Both writers call
-- it — _flow_debit after it has rolled bytes in, and credit_organisation_flow_pack
-- after it has added headroom — so the two can never drift into disagreeing about
-- what counts as exhausted. It does two things in one statement:
--
--   1. Recomputes bundled_gb from the CURRENT assigned photographer seats, so a
--      seat handed out mid-period raises the allowance rather than the row
--      carrying whatever the count was when the period opened.
--   2. Stamps exhausted_at when consumption has crossed the allowance, and CLEARS
--      it when it has not. Both directions matter: crediting a pack, or assigning
--      another photographer seat, must lift a paused organisation back out again,
--      and coalesce() is what keeps the ORIGINAL exhaustion instant while it
--      remains exhausted — the grace window runs from the first crossing, not
--      from the most recent delivery.
--
-- p.consumed_gb is the POST-DEBIT figure here: _flow_debit's upsert is a separate,
-- already-completed statement, and consumed_gb is a stored generated column over
-- bytes_used, so it is recomputed with the row.
--
-- THE PACK HEADROOM COMES FROM _organisation_flow_pack_available, NOT FROM THIS
-- ROW. The pack lives on its own per-organisation row (see the migration), so the
-- allowance this period is measured against is its own bundle plus the pack
-- headroom left after earlier periods ran up overflow against it. A pack past its
-- expiry contributes nothing, in this period or any other; that rule is enforced
-- once, inside the helper, for every caller. An expired pack is not deleted — it
-- simply stops counting, so the pack row keeps a truthful record of what was
-- bought.
--
-- The helper sums the overflow of periods STRICTLY BEFORE p_period_start, so it
-- never reads the row this statement is updating, and this UPDATE never has to
-- reason about its own effect on the number it is comparing against.
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_reconcile_exhaustion(
    p_organisation_id uuid,
    p_period_start    date
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    update public.organisation_flow_period p
       set bundled_gb   = public._organisation_flow_bundled_gb(p.organisation_id),
           exhausted_at = case
               when p.consumed_gb >= public._organisation_flow_bundled_gb(p.organisation_id)
                    + public._organisation_flow_pack_available(p.organisation_id, p.period_start)
                 then coalesce(p.exhausted_at, now())
               else null
             end,
           updated_at   = now()
     where p.organisation_id = p_organisation_id
       and p.period_start    = p_period_start;
end;
$$;

comment on function public._organisation_flow_reconcile_exhaustion(uuid, date) is
    'ADR-0042 §2.5 / ADR-0055 — internal helper: recomputes the seat bundle and stamps or clears exhausted_at for one organisation period, measured against that bundle plus the live pack headroom from _organisation_flow_pack_available. The single definition of "over the allowance"; called by _flow_debit and credit_organisation_flow_pack so they cannot disagree.';

revoke all on function public._organisation_flow_reconcile_exhaustion(uuid, date) from public, anon, authenticated;
```

Create `supabase/schema/functions/_organisation_flow_grace_window.sql`:

```sql
-- public._organisation_flow_grace_window
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_grace_window() -> interval
--
-- ADR-0042 §2.5's grace window, as one literal in one place. SEVEN DAYS from
-- exhausted_at, and changing it means changing this line and nothing else.
--
-- IT EXISTS BECAUSE TWO FUNCTIONS NEED THE SAME NUMBER AND MUST NOT BE ABLE TO
-- DISAGREE. _organisation_flow_admits_publish decides whether a new publish is
-- refused; get_organisation_flow_pool decides whether the gauge reads 'grace' or
-- 'paused' and what date grace_expires_at hands the portal — and it needs the
-- value twice, once for each. Written out as a literal in each place, that is
-- three copies of the same seven days across two functions, and a maintainer who
-- shortened one would have the portal reporting 'grace' while publishing was
-- already being refused, or reporting 'paused' while it still worked. The same
-- single-definition argument as _organisation_flow_pack_available, applied to the
-- other number the pause depends on.
--
-- The same seven days is stated in prose in the slice 1 design §4.4, which is
-- where the rule is explained rather than enforced.
--
-- IMMUTABLE, because it is a constant: the planner may fold it into the predicate
-- once rather than calling it per row.
-- Internal: no client EXECUTE.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_grace_window()
returns interval
language sql
immutable
set search_path = ''
as $$
    select interval '7 days';
$$;

comment on function public._organisation_flow_grace_window() is
    'ADR-0042 §2.5 — the Flow overflow grace window: seven days from exhausted_at. The single definition of that number, called by _organisation_flow_admits_publish and by get_organisation_flow_pool so the publishing pause and the portal gauge cannot disagree about when grace ends.';

revoke all on function public._organisation_flow_grace_window() from public, anon, authenticated;
```

It is the one new function in this slice that is **not** `security definer`, and that is deliberate rather than an omission: it reads no table, so there is nothing to elevate and nothing a caller could reach through it that they could not reach anyway. It still pins `search_path`, because Task 7's matrix requires a `proconfig` entry on every function whose name matches `%organisation%` and a blanket rule is worth more than an exception. `interval` is a `pg_catalog` type and resolves under an empty search path.

Create `supabase/schema/functions/_organisation_flow_admits_publish.sql`:

```sql
-- public._organisation_flow_admits_publish
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_admits_publish(organisation) -> boolean
--
-- ADR-0042 §2.5's overflow behaviour, as a predicate. False ONLY when the pool
-- has been exhausted for longer than the grace window; true in every other case,
-- including a NULL organisation (a personal publisher, who has no organisation
-- pool to exhaust).
--
-- THE GRACE WINDOW IS SEVEN DAYS, and it is NOT written here. It comes from
-- _organisation_flow_grace_window(), which holds the only literal, because
-- get_organisation_flow_pool needs the same number twice — for the 'paused' state
-- and for grace_expires_at — and a copy in each place is how the enforcer and the
-- gauge come to disagree. Changing the window is a one-line edit in that helper
-- and nowhere else. The same seven days is stated in the slice 1 design §4.4, so
-- the documents cannot drift either.
--
-- IT FAILS OPEN, DELIBERATELY. The house rule is fail-closed, and that rule
-- governs SECURITY decisions — who may read or write what — every one of which
-- is unchanged by this function. This is an ALLOWANCE decision: no period row, no
-- exhaustion, or a live grace window all mean "publish". Refusing a school's
-- entire photo day because a counter row was missing would be a worse failure
-- than letting one photo through, and nothing about consent, membership or
-- encryption depends on the answer.
--
-- WHAT IT DOES NOT PAUSE: capture keeps working (it never touches the server),
-- already-published photos stay live and keep being delivered, and nothing on any
-- device is lost. Only a NEW publish is refused.
--
-- Internal: no client EXECUTE. publish_stream_blob is its only caller.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_admits_publish(p_organisation_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select not exists (
        select 1
          from public.organisation_flow_period p
         where p.organisation_id = p_organisation_id
           and p.period_start = date_trunc('month', now())::date
           and p.exhausted_at is not null
           and p.exhausted_at + public._organisation_flow_grace_window() <= now()
    );
$$;

comment on function public._organisation_flow_admits_publish(uuid) is
    'ADR-0042 §2.5 / ADR-0055 — false only once an organisation Flow pool has been exhausted for longer than the seven-day grace window. Capture and already-published photos are unaffected; only a NEW publish is refused. Fails open: this is an allowance decision, not a security one.';

revoke all on function public._organisation_flow_admits_publish(uuid) from public, anon, authenticated;
```

- [ ] **Step 5: Rebuild _flow_debit from its true-latest definition**

Replace the function body in `supabase/schema/functions/_flow_debit.sql` (keep the file's ADR-0050 header):

```sql
-- 4. _flow_debit(account, bytes): roll delivered bytes into the publisher's current-period usage.
--    STABLE INTERFACE (account, bytes) — unchanged, so the delivery hot path
--    (fetch_stream_blob_ciphertext) is NOT touched by organisation pooling.
--    ADR-0055: routes to the ORGANISATION pool when the publisher holds an
--    organisation photographer seat, otherwise to their personal period.
--
--    The personal branch is byte-for-byte what 0076 shipped. The organisation
--    branch does one thing more: after rolling the bytes in, it calls
--    _organisation_flow_reconcile_exhaustion, which recomputes the seat bundle and
--    stamps or clears exhausted_at. That is what gives ADR-0042 §2.5's warnings a
--    denominator and its grace window a start instant, and it is a second
--    statement rather than part of the upsert because consumed_gb is a stored
--    generated column: it only carries the post-debit value once the upsert has
--    completed.
--
--    period_end is written on INSERT only. A period row's window never changes,
--    and rewriting it on every conflict would be a write with no meaning.
--
--    THE INSERT CARRIES NO PACK COLUMNS AND THAT IS CORRECT, NOT AN OMISSION.
--    The prepaid Flow Expansion Pack lives on its own per-organisation row
--    (public.organisation_flow_pack), because its runway is roughly twelve months
--    and a pack kept on this monthly row was destroyed every time this INSERT
--    minted a new month. This function therefore neither reads nor writes the pack:
--    the reconcile it calls on the next line resolves the live headroom through
--    _organisation_flow_pack_available, and duplicating that read here would be the
--    second ledger the design refuses to build.
--    Internal: no client EXECUTE (revoked from PUBLIC); only the SECURITY DEFINER meter calls it.
create or replace function public._flow_debit(p_account uuid, p_bytes bigint)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_org    uuid;
  v_period date := date_trunc('month', now())::date;
begin
  if p_account is null or p_bytes is null or p_bytes <= 0 then
    return;
  end if;

  v_org := public._flow_pool_for_publisher(p_account);

  if v_org is not null then
    insert into public.organisation_flow_period
        (organisation_id, period_start, period_end, bytes_used, bundled_gb, updated_at)
    values
        (v_org,
         v_period,
         (date_trunc('month', now()) + interval '1 month')::date,
         p_bytes,
         public._organisation_flow_bundled_gb(v_org),
         now())
    on conflict (organisation_id, period_start)
    do update set bytes_used = public.organisation_flow_period.bytes_used + excluded.bytes_used,
                  updated_at = now();

    perform public._organisation_flow_reconcile_exhaustion(v_org, v_period);
    return;
  end if;

  insert into public.flow_usage_period (account_id, period_start, bytes_used, updated_at)
  values (p_account, v_period, p_bytes, now())
  on conflict (account_id, period_start)
  do update set bytes_used = public.flow_usage_period.bytes_used + excluded.bytes_used,
                updated_at = now();
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;
```

- [ ] **Step 6: Write the portal gauge read and the operator pack credit**

Create `supabase/schema/functions/get_organisation_flow_pool.sql`:

```sql
-- public.get_organisation_flow_pool
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- get_organisation_flow_pool(organisation) -> exactly one row
--
-- THE PORTAL'S MOST IMPORTANT SCREEN. The design says so plainly: a school
-- publishing a sports day to four hundred parents watches this number move, and
-- the gauge is what it watches. Everything it needs is here — what the pool is
-- allowed, what it has used, what is left, the percentage the ADR-0042 warnings
-- are stated in, and a single state word the UI can render without doing
-- arithmetic of its own.
--
-- ALWAYS ONE ROW, even before anything has been published. A school that has just
-- bought seats must see "0 of 0 GB until it hands the seats out", not an empty
-- screen, so this reads FROM the organisation and LEFT JOINs the period; the
-- coalesces below are what make the no-row case answer honestly rather than not
-- answer at all. The figure is 0 rather than 400 because the bundle follows the
-- ASSIGNED photographer seat and not the purchased one — the same rule
-- _organisation_flow_bundled_gb states and case G.1 asserts.
--
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_organisation_members and list_organisation_seats.
--
-- THE DERIVED FIELDS, and why each is derived rather than stored:
--   pack_balance_gb  the balance REMAINING, not the balance bought. The pack lives
--                    on its own per-organisation row and its headroom for THIS
--                    period comes from _organisation_flow_pack_available — the
--                    balance bought, less what earlier periods drew. The pack is
--                    drawn down only after the bundle, so what is left is
--                    greatest(available - greatest(consumed - bundled, 0), 0). An
--                    expired pack contributes zero.
--   allowance_gb     bundled_gb plus the live pack. The denominator.
--   remaining_gb     allowance minus consumption, floored at zero.
--   utilisation_percent  consumption over the allowance. A zero allowance cannot
--                    be divided by, so it reports 0 when nothing has been used
--                    and 100 when something has — which is the truthful reading
--                    of "you have used everything you were allowed, and you were
--                    allowed nothing".
--   state            ok < 80%, warning >= 80%, critical >= 90%, grace once the
--                    allowance is crossed, paused once the grace window has run
--                    out. grace and paused are keyed on exhausted_at rather than
--                    on the percentage, because the percentage moves when a pack
--                    is credited and the grace clock must not restart when it
--                    does.
--   grace_expires_at when publishing pauses. NULL while the pool is not exhausted.
--
-- state AND grace_expires_at BOTH TAKE THE WINDOW FROM
-- _organisation_flow_grace_window(), which is the same helper
-- _organisation_flow_admits_publish uses. This function needs the number twice and
-- the enforcer needs it once; three literals is how the screen comes to say
-- 'grace' while a publish is already being refused. One helper, one number.
--
-- pack_expires_at IS THE ONE FIELD THAT DOES NOT COME THROUGH THE HELPER, and it
-- is the only place in the slice that reads organisation_flow_pack directly. It is
-- projected raw off the joined row, so a lapsed pack still reports the instant it
-- lapsed rather than NULL — which is what lets the gauge say "your pack expired on
-- 3 May" instead of going blank. Nothing that decides money reads it: the
-- allowance, the remaining balance, the utilisation percent and the pause all come
-- from _organisation_flow_pack_available, which returns zero for a lapsed pack. The
-- table comment on organisation_flow_pack names this read so the accessor list on
-- that table stays true.
-- ---------------------------------------------------------------------------
create or replace function public.get_organisation_flow_pool(p_organisation_id uuid)
returns table (
    period_start        date,
    period_end          date,
    bundled_gb          numeric,
    consumed_gb         numeric,
    pack_balance_gb     numeric,
    pack_expires_at     timestamptz,
    allowance_gb        numeric,
    remaining_gb        numeric,
    utilisation_percent numeric,
    state               text,
    exhausted_at        timestamptz,
    grace_expires_at    timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    with pool as (
        select
            coalesce(p.period_start, date_trunc('month', now())::date)                    as period_start,
            coalesce(p.period_end, (date_trunc('month', now()) + interval '1 month')::date) as period_end,
            coalesce(p.bundled_gb, public._organisation_flow_bundled_gb(o.id))            as bundled_gb,
            coalesce(p.consumed_gb, 0)                                                    as consumed_gb,
            -- The pack is a per-organisation row, so the gauge asks the shared
            -- helper what THIS period may draw on rather than reading a per-month
            -- copy that would be zero in every month but the one it was bought in.
            public._organisation_flow_pack_available(o.id, date_trunc('month', now())::date)
                                                                                          as pack_available_gb,
            k.expires_at                                                                  as pack_expires_at,
            p.exhausted_at                                                                as exhausted_at
        from public.organisation o
        left join public.organisation_flow_period p
               on p.organisation_id = o.id
              and p.period_start = date_trunc('month', now())::date
        left join public.organisation_flow_pack k
               on k.organisation_id = o.id
        where o.id = p_organisation_id
          and public.is_organisation_admin(p_organisation_id)
    ),
    computed as (
        select
            pool.*,
            greatest(pool.pack_available_gb
                     - greatest(pool.consumed_gb - pool.bundled_gb, 0), 0) as pack_left_gb,
            pool.bundled_gb + pool.pack_available_gb                       as allowance_gb
        from pool
    )
    select
        c.period_start,
        c.period_end,
        c.bundled_gb,
        c.consumed_gb,
        c.pack_left_gb,
        c.pack_expires_at,
        c.allowance_gb,
        greatest(c.allowance_gb - c.consumed_gb, 0),
        case when c.allowance_gb <= 0
             then (case when c.consumed_gb <= 0 then 0::numeric else 100::numeric end)
             else round(c.consumed_gb * 100 / c.allowance_gb, 2) end,
        case
            when c.exhausted_at is not null
                 and c.exhausted_at + public._organisation_flow_grace_window() <= now() then 'paused'
            when c.exhausted_at is not null                      then 'grace'
            when c.allowance_gb <= 0 and c.consumed_gb > 0       then 'critical'
            when c.allowance_gb <= 0                             then 'ok'
            when c.consumed_gb * 100 / c.allowance_gb >= 90      then 'critical'
            when c.consumed_gb * 100 / c.allowance_gb >= 80      then 'warning'
            else 'ok'
        end,
        c.exhausted_at,
        case when c.exhausted_at is null then null
             else c.exhausted_at + public._organisation_flow_grace_window() end
      from computed c;
$$;

comment on function public.get_organisation_flow_pool(uuid) is
    'ADR-0042 / ADR-0055 — the portal Flow gauge: allowance, consumption, remaining, utilisation percent and a state of ok / warning / critical / grace / paused for the organisation''s current billing period. Always returns exactly one row, including before anything has been published. Admin-gated inside the query; non-admins get an empty result, not an error.';

revoke execute on function public.get_organisation_flow_pool(uuid) from public, anon;
grant execute on function public.get_organisation_flow_pool(uuid)  to authenticated;
```

Create `supabase/schema/functions/credit_organisation_flow_pack.sql`:

```sql
-- public.credit_organisation_flow_pack
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- credit_organisation_flow_pack(organisation, gb, expires_at)
-- OPERATOR ONLY — granted to NOBODY, reachable with the service role and no
-- other way, exactly like set_organisation_discount and set_salesperson.
--
-- Slice 1 has no payment rail, so there is no self-serve purchase of a Flow
-- Expansion Pack any more than there is a card charge for a seat. What slice 1
-- ships is the honest half: the balance is real, it is drawn down correctly, it
-- expires, and an operator can credit it. Wiring it to a Stripe purchase is the
-- same later slice that wires everything else to Stripe.
--
-- IT IS THE ONLY WRITER OF public.organisation_flow_pack, which is ONE ROW PER
-- ORGANISATION and not one per month. The runway is roughly twelve months; a pack
-- written onto the monthly period row was destroyed at the first calendar-month
-- boundary after it was bought, because the next debit minted a fresh row with a
-- zero balance and a null expiry and nothing carried anything forward. Founder
-- decision D9, 2026-07-28: the pack gets its own row, not a copy seeded forward.
--
-- It ALSO ensures the current period row exists, because a pack can be bought
-- before a single photo has been delivered and the reconcile below needs a row to
-- stamp. That upsert does nothing on conflict — the period row carries no pack
-- column to update any more, and the reconcile refreshes bundled_gb immediately
-- afterwards.
--
-- EVERY CREDIT SETTLES THE OLD PACK AND RE-ANCHORS. This is the one piece of
-- arithmetic in the slice that decides how much a school got for its money, so it
-- is written out in full. A credit does three things in one statement:
--
--   balance_gb   becomes what is STILL LIVE on the existing pack, plus what was
--                just bought. "Still live" is v_remainder below — the shared
--                helper's answer for the current period, read BEFORE this
--                statement changes anything.
--   charged_from moves to the current period, ALWAYS.
--   expires_at   is REPLACED rather than accumulated, because a balance has one
--                runway and the newest purchase sets it — ADR-0042's roughly
--                twelve-month runway is on the pack, not on each gigabyte in it.
--
-- Those three together are what make each credit recompute from the truth instead
-- of re-deriving it from a history that is no longer complete. The balance and the
-- anchor have to move as a pair: the anchor is the lower bound of the window
-- _organisation_flow_pack_available sums overflow across, so carrying forward a
-- settled remainder while leaving the anchor behind would subtract that same
-- history a second time.
--
-- WHY CARRYING THE REMAINDER FORWARD IS NOT THE SAME AS ADDING TO THE BALANCE, and
-- the money bug it fixes. An earlier draft added the purchase to balance_gb and
-- held charged_from wherever it was while the runway was live. That is only equal
-- to this when every earlier month's overflow was small enough to be FUNDED by the
-- pack, and there is nothing in the system that keeps it that way: the pause stops
-- only NEW publishes and only seven days after exhaustion, while _flow_debit keeps
-- rolling in delivery bytes for photos that are already published, with no
-- allowance check at all. So a month can overflow far past the pack that funded it,
-- and the helper's subtrahend — the overflow a period INCURRED — is then larger
-- than the headroom that period actually DREW. greatest(..., 0) hides the
-- difference right up until new money is added, at which point the unfunded excess
-- is charged against the new purchase. A school with a 20 GB pack, 30 GB of
-- overflow behind it and another 20 GB bought while the first was still live got
-- 10 GB of headroom for a 20 GB purchase, and the gauge reported the understated
-- figure consistently because the pause and the gauge read the same helper.
-- Settling to the remainder and re-anchoring makes the window start empty on every
-- credit, so over-draw incurred in a period that CLOSED before the credit is never
-- charged against the new purchase.
--
-- THE MONTH THE CREDIT LANDS IN IS NOT FORGIVEN, AND THAT IS THE DECIDED RULE.
-- Founder decision, 2026-07-28: a top-up settles the debt first. The settlement
-- above reaches only closed periods, because the helper's window stops short of the
-- current one; this month's own overflow is subtracted at read time by every caller,
-- off the COMBINED balance, whatever month the pack backing it was bought in. So a
-- school on a 200 GB bundle that has already drawn 230 GB this month against a 20 GB
-- pack and buys another 20 gets an allowance of 240 against 230 consumed: publishing
-- is readmitted and 10 GB of runway is left, not 20, because the 10 GB nothing had
-- funded is paid off out of the new pack before it hands out headroom. That is the
-- same arithmetic as a first pack bought mid-month — case J's 410 GB against a
-- 400 GB bundle leaves 10 GB of a 20 GB pack — and forgiving it here would mean the
-- same consumption was charged or written off according to nothing but which side of
-- a calendar boundary it fell on. Case L4 pins the number; the design's §4.4 carries
-- the copy a school is owed about it, because a 20 GB receipt against a 10 GB gauge
-- reads as a short-change unless somebody says so first.
--
-- AN ALREADY-EXPIRED BALANCE FALLS OUT OF THIS FOR FREE, and is the same rule
-- rather than a second branch. The helper returns zero for a pack past its expiry,
-- so v_remainder is zero and the new balance is exactly what was just bought.
-- Summing a dead balance into a live one would have resurrected it — an
-- organisation whose 20 GB lapsed last month would get 30 GB of spendable
-- allowance the instant an operator credited 10, and
-- _organisation_flow_reconcile_exhaustion would then clear exhausted_at against
-- headroom the school never bought, lifting a pause on a fiction. The anchor move
-- is the mirror image: the overflow the dead pack was bought to cover has already
-- been charged against it, and charging it a second time against the replacement
-- would hand the school less than it just paid for.
--
-- CREDITING TWICE INSIDE ONE MONTH STILL ADDS TWICE, which is what buying two packs
-- means. The helper's window is [charged_from, current), so it excludes the current
-- period's own overflow; a second credit in the same month reads the full live
-- balance as the remainder and adds to it. The current month's overflow is
-- subtracted by the callers, not by the helper, so it is neither counted twice nor
-- forgotten.
--
-- It reconciles exhaustion afterwards through the shared helper, so crediting a
-- pack lifts a paused organisation back out of pause in the same call. That is
-- the whole point of being able to buy one.
-- ---------------------------------------------------------------------------
create or replace function public.credit_organisation_flow_pack(
    p_organisation_id uuid,
    p_gb              numeric,
    p_expires_at      timestamptz default (now() + interval '365 days')
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_period    date := date_trunc('month', now())::date;
    v_remainder numeric;
begin
    if p_gb is null or p_gb <= 0 then
        raise exception 'credit_organisation_flow_pack: gb must be > 0';
    end if;
    if not exists (select 1 from public.organisation o where o.id = p_organisation_id) then
        raise exception 'credit_organisation_flow_pack: organisation % does not exist', p_organisation_id;
    end if;

    -- WHAT IS STILL LIVE ON THE EXISTING PACK, read before this credit rewrites
    -- it. The shared helper answers with the balance on the row less the overflow
    -- of every period from the current anchor up to (not including) this one,
    -- floored at zero. It is zero when there is no pack row, zero once the runway
    -- has lapsed, and zero when earlier months have already spent the balance —
    -- including when they overflowed past it, in which case the floor is the right
    -- answer and none of that unfunded excess is carried into the new balance.
    v_remainder := public._organisation_flow_pack_available(p_organisation_id, v_period);

    -- The pack itself: one row per organisation, outliving every period row.
    -- Note the do-update has no branch on expiry any more. It does not need one:
    -- v_remainder is already zero for a lapsed pack, so the live case and the
    -- expired case are the same statement, and charged_from re-anchors either way.
    insert into public.organisation_flow_pack
        (organisation_id, balance_gb, expires_at, charged_from, credited_at, updated_at)
    values
        (p_organisation_id, p_gb, p_expires_at, v_period, now(), now())
    on conflict (organisation_id)
    do update set balance_gb   = v_remainder + excluded.balance_gb,
                  charged_from = excluded.charged_from,
                  expires_at   = excluded.expires_at,
                  credited_at  = now(),
                  updated_at   = now();

    -- And the current period row, so the reconcile below has something to stamp.
    -- Nothing to update on conflict: the period row carries no pack column, and
    -- the reconcile refreshes bundled_gb on the next line either way.
    insert into public.organisation_flow_period
        (organisation_id, period_start, period_end, bytes_used, bundled_gb, updated_at)
    values
        (p_organisation_id,
         v_period,
         (date_trunc('month', now()) + interval '1 month')::date,
         0,
         public._organisation_flow_bundled_gb(p_organisation_id),
         now())
    on conflict (organisation_id, period_start) do nothing;

    perform public._organisation_flow_reconcile_exhaustion(p_organisation_id, v_period);

    perform public._audit_append(
        null, 'organisation.flow_pack_credited', 'organisation', p_organisation_id,
        jsonb_build_object('gb', p_gb, 'expires_at', p_expires_at)
    );
end;
$$;

comment on function public.credit_organisation_flow_pack(uuid, numeric, timestamptz) is
    'ADR-0042 / ADR-0055 — operator credits a prepaid Flow Expansion Pack to an organisation. The only writer of organisation_flow_pack, which is one row per ORGANISATION and not per period, so the twelve-month runway survives every calendar-month boundary. Every credit settles: the new balance is what was STILL LIVE on the old pack plus what was just bought, and charged_from re-anchors to the current period, so a lapsed balance is never resurrected and over-draw from a period that CLOSED before the credit is never charged against the new purchase. The credit''s own period is deliberately outside that settlement: a top-up settles what the current month has already over-spent before it adds headroom. Replaces the runway; lifts a paused pool back out of pause. Granted to nobody; service role only.';

revoke all on function public.credit_organisation_flow_pack(uuid, numeric, timestamptz) from public, anon, authenticated;
```

- [ ] **Step 7: Rebuild publish_stream_blob and wire the overflow pause**

**The canonical file's own provenance header is stale, and this step fixes it rather than copying it forward.** `publish_stream_blob` is defined **four** times in migration history — `0044_stream_publish_and_delivery_gate.sql`, `0065_stream_notification_delivery.sql`, `0077_publish_stream_blob_size_bytes.sql` and `0097_publish_stream_blob_streaming_enabled_gate.sql` — and its true-latest definition is **0097**, which added the SB5 `streaming_enabled` gate. The canonical file already holds 0097's body, gate included; only its header still says `defined 3 time(s) across 0044..., 0065..., 0077.sql` and `True-latest definition taken from 0077_publish_stream_blob_size_bytes.sql`. That header is wrong, it is the only stale one in this slice's rebuild set (all eight other functions rebuilt in this slice — `is_licence_owner`, `_licence_applies_to_click`, `_flow_debit`, `assign_licence`, `revoke_licence`, `transfer_licence`, `propose_capture` and `remove_organisation_member` — carry a header that matches their highest-numbered defining migration, seven of them because they carry a comparable `Resolved from migration history` provenance block; `remove_organisation_member` is created by this slice in Task 2, so it has no defining migration and no such block to compare), and an engineer who obeyed this plan's own Global Constraint — "rebuild from the true-latest definition, never a stale one" — by resolving the base from it would reproduce 0077 and silently delete a security fix that shipped three migrations ago. So: **trust the file, not its header, and correct the header in the same edit.** Replace those two provenance lines with `-- Resolved from migration history: defined 4 time(s) across 0044_stream_publish_and_delivery_gate.sql, 0065_stream_notification_delivery.sql, 0077_publish_stream_blob_size_bytes.sql, 0097_publish_stream_blob_streaming_enabled_gate.sql.` and `-- True-latest definition taken from 0097_publish_stream_blob_streaming_enabled_gate.sql.`, keep the rest of the ADR-0050 header block, and replace the function body below it.

Before writing, diff your replacement against the **current canonical file** line by line — not against any migration: the ADR-0050 defect class is a rebuild that silently drops a line nobody was looking at, and this function carries five guards, an idempotency short-circuit, a group-key-version check, an epoch read, a TTL read, a subject-id loop and a notification enqueue — all of which survive unchanged. Named explicitly, because a list is what a diff is checked against: the no-principal check, the active-membership check, the `can_capture` check, **the SB5 `streaming_enabled` gate that 0097 added**, and the group-key-version currency check.

**One thing is added and nothing is removed**, and its placement is load-bearing. The pool guard sits **after** the `publish_batch_id` idempotency short-circuit and **before** the group-key-version check. After the short-circuit, because a retry of a blob that is already published must keep returning that blob's id — turning an idempotent retry into an error because the pool filled up in between would be a new failure mode invented by a billing rule. Before the key-version check, because there is no reason to make a paused organisation re-wrap a key for a publish that will be refused anyway.

**One client-side consequence to hold onto, though it is not slice 1's code.** The pause raises SQLSTATE `53100` (`disk_full`), which no myClick RPC has ever raised — every other refusal in this function uses `42501` or `40001`, and the iOS publish error map only knows those two. So today an exhausted school's photographer sees the generic terminal fallback in `LightTablePublishModel` — "Couldn't publish / The upload to <Click> didn't finish" — with a Retry button that can never succeed until an operator credits a pack. That wording is also untrue here: the ciphertext upload *did* finish; only the publish RPC refused. The repo has been bitten by an unmapped SQLSTATE before (the 0087 incident recorded in `fetch_stream_blob_ciphertext`'s own header, where an unrecognised error surfaced as "Couldn't decrypt" and sent the investigation into the key hierarchy for hours). Slice 1 ships the server half only: **mapping `53100` to a named `flowPoolPaused` arm with honest copy belongs to the slice that adds the portal UI, alongside the pool gauge that explains what to do about it.** Not built here; recorded so it is not discovered by a school.

```sql
create or replace function public.publish_stream_blob(
    p_click_id uuid,
    p_expected_group_key_version_id uuid,
    p_storage_path text,
    p_wrapped_blob_key_b64 text,
    p_face_regions_ciphertext_b64 text,
    p_subject_person_ids uuid[],
    p_publish_batch_id uuid,
    p_size_bytes bigint default null
)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
    v_account       uuid := auth.uid();
    v_can_capture   boolean;
    v_streaming     boolean;
    v_current_gkv   uuid;
    v_epoch         int;
    v_ttl_days      int;
    v_blob_id       uuid;
    v_pid           uuid;
    v_pool_org      uuid;
begin
    if v_account is null then
        raise exception 'publish_stream_blob: no authenticated account';
    end if;

    select m.can_capture into v_can_capture
      from public.membership m
     where m.click_id = p_click_id
       and m.account_id = v_account
       and m.state = 'active';

    if v_can_capture is null then
        raise exception 'publish_stream_blob: caller is not an active member of click %', p_click_id
            using errcode = '42501';
    end if;
    if not v_can_capture then
        raise exception 'publish_stream_blob: caller lacks can_capture in click %', p_click_id
            using errcode = '42501';
    end if;

    -- SB5 (AN19/20 triage): the Click must itself be streaming-enabled. The sibling
    -- upload gate (authorize_stream_upload) already refuses an upload slot unless
    -- click.streaming_enabled = true; the publish gate MUST enforce the SAME predicate,
    -- or a blob can be published and distributed in a Click whose admin turned streaming
    -- OFF — the whole downstream distribution plane inherits publish's blindness. Read
    -- directly from public.click (search_path is pinned empty, so schema-qualify). Fail
    -- closed: a missing Click row (NULL) or streaming_enabled = false both refuse the
    -- publish with the same insufficient-privilege errcode the membership gates use.
    select c.streaming_enabled into v_streaming
      from public.click c
     where c.id = p_click_id;

    if v_streaming is null or v_streaming = false then
        raise exception 'publish_stream_blob: streaming is not enabled for click %', p_click_id
            using errcode = '42501';
    end if;

    if p_publish_batch_id is not null then
        select sb.id into v_blob_id
          from public.stream_blob sb
         where sb.publish_batch_id = p_publish_batch_id
           and sb.click_id = p_click_id;
        if v_blob_id is not null then
            return v_blob_id;
        end if;
    end if;

    -- ADR-0042 §2.5 OVERFLOW PAUSE (ADR-0055). When this publisher draws on an
    -- ORGANISATION Flow pool, and that pool has been over its allowance for longer
    -- than the grace window, a NEW publish is refused. Everything else keeps
    -- working: capture never touches the server, already-published photos stay
    -- live and keep being delivered, and nothing on any device is lost. A personal
    -- publisher resolves to a NULL pool and is never affected — the predicate
    -- returns true for NULL, so the entire existing user base passes straight
    -- through this branch.
    --
    -- PLACED AFTER THE IDEMPOTENCY SHORT-CIRCUIT ABOVE, deliberately: a retry of a
    -- blob that is already published must keep returning that blob's id, and a
    -- pool that filled up between the first call and the retry must not turn a
    -- successful publish into an error after the fact.
    v_pool_org := public._flow_pool_for_publisher(v_account);
    if v_pool_org is not null and not public._organisation_flow_admits_publish(v_pool_org) then
        raise exception 'publish_stream_blob: organisation % has exhausted its Flow pool and the grace window has passed; new publishing is paused until the pool is topped up or the period rolls over', v_pool_org
            using errcode = 'disk_full';
    end if;

    select gkv.id into v_current_gkv
      from public.group_key_version gkv
     where gkv.click_id = p_click_id
     order by gkv.version desc
     limit 1;

    if v_current_gkv is null then
        raise exception 'publish_stream_blob: click % has no group key version', p_click_id;
    end if;
    if p_expected_group_key_version_id is distinct from v_current_gkv then
        raise exception 'publish_stream_blob: expected group key version % is not current (%); re-sync and re-wrap',
            p_expected_group_key_version_id, v_current_gkv
            using errcode = '40001';
    end if;

    select coalesce(cde.epoch, 0) into v_epoch
      from public.click c
      left join public.click_distribution_epoch cde on cde.click_id = c.id
     where c.id = p_click_id;

    select c.stream_ttl_days into v_ttl_days
      from public.click c
     where c.id = p_click_id;

    insert into public.stream_blob (
        click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, publish_batch_id, size_bytes
    ) values (
        p_click_id,
        v_current_gkv,
        v_account,
        now(),
        now() + make_interval(days => coalesce(v_ttl_days, 30)),
        p_storage_path,
        decode(p_wrapped_blob_key_b64, 'base64'),
        decode(p_face_regions_ciphertext_b64, 'base64'),
        v_epoch,
        0,
        'live',
        p_publish_batch_id,
        p_size_bytes
    )
    returning id into v_blob_id;

    if p_subject_person_ids is not null then
        foreach v_pid in array p_subject_person_ids loop
            insert into public.stream_blob_subject (blob_id, person_id)
            values (v_blob_id, v_pid)
            on conflict (blob_id, person_id) do nothing;
        end loop;
    end if;

    perform public._enqueue_stream_notifications(v_blob_id);

    return v_blob_id;
end;
$function$;

comment on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) is
    'PROTOCOL.md §11.2 / §11.9 / ADR-0042 §2.5 — publishes a shared-copy stream blob; on a NEW insert enqueues content-light Stream poke deliveries for eligible recipients. Idempotent retries return the existing blob without re-enqueueing and without consulting the Flow pool. Refuses a NEW publish when the publisher''s ORGANISATION Flow pool has been exhausted for longer than the grace window; personal publishers are unaffected.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ----------------------------------------------------------------------
-- 6. EXECUTE grants. CLIENT-FACING -> authenticated (plus service_role since 0077 for the
--    server-side publish path). The internal helpers (_stream_entitlement_admits,
--    _stream_blob_deliverable_to) get no client grant (server-only; _advance_click_epoch is
--    service_role-only). Revoke from public/anon defensively.
--    The 7-arg signature was dropped by 0077 — do not grant/comment it here (REVOKE has no
--    IF EXISTS and aborts a canonical re-apply on any post-0077 database).
-- --------------------------------------------------------------------
revoke all on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) from public, anon;
grant execute on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) to authenticated, service_role;
```

- [ ] **Step 8: Register the eight new function files in `supabase/config.toml`**

Two are `language plpgsql` and belong in the first group: `_organisation_flow_reconcile_exhaustion.sql` and `credit_organisation_flow_pack.sql` — the latter is granted to nobody, but that is an `EXECUTE` posture inside the file and has nothing to do with this list; both apply paths apply it regardless. Six are `language sql` and belong in the second: `_flow_pool_for_publisher.sql`, `_organisation_flow_bundled_gb.sql`, `_organisation_flow_pack_available.sql`, `_organisation_flow_grace_window.sql`, `_organisation_flow_admits_publish.sql`, `get_organisation_flow_pool.sql`. Two further files were edited in place and are already listed — `_flow_debit.sql` and `publish_stream_blob.sql` — so nothing about their registration changes.

Two of the six `language sql` files carry real `sql`-calls-`sql` edges and four do not, and the difference is worth stating correctly rather than waved at. A SQL-language body is fully parsed and its callees resolved at CREATE time, so a `language sql` caller must be emitted after every `language sql` function it calls. `get_organisation_flow_pool` calls **four** `language sql` functions — `public.is_organisation_admin` from Task 1, plus `public._organisation_flow_bundled_gb`, `public._organisation_flow_pack_available` and `public._organisation_flow_grace_window` from this task — so it must be emitted after all four. `_organisation_flow_admits_publish` calls `public._organisation_flow_grace_window`, also `language sql`, and must follow it. `_organisation_flow_bundled_gb`, `_organisation_flow_pack_available`, `_organisation_flow_grace_window` and `_flow_pool_for_publisher` call nothing at all and are unconstrained. The `plpgsql` callers — `_flow_debit`, `credit_organisation_flow_pack`, `publish_stream_blob` and `_organisation_flow_reconcile_exhaustion` — resolve at run time and constrain nothing, which is why the reconcile and the credit may both call `_organisation_flow_pack_available` without appearing in this ordering argument at all. `apply-order` derives all of this from the call scan; the sync check is the authority, not this paragraph.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 9: Prove case L3 red against the additive drawdown, then run the test to verify it passes**

**Do not skip the first half.** Case L3 is the only assertion in the slice that can tell a settling credit from an additive one, and an assertion nobody has watched fail is not evidence that it reaches the branch it names — it is evidence that it is green, which a test asserting nothing also is. Every other case in this file passes under both shapes, so if L3 has never been red, nothing in Task 4 distinguishes the corrected arithmetic from the money bug it replaces.

First apply the schema, then deliberately put the **superseded** live arm back into `credit_organisation_flow_pack.sql` — the shape that adds the purchase to the old balance and holds the anchor — and run the test against it:

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation \
         0106_organisation_owned_seats 0107_organisation_flow_pool; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done

cp supabase/schema/functions/credit_organisation_flow_pack.sql /tmp/credit_pack_correct.sql
```

Now edit `supabase/schema/functions/credit_organisation_flow_pack.sql` and replace the two settled lines of the `do update` — `balance_gb = v_remainder + excluded.balance_gb,` and `charged_from = excluded.charged_from,` — with the additive pair:

```sql
    do update set balance_gb   = case
                      when public.organisation_flow_pack.expires_at is null
                        or public.organisation_flow_pack.expires_at > now()
                      then public.organisation_flow_pack.balance_gb + excluded.balance_gb
                      else excluded.balance_gb
                    end,
                  charged_from = case
                      when public.organisation_flow_pack.expires_at is null
                        or public.organisation_flow_pack.expires_at > now()
                      then public.organisation_flow_pack.charged_from
                      else excluded.charged_from
                    end,
```

Leave everything else in the file alone, including the `v_remainder` assignment — an unread variable is legal and keeps the diff to the arithmetic under test. Then:

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/schema/functions/credit_organisation_flow_pack.sql
if psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0107_organisation_flow_pool.test.sql; then
  echo "L3 DID NOT GO RED: the case does not reach the drawdown branch; fix the case before trusting the fix"
  exit 1
fi
echo "L3 RED as required"
```

The `if` is deliberate: `psql` is expected to fail here, and putting it in a condition context is what stops `set -e` killing the script on the very failure the step is trying to observe.

Expected: **FAIL**, aborting on `ERROR:  L3: last month's unfunded over-consumption was charged against a pack bought this month, allowance is 210.000000` — with whatever decimal places `numeric` renders, and 210 where 220 was required. Work the number through before you accept it, because the two near-misses both mean something: under the additive arm the pack becomes 20 + 20 = 40, `charged_from` stays at last month, the helper subtracts that month's 30 GB of incurred overflow and returns 10, so the allowance renders 210. **200 is the *pre*-credit value** the case asserts a few lines earlier, so seeing 200 here means the credit did not run at all rather than that it ran additively. That is followed by `ROLLBACK`, `psql` exiting non-zero and the block printing `L3 RED as required`. Cases A to L must all have passed before it: L3 is the last assertion the additive arm ever reaches — L4 sits after it and is never run in the red pass, because the transaction aborts on L3 — so an earlier failure means something other than the drawdown is broken, and the red proof has not been obtained. If the run goes green instead, the case is not reaching the live-credit branch — most likely the pack was left expired, which routes the credit through the arm both shapes agree on.

Now restore the corrected file and run for green:

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

FN=supabase/schema/functions/credit_organisation_flow_pack.sql
cp /tmp/credit_pack_correct.sql "$FN"
if ! grep -q 'v_remainder + excluded.balance_gb' "$FN"; then
  echo "RESTORE FAILED: the settled do-update is not back in the file"; exit 1
fi
if grep -q 'organisation_flow_pack.balance_gb + excluded.balance_gb' "$FN"; then
  echo "RESTORE FAILED: the additive arm is still in the tree"; exit 1
fi
psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$FN"
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0107_organisation_flow_pool.test.sql
rm -f /tmp/credit_pack_correct.sql
```
Expected: PASS, ending with `NOTICE: 0107 organisation flow pool: all assertions passed` and `ROLLBACK`, exit 0. **This green pass is also the only run that reaches L4**, the intra-month top-up: it sits after L3, so the red pass aborts before it, and it is the assertion that pins the founder's rule that a top-up settles the current month's over-draw before it adds headroom (allowance 240, 10 GB of runway, publishing readmitted). If L3 is red and L4 never appears, that is expected; if the green pass ends without `all assertions passed`, read which of the two failed before touching either. The two `grep` guards are not decoration — the whole point of this step is that the additive arm must not survive it, and the file is still untracked here (Step 6 created it, Step 11 commits it), so `git status` and `git diff` report nothing useful about its contents. Reading the file for both the expression that must be present and the one that must be gone is what actually checks the restore; both are written as `if` rather than `&&`/`||` for the same `set -e` reason as above.

- [ ] **Step 10: Run the publish and delivery regression tests**

Rebuilding `publish_stream_blob` earns its own check, separate from the full sweep in Task 7. It is the one function in this slice that sits on a path with no organisation anywhere in it, and every existing test that publishes goes through it.

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

fail=0
for t in supabase/tests/0097_publish_stream_blob_streaming_enabled_gate.test.sql \
         supabase/tests/0065_stream_notification_delivery.test.sql \
         supabase/tests/0086_membership_admitted_at_join_window.test.sql \
         supabase/tests/0093_outbox_wrap_crypto_shred.test.sql \
         supabase/tests/_stream_blob_deliverable_to_recipient_principal.test.sql; do
  echo "--- $t"
  out="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$t" 2>&1)" \
    || { echo "FAILED: $t"; echo "$out" | tail -20; fail=1; }
done
[ "$fail" -eq 0 ] || { echo "PUBLISH REGRESSION FAILED"; exit 1; }
echo "PUBLISH REGRESSION GREEN"
```
Expected: `PUBLISH REGRESSION GREEN`. Those five are the complete set of existing tests that call `publish_stream_blob` (`grep -l "publish_stream_blob" supabase/tests/*.test.sql`), and every publisher in all five is a personal account with no organisation seat, so the new guard must be invisible to every one of them. If any of them starts failing on a Flow message, the guard has been placed wrongly — most likely ahead of the idempotency short-circuit.

- [ ] **Step 11: Commit**

```bash
git add supabase/config.toml supabase/migrations/0107_organisation_flow_pool.sql supabase/schema/functions/_flow_pool_for_publisher.sql supabase/schema/functions/_organisation_flow_bundled_gb.sql supabase/schema/functions/_organisation_flow_pack_available.sql supabase/schema/functions/_organisation_flow_reconcile_exhaustion.sql supabase/schema/functions/_organisation_flow_grace_window.sql supabase/schema/functions/_organisation_flow_admits_publish.sql supabase/schema/functions/get_organisation_flow_pool.sql supabase/schema/functions/credit_organisation_flow_pack.sql supabase/schema/functions/_flow_debit.sql supabase/schema/functions/publish_stream_blob.sql supabase/tests/0107_organisation_flow_pool.test.sql
git commit -m "feat(org): the whole organisation flow pool - seat bundle, expansion pack on its own per-organisation row, gauge read - and the ADR-0042 overflow pause wired into publish"
```

---

### Task 5: Sponsored receive entitlement

**Files:**
- Create: `supabase/migrations/0108_organisation_sponsored_receive.sql`
- Create: `supabase/schema/functions/_enqueue_account_notice.sql`
- Create: `supabase/schema/functions/_release_sponsored_receive.sql`
- Create: `supabase/schema/functions/sponsor_stream_seat.sql`
- Create: `supabase/schema/functions/withdraw_stream_sponsorship.sql`
- Modify: `supabase/schema/functions/revoke_licence.sql`
- Modify: `supabase/schema/functions/transfer_licence.sql`
- Modify: `supabase/schema/functions/assign_licence.sql`
- Modify: `supabase/schema/functions/propose_capture.sql`
- Modify: `supabase/schema/functions/remove_organisation_member.sql`
- Test: `supabase/tests/0108_organisation_sponsored_receive.test.sql`

**Interfaces:**
- Consumes: `public.is_organisation_admin(uuid)` from Task 1, org streaming seats from Task 3; the existing `public.stream_entitlement`, `public._stream_entitlement_admits(uuid)`, `public.accept_capture(uuid)`, `public._audit_append(...)`.
- Produces:
  - `public.stream_entitlement.sponsoring_organisation_id` column
  - `public.stream_entitlement.pre_sponsorship_status` and `public.stream_entitlement.pre_sponsorship_source` columns — the snapshot that makes withdrawal restorable
  - `public.account_notice_delivery` table — the owed-notice outbox
  - `public._enqueue_account_notice(p_account_id uuid, p_kind text, p_channel text, p_organisation_id uuid, p_licence_id uuid, p_actor_account_id uuid) returns integer` — internal, granted to nobody
  - `public._release_sponsored_receive(p_licence_id uuid, p_previous_assignee uuid) returns integer` — internal, granted to nobody
  - `public.sponsor_stream_seat(p_licence_id uuid, p_account_id uuid) returns void` — takes all three lock levels: the organisation row (for its D8 membership guard), then the seat, then the target's entitlement
  - `public.withdraw_stream_sponsorship(p_licence_id uuid) returns void`
  - `public.revoke_licence(uuid)`, `public.transfer_licence(uuid, uuid)`, `public.assign_licence(uuid, uuid)` — unchanged signatures, now locking the seat row before reading its assignee and releasing the entitlement with the seat. `transfer_licence` and `assign_licence` additionally refuse an organisation `streaming` seat, and `assign_licence`'s organisation arm requires an active organisation membership on the target (founder decision D8), taken under the organisation row lock so the guard cannot race a concurrent removal; both personal arms are unchanged and neither takes that lock
  - `public.propose_capture(uuid, uuid, uuid)` — unchanged signature; now refuses a `streaming` licence offer outright, and locks then releases the entitlement when its bundled assign re-points the seat
  - `public.remove_organisation_member(uuid, uuid)` — unchanged signature; now sweeps the removed account's organisation seats through the same helper, under the seat rows' own locks (founder decision D1)

The existing `school_sponsored` value of `stream_entitlement_source` is reused; no new enum value. This is the one place where one account's action writes another account's entitlement, so the gate is written first and tested hardest.

#### Four founder decisions land in this task, and each changes shipped behaviour

**D1 — removal frees the seat.** `remove_organisation_member` was written in Task 2 with the seat sweep explicitly deferred, and the design document asserted the opposite as a fact. The founder settled it in the design's favour: removal unassigns every organisation seat the account holds and releases any sponsorship riding on one. The sweep lands here rather than in Task 2 because it reads `licence.organisation_id`, `licence.product` and `_release_sponsored_receive` — a column, a column and a function that Task 2 predates. Step 10 rebuilds the canonical file in place and adds the sweep between the state stamp and the audit append; nothing Task 2 wrote is removed.

**D2 — withdrawal restores the pre-sponsorship state.** An earlier draft of `_release_sponsored_receive` set `status = 'lapsed'` unconditionally, and `lapsed` is strictly *below* where an untouched parent sits. `_stream_entitlement_admits` admits an account with no row at all and admits `status = 'none'` with a null `trial_started_at`; it denies `lapsed`. The latent-trial bootstrap in `fetch_stream_blob_ciphertext` sits *behind* that predicate's raise and its UPDATE requires `status = 'none'`, so a lapsed row reaches neither branch. The one thing in the schema that writes `status = 'none'` is `_release_sponsored_receive`'s own latent arm, added by this task, and it fires only for a `school_sponsored` row whose snapshot was `none` or `trial` — never for a `lapsed` one, which restores to `lapsed`; nothing deletes from `stream_entitlement`. So the only escape from `lapsed` is still the parent paying. A term of school sponsorship would have permanently burnt a free trial the parent held before the school ever touched them. So the entitlement now carries a snapshot of what it was before sponsorship overwrote it, and withdrawal restores from it.

**D3 — two organisations may sponsor the same parent.** Siblings at different schools is ordinary, `stream_entitlement`'s primary key is `account_id`, and nothing refuses a second sponsor. The release helper is therefore **not** organisation-scoped: any still-assigned streaming seat, from any organisation, keeps the entitlement alive, and the helper re-points `sponsoring_organisation_id` at whichever organisation still funds it. `sponsoring_organisation_id` is a pointer to *one* live funder, not the authoritative set — the authoritative set is the assigned streaming seats, and the helper is what keeps the pointer honest.

**D8 — a seat or sponsorship target must hold an active organisation membership.** `sponsor_stream_seat` and the **organisation arm** of `assign_licence` both require an `organisation_membership` row for the seat's organisation with `state = 'active'`. Without it, D1's sweep is a one-shot action rather than an invariant: an administrator could remove a parent, watch the seat come back, and re-sponsor the same removed account in the next call with no error at all. With it, removal frees the seats and **keeps** them free until an administrator reinstates the account by name through `reinstate_organisation_member`. The personal arm of `assign_licence` is untouched — a personally-owned or `free_personal` seat has `organisation_id is null`, so the guard cannot fire and that path behaves exactly as it does today. Case O asserts all three halves: the refusals, the admission after reinstatement, and the untouched personal arm.

**And "keeps them free" is a claim about concurrency, so both guards take the ORGANISATION lock.** Each reads a table it does not write (`organisation_membership`) and then writes rows that read does not cover — the same write-skew shape the lock hierarchy below closes everywhere else it appears in this slice. `remove_organisation_member` holds the organisation row and then locks only the seats **already assigned** to the account it is removing, so an *unassigned* seat was outside its lock set entirely and the two lock sets were disjoint: under READ COMMITTED, admin B could sponsor a free seat to an account admin A was concurrently stamping `removed`, pass the membership guard on a pre-removal snapshot, and commit. Nothing reconciles that afterwards. Both functions therefore acquire ORGANISATION first, by the two-phase read the lock-hierarchy subsection below describes, and `assign_licence` does it **only** when the seat has an `organisation_id`.

**What D8 does NOT cover, stated plainly rather than implied.** The guard is on those two functions and nothing else, because those are the two the founder named and widening a gate is not a decision this plan gets to take on its own. `transfer_licence` and `propose_capture` also write `licence.assignee_id`, and neither checks organisation membership — but neither can put an organisation **streaming** seat onto anybody, removed or otherwise, because both refuse a streaming seat outright (`transfer_licence` from Step 8, `propose_capture` from Step 9). So the reachable residual is exactly this: an administrator can still `transfer_licence` or `propose_capture` an organisation **photographer** seat onto an account that is not an active member of that organisation, including a removed one. That seat confers capture and 200 GB of pool bundle, not a receive entitlement, and it is a deliberate act by an administrator of that organisation rather than something that happens on its own. Closing it is a one-line guard on each, and it belongs to whoever next revisits the photographer offer.

#### The seat-return hole this task closes

`revoke_licence` and `transfer_licence` free or re-point a seat without touching `stream_entitlement`. There is no trigger on `public.licence`, and `_stream_entitlement_admits` gates on `status` alone. The consequences are concrete:

- **Revoke, then re-sponsor.** Revoking a sponsored seat leaves the parent's entitlement `active`. Sponsoring the freed seat to somebody else lights up a second live entitlement. Repeat, and **one billed seat backs an unlimited number of active entitlements**.
- **Transfer.** Re-pointing a sponsored seat leaves the *old* assignee entitled and makes the new one entitled too.
- **Assign over an existing assignee.** `assign_licence` has the same shape as `transfer_licence` and the same hole.
- **And the mirror of both, which the first pass missed.** `assign_licence` and `transfer_licence` write `licence.assignee_id` and nothing else, so handing out a *previously unassigned* organisation streaming seat through either of them produces the opposite failure: a seat the school is billed for that funds no entitlement at all. It counts in the seat inventory, it counts towards D4's assigned-seat pre-flight so the school can no longer cancel it, and it counts as a live funder in the release helper's survivor probe — while the person holding it receives nothing, and nothing anywhere reconciles the discrepancy. Step 8 closes it the same way `propose_capture` is closed: both refuse an organisation `streaming` seat and point at `sponsor_stream_seat`, which writes the seat and the entitlement together. `revoke_licence` keeps working on one, because freeing a seat is not handing one out.
- **`propose_capture`.** The one that was easiest to miss, because it does not look like a seat function at all — it is the photographer *offer*, and the seat assignment is a bundled side effect three lines long. It updates `licence.assignee_id` directly, has never had a product check, and its only seat gate is `is_licence_owner`, which Task 3 widens to admit organisation admins. So the same admin who can sponsor can also hand a receive-only `streaming` seat to a staffer as though it were a capture licence, and re-point a sponsored seat out from under a parent, and neither act releases anything. Founder decision, 2026-07-27: it gets **both** fixes.

#### The invariant, with every path named

The rule is: **every function in `supabase/schema/functions/` that can leave a previously-assigned account without the seat that was funding it calls `_release_sponsored_receive`.** That sentence is only worth writing if the enumeration behind it is complete, so here it is in full — the answer to `grep -l "assignee_id" supabase/schema/functions/` **after this slice lands**, sorted into what each one actually does. (Run before Task 3 it returns eight files; run after Task 5 it returns sixteen, and every one of the sixteen is accounted for below. A reviewer running the command as the check should get the same set the table does, or the enumeration is not doing its job.)

**Seven functions write `licence.assignee_id` on an EXISTING row.** All seven either call the helper or provably have no previous assignee to release:

| Function | What it does to `assignee_id` | How the entitlement follows |
|---|---|---|
| `revoke_licence` | sets it `null` | locks the row, captures the previous assignee, then calls the helper |
| `transfer_licence` | re-points it | **refuses an organisation `streaming` seat outright**; otherwise locks the row, captures the previous assignee and calls the helper when it actually changed |
| `assign_licence` | re-points it | **refuses an organisation `streaming` seat outright**, and requires an active organisation membership on the target (D8) — taken under the organisation row lock on the organisation arm, so the guard cannot race a removal; otherwise locks the row, captures the previous assignee and calls the helper when it actually changed |
| `propose_capture` | re-points it, as the bundled assign half of the offer | raises on a `streaming` offer; otherwise locks the row, captures the previous assignee and calls the helper when it actually changed |
| `withdraw_stream_sponsorship` (new here) | sets it `null` | locks the row, then calls the helper directly — that is the whole point of the function |
| `remove_organisation_member` (rebuilt here, D1) | sets it `null` for **every** organisation seat the removed account holds | holds the organisation row lock, then locks that account's seats for that organisation `for update` in a stable order, unassigns each and calls the helper on each. A photographer seat is just returned to the pool, because the helper reads the seat's own product and does nothing for one |
| `sponsor_stream_seat` (new here) | assigns it | holds the organisation row (so the D8 membership guard cannot race a removal), then locks the seat row **before** reading `assignee_id`, and then refuses any seat already assigned to a different account — so under that lock there is genuinely never a previous assignee to release. Unlocked, the same guard was a read-then-write that two admins could both clear, which is why the lock is part of the guarantee and not an optimisation |

**Two functions write `licence.assignee_id` only on INSERT and never re-point an existing row**, so no entitlement can be stranded by them: `create_account` (mints the account's own `free_personal` seat, `on conflict do nothing`) and `sync_subscription` (mints new seats with `assignee_id` null and deletes only surplus seats whose `assignee_id` is already null — a posture that stays harmless for it, because a Click capture seat funds no receive entitlement).

**One function deletes seats, and it is the path this enumeration previously exempted on false grounds.** `sync_organisation_subscription` mints unassigned seats and deletes only unassigned surplus, and an earlier draft of this table justified it with "an in-use seat is never reclaimed". That is a true description of the code and was a **false justification** the moment a seat could fund a receive entitlement: deleting fewer rows than the surplus and falling through silently let a school sync `(org, ref, 0, 0)`, record zero paid seats, and leave five sponsored parents receiving indefinitely with nothing anywhere to reconcile it later — `_stream_entitlement_admits` gates on entitlement status alone and never reads a licence or a subscription. Founder decision D4 closes it in Task 3: a requested count below the **assigned** count raises, naming the product and how many must be withdrawn or revoked first. The seat and the entitlement cannot part company through the reconcile either — not because the delete is safe, but because the call is refused before anything is written.

**Six functions read it and never write it**, so none of them can strand anything: `is_assignee` and `_licence_applies_to_click` (both pre-existing), plus four this slice adds — `_flow_pool_for_publisher` (`where l.assignee_id = p_account`), `_organisation_flow_bundled_gb` (`and l.assignee_id is not null`), `list_organisation_seats` (returns the column) and `_release_sponsored_receive` itself (`and l2.assignee_id = p_previous_assignee`, its D3 survivor probe). They are listed because the grep returns them: an enumeration that silently omits four files is worse than no enumeration, since the discrepancy reads as a missed *writer* rather than as stale prose.

**One path destroys seats without any function touching the column, and it is closed in the schema rather than by prose.** A cascade from `public.organisation` would remove every funding seat with no release — `_release_sponsored_receive` needs a licence row to work from, and after a cascade there is none — leaving each sponsored parent `active` / `school_sponsored` funded by nothing. Task 3 therefore declares `licence.organisation_id` and `subscription.organisation_id` `on delete restrict`, so an organisation that owns anything cannot be deleted at all; closure is what `state = 'closed'` is for. The one remaining non-function path is the pre-existing `licence.subscription_id ... on delete cascade` from `0004_commercial.sql`: deleting a subscription row directly still takes its seats with it. No RPC in the product does that, it needs raw database access the project's own rules forbid, and the operator rule is stated here so it is a known rule rather than a discovered one — **reconcile a subscription to zero through `sync_organisation_subscription`, which D4 makes refuse while seats are assigned; never delete the row.**

That is the complete set. The residual risk named in the design — that a *further* writer gets added later and forgets the helper — is unchanged and is a review rule, not something the schema can enforce: there is no trigger on `public.licence` and this task does not add one, because a trigger cannot see `auth.uid()`'s intent and would fire on the seat-minting paths too.

#### The lock hierarchy: ORGANISATION, then LICENCE, then STREAM_ENTITLEMENT

This subsection exists because a series of separate findings each told a different function in this slice to take a row lock, and separately-worded patches applied by different hands is exactly how an AB-BA deadlock gets built. There is one order, it is forced by the lock the governance trio already takes, and every function below obeys it. **The table is the source of truth: each function's structural assertion is derived from its row, one `for update` per level, so the two cannot drift apart.**

**The rule, in one line: acquire `public.organisation`, then `public.licence`, then `public.stream_entitlement`. Never the reverse, and never skip a level you are going to need.**

Why those three, and why that order. `remove_organisation_member` must hold the organisation row (the last-admin guard counts rows it does not write) and must then touch the removed account's seats and their entitlements — so organisation-before-licence-before-entitlement is already forced on the longest path in the slice. Everything else is a prefix or a suffix of that chain, which is what makes the order safe:

| Function | Locks it takes, in order |
|---|---|
| `set_organisation_role`, `reinstate_organisation_member` | ORGANISATION |
| `sync_organisation_subscription` | ORGANISATION, then LICENCE (every seat on the subscription, `order by l.id`) |
| `remove_organisation_member` | ORGANISATION, then LICENCE (the account's seats, `order by l.created_at, l.id`), then — inside the helper — STREAM_ENTITLEMENT |
| `sponsor_stream_seat` | ORGANISATION (the seat's owner), then LICENCE (the one seat), then STREAM_ENTITLEMENT (the target's row) |
| `withdraw_stream_sponsorship` | LICENCE (the one seat), then — inside the helper — STREAM_ENTITLEMENT |
| `assign_licence` | ORGANISATION (**the organisation arm only** — the personal arm takes no organisation lock, because a personally-owned seat has no organisation), then LICENCE (the one seat), then — inside the helper — STREAM_ENTITLEMENT |
| `revoke_licence`, `transfer_licence`, `propose_capture` | LICENCE (the one seat), then — inside the helper — STREAM_ENTITLEMENT |
| `_release_sponsored_receive` | STREAM_ENTITLEMENT (the previous assignee's row), always last, always called with the licence lock already held by its caller |
| `accept_organisation_invitation` | the invitation row only — it takes none of the three, so a join can block behind a governance change but can never cycle with one |

**Why the two D8 guards take the ORGANISATION lock, when neither writes an organisation row.** Founder decision D8 makes an active `organisation_membership` row a precondition for a seat, and both guards are `not exists` reads of a table they do not write followed by writes to `licence.assignee_id` (and, for sponsorship, `stream_entitlement`). That is the same write-skew shape every other row lock in this table exists to close — and `remove_organisation_member`, the function that makes the guard's answer change, holds the ORGANISATION row and then locks only the seats **already assigned to the account it is removing.** An *unassigned* seat is therefore outside its lock set, and under READ COMMITTED the two lock sets were provably disjoint: admin B could sponsor an unassigned seat to an account admin A was concurrently stamping `removed`, pass the membership guard on a pre-removal snapshot, and commit a billed seat funding a live entitlement for a removed member. ORGANISATION is the level both sides have in common, so both guards take it. `assign_licence` takes it **only** when the seat has an `organisation_id` — the personal arm gains no lock at all and is byte-for-byte what it is today.

**Both do it as a two-phase read, and that is safe for one specific reason.** The organisation to lock is named by the seat, so the seat has to be read before the lock can be taken — and reading it `for update` first would invert the hierarchy. So each plain-reads `licence.organisation_id`, takes the organisation lock, and only then takes the seat's own `for update`, which is the read every later guard uses. The unlocked pre-read is safe because **`licence.organisation_id` is immutable once the row is minted**: the only writers of that column are `sync_organisation_subscription` and `sync_subscription` on INSERT, no function in the schema updates it, and Task 3 makes the foreign key `on delete restrict` so the organisation cannot vanish underneath it. If a later change ever makes that column mutable, these two functions are where it breaks.

Three consequences worth stating because they are the ones a reader will want to check:

- **Multi-row lock steps use a deterministic order.** `sync_organisation_subscription` takes seats `order by l.id`; the D1 sweep takes them `order by l.created_at, l.id`. Two callers of the *same* function in the same organisation are already serialised by the organisation lock they both took first, and two callers in different organisations touch disjoint seat sets, so the orderings cannot cross.
- **`_release_sponsored_receive` never takes a lock above it.** It reads its own licence row unlocked, and that is safe precisely because every one of its six callers holds that row's lock before calling. If a seventh caller is ever added, it takes the licence lock first or the invariant breaks — that is the one rule a reviewer has to enforce by reading.
- **A single-transaction test cannot exhibit any of this.** There is one session, so write skew and lock ordering are not expressible behaviourally. Every lock is therefore pinned by a structural `pg_get_functiondef(...) like '%for update%'` assertion, and **each assertion's pattern is derived from this table rather than written per function: one `for update` for every level that function takes in its OWN body.** The helper's entitlement lock is not counted in its callers' patterns, because the helper carries its own assertion. That yields **thirteen** assertions across three test files — four in case P of `0105_organisation_invitation.test.sql` (`set_organisation_role`, `remove_organisation_member` and `reinstate_organisation_member` for the organisation row, plus `accept_organisation_invitation` for the invitation row, one level each at that point in the slice), one in case H of `0106_organisation_owned_seats.test.sql` (`sync_organisation_subscription`, doubled), and eight in case P of `0108_organisation_sponsored_receive.test.sql`, whose patterns are singled, doubled or tripled to match the rows above. `remove_organisation_member` is asserted twice on purpose: 0105 pins the Task 2 body's single organisation lock, and 0108 pins the doubled pattern the D1 sweep adds in Task 5. A single-`for update` pattern on a function that takes two locks is not a weak assertion, it is a **wrong** one: it passes with either lock deleted, which is how `sponsor_stream_seat` — the slice's only cross-account entitlement write — came to hold two locks under an assertion that required one. **The counting rule has one maintenance obligation, and every function in the table above obeys it: no comment INSIDE a function body may spell the lock keywords out.** `pg_get_functiondef` returns the body verbatim, comments included, so a body comment mentioning them inflates the count and lets a real lock be deleted silently. Each function's ADR-0050 header block sits *outside* `create or replace function` and is therefore never counted, which is where that discussion belongs; the bodies say "LOCK ORDER STEP n" and name the level instead. Structural assertions are weaker than behavioural ones and are used here only where a behavioural one is impossible.

#### The lapse is silent in-app, but the parent is told by email

Founder decision, 2026-07-27. When a sponsored streaming seat is freed by any path, the parent's receive entitlement lapses **without an interactive prompt** — no modal, no blocking dialogue, nothing that makes a school's administrative act feel like the parent's problem. But a notification is **owed** to them, explaining what happened and who did it.

Slice 1 has no email provider — none exists anywhere in the backend; the only SMTP in the repo is Supabase auth's own magic-link delivery. So the honest structure is: **enqueue a durable owed-notice row now, and let slice 2's email delivery drain it.** No SMTP call is invented here, and the requirement is not quietly dropped either.

`public.account_notice_delivery` is a faithful copy of the existing outbox idiom (`approval_notification_delivery` in 0063, `stream_notification_delivery` in 0065) — the same seven lifecycle columns, the same four states, the same three indexes, the same `on conflict ... do update` re-arm. Three things differ, each for a stated reason:

1. **It is account-keyed, not device-keyed.** Both existing outboxes have `push_token_id uuid **not null**`, so an account with no registered device gets **zero** owed rows. The parent whose sponsorship lapsed is precisely the person who may have no myClick device — that is *why* the channel is email. Reusing either table means dropping a NOT NULL on a security-reviewed table, and the live-unique index leads with `push_token_id`, so under Postgres' default `NULLS DISTINCT` the ON CONFLICT re-arm would silently stop firing and every withdrawal would write another row.
2. **It carries a `channel` column, checked at exactly `('email')`.** Widening it later is a one-line constraint swap. Pretending to support channels we cannot send is the dishonest version.
3. **It holds no email address, ever.** By standing posture no address is persisted in the app schema; `auth.users` is the only holder, read on demand inside a `SECURITY DEFINER` body (`get_account_id_by_email`, 0072, service-role only; `admin_member_verified_emails`, 0081, which was held at the merge gate as posture-cracking and carries its own ADR, PROTOCOL note and DPIA note). The owed row keys on `target_account_id`; resolving the address is the deferred claim RPC's job and needs its own sign-off.

**`claim_*`, `mark_*` and the edge function are deliberately deferred, and that is what makes the deferral honest.** `claim_account_notice_deliveries` is the function that must read `auth.users.email` — a posture decision explicitly outside slice 1's scope. Slice 2 adds it as a straight copy of 0063's bodies. Keep all four states from day one so that slice adds no `ALTER`.

The `_audit_append` call stays: it is the record that the act *happened*. The owed row is a different thing — work that is **not yet done**. Do not try to drain the audit log: it has no `state`, no `attempt_count`, no claim, no way to record "already emailed" without mutating an append-only ledger, and its only indexes are `(click_id, created_at)` and `(actor_id)` with `click_id` NULL for every organisation event.

**The enqueue is gated on a lapse actually happening.** `withdraw_stream_sponsorship` on a self-paying parent matches zero entitlement rows (case F below) — that parent's access never changed, and emailing them "your sponsorship lapsed" would be a support ticket we manufactured. `_release_sponsored_receive` therefore reads `row_count` and enqueues only when it is greater than zero.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0108_organisation_sponsored_receive.test.sql`:

```sql
-- 0108_organisation_sponsored_receive.test.sql
--
-- Contract under test:
--   A. An org admin holding an unassigned STREAMING seat can sponsor a parent:
--      the parent's entitlement becomes active/school_sponsored, and the seat
--      is assigned to them.
--   B. A NON-ADMIN cannot sponsor. This is the cross-account write, so it is
--      the assertion that matters most.
--   C. An admin cannot sponsor using a PHOTOGRAPHER seat.
--   D. Precedence: sponsorship does NOT overwrite an existing own_subscription.
--   E. Withdrawal RESTORES the pre-sponsorship state, frees the seat, and leaves
--      exactly ONE owed notice naming the organisation and the actor. The parent
--      here never started a trial, so they go back to the LATENT arm — 'none'
--      with a null trial_started_at — and the delivery gate still admits them.
--      Hard-coding 'lapsed' here would burn a free trial the school never gave
--      them (founder decision D2).
--   E3. The other two restore paths: a trial still in window comes back as
--      'trial', and a trial that has genuinely expired comes back as 'lapsed'.
--   F. Withdrawal does NOT lapse a parent who has their own subscription, and
--      owes them NO notice.
--   F2. TWO ORGANISATIONS, ONE PARENT (founder decision D3). Siblings at
--      different schools. Each school withdraws in turn: the first withdrawal
--      leaves the parent active and re-points the entitlement at the surviving
--      sponsor, and only the second one releases anything.
--   G. ESCALATION: a sponsored parent holds a paid STREAMING seat. Admitted to a
--      Click, they must still be REFUSED capture. Without the product predicate
--      in _licence_applies_to_click this passes silently and R49 buys R99.
--   H. SEAT-RETURN via revoke_licence lapses the previous assignee.
--   I. transfer_licence REFUSES an organisation streaming seat, leaves the seat
--      and the sponsorship untouched, still moves a PHOTOGRAPHER seat, and does
--      not lapse an entitlement a DIFFERENT seat funds — plus the structural check
--      that the release call is in the shipped definition.
--   J. The same three halves for assign_licence.
--   K. propose_capture REFUSES a streaming seat as the offered licence, and
--      leaves the seat unassigned. Today it assigns it silently.
--   L. propose_capture still assigns a PHOTOGRAPHER seat, re-points it, and does
--      NOT lapse a sponsored receive entitlement that a DIFFERENT seat funds —
--      plus a structural check that the release call is actually in the shipped
--      definition. See the note above case L for why that half is structural.
--   M. The owed-notice outbox is deny-all and its enqueue helper is ungranted.
--   N. SEAT RETURN via remove_organisation_member (founder decision D1). Removing
--      a member unassigns EVERY organisation seat they hold and releases the
--      sponsorship riding on a streaming one: the streaming seat comes back
--      unassigned AND the entitlement is restored per D2, and a photographer seat
--      comes back unassigned too. This is the case the design document and the
--      plan used to disagree about.
--   O. AN ACTIVE ORGANISATION MEMBERSHIP IS A PRECONDITION FOR A SEAT (founder
--      decision D8). The member removed in case N cannot be re-sponsored and
--      cannot be handed an organisation seat until an admin reinstates them by
--      name — which is what turns D1 from a one-shot sweep into an invariant.
--      The personal (non-organisation) arm of assign_licence still works.
--   P. STRUCTURAL: every function that reads licence.assignee_id and then writes
--      it holds the row lock across both, and the release helper locks the
--      entitlement row it is about to write. Write skew needs two sessions and
--      this file has one, so the shipped text is what is asserted.
--   Q. A SUSPENDED ORGANISATION IS REFUSED BY EVERY GATED FUNCTION (founder
--      decision D7). Case E of 0104 asserts the predicate itself; this is the
--      other half of D7's claim — that ONE predicate removes the whole write
--      surface — and it can only be asserted where the whole surface exists.
--      Sponsoring, assigning, withdrawing, inviting and the subscription reconcile
--      all raise; a token minted while the organisation was still active is
--      refused at accept time by that function's own state guard; and all four
--      admin reads go quiet rather than raising. It runs in the body between O and
--      M for that reason, and restores 'active' before either of them.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_par    uuid := gen_random_uuid();
    v_payer  uuid := gen_random_uuid();
    v_other  uuid := gen_random_uuid();
    v_trial  uuid := gen_random_uuid();
    v_stale  uuid := gen_random_uuid();
    v_sib    uuid := gen_random_uuid();
    v_staff  uuid := gen_random_uuid();
    -- Never a member of any organisation in this file. Case Q needs an account
    -- that an accept could otherwise legitimately admit.
    v_out    uuid := gen_random_uuid();
    v_org    uuid;
    v_org2   uuid;
    -- The seat inventory, materialised ONCE and then indexed. See the comment at
    -- the point of use: every seat below must be a DISTINCT licence row.
    v_seats  uuid[];
    v_photos uuid[];
    v_seat   uuid;
    v_seat2  uuid;
    v_seat3  uuid;
    v_seat4  uuid;
    v_seat5  uuid;
    v_seat6  uuid;
    v_seat7  uuid;
    v_seat8  uuid;
    v_seat9  uuid;
    v_seat_a  uuid;
    v_seat_b  uuid;
    v_photo  uuid;
    v_photo2 uuid;
    v_photo3 uuid;
    v_photo4 uuid;
    v_pers   uuid;
    v_click  uuid;
    v_ctok   text;
    v_tok    text;
    v_status public.stream_entitlement_status;
    v_source public.stream_entitlement_source;
    v_prestat public.stream_entitlement_status;
    v_started timestamptz;
    v_sporg  uuid;
    v_assg   uuid;
    v_actor  uuid;
    v_licref uuid;
    v_n      int;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'sp-admin@test.local'), (v_par, 'sp-parent@test.local'),
        (v_payer, 'sp-payer@test.local'), (v_other, 'sp-other@test.local'),
        (v_trial, 'sp-trial@test.local'), (v_stale, 'sp-stale@test.local'),
        (v_sib,   'sp-sibling@test.local'), (v_staff, 'sp-staff@test.local'),
        (v_out,   'sp-outsider@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('sp-admin@test.local');
    perform pg_temp.become(v_par);   perform public.create_account('sp-parent@test.local');
    perform pg_temp.become(v_payer); perform public.create_account('sp-payer@test.local');
    perform pg_temp.become(v_other); perform public.create_account('sp-other@test.local');
    perform pg_temp.become(v_trial); perform public.create_account('sp-trial@test.local');
    perform pg_temp.become(v_stale); perform public.create_account('sp-stale@test.local');
    perform pg_temp.become(v_sib);   perform public.create_account('sp-sibling@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('sp-staff@test.local');
    perform pg_temp.become(v_out);   perform public.create_account('sp-outsider@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    perform public.sync_organisation_subscription(v_org, 'web-sponsor-001', 4, 12, 'org', null);

    -- EVERY ACCOUNT THIS SCHOOL SEATS IS FIRST A MEMBER OF IT (founder decision
    -- D8). sponsor_stream_seat and the organisation arm of assign_licence both
    -- require an ACTIVE organisation_membership row, so the parents have to come
    -- in through an invitation before any seat can reach them. One REUSABLE cohort
    -- invitation (max_uses null) carries the whole group, which is the flow the
    -- design describes for a school inviting four hundred parents.
    v_tok := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', null);
    perform pg_temp.become(v_par);   perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_payer); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_trial); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_stale); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_sib);   perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_other); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);

    -- BIND EVERY SEAT VARIABLE TO A DISTINCT LICENCE ROW, ONCE, UP FRONT.
    --
    -- This is not tidiness. All sixteen of this organisation's seats are minted by
    -- a SINGLE bulk `insert ... from generate_series(...)` inside
    -- sync_organisation_subscription, so licence.created_at is the transaction
    -- timestamp for every one of them and an ordering of `created_at, id` collapses
    -- to `id` alone. Re-querying "the first unassigned seat" after an earlier seat
    -- has been freed therefore hands back the SAME minimum-id row every time, and
    -- six of the variables below would silently alias onto one licence — after
    -- which a case asserting that seat X is unassigned reads a row some other case
    -- has since assigned, and the file fails for a reason that has nothing to do
    -- with the behaviour under test. Materialising the inventory in a stable order
    -- and indexing it is what makes each case below independent of every other.
    select array_agg(l.id order by l.id) into v_seats
      from public.licence l
     where l.organisation_id = v_org and l.product = 'streaming';
    assert coalesce(array_length(v_seats, 1), 0) = 12,
        'setup: expected 12 streaming seats, got ' || coalesce(array_length(v_seats, 1), 0);
    select array_agg(l.id order by l.id) into v_photos
      from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer';
    assert coalesce(array_length(v_photos, 1), 0) = 4,
        'setup: expected 4 photographer seats, got ' || coalesce(array_length(v_photos, 1), 0);

    v_seat   := v_seats[1];    -- A, then re-sponsored in L
    v_seat2  := v_seats[2];    -- D, the self-paying parent
    v_seat3  := v_seats[3];    -- H, revoke_licence
    v_seat4  := v_seats[4];    -- I, transfer_licence
    v_seat5  := v_seats[5];    -- J, assign_licence
    v_seat6  := v_seats[6];    -- E3, the mid-trial parent
    v_seat7  := v_seats[7];    -- E3, the expired-trial parent
    v_seat_a := v_seats[8];    -- F2, Greenfield's half of the two-school case
    v_seat8  := v_seats[9];    -- N and O, the staffer
    v_seat9  := v_seats[10];   -- Q, never assigned, so only the D7 gate can refuse it
    v_photo  := v_photos[1];   -- C and L
    v_photo2 := v_photos[2];   -- N and O
    v_photo3 := v_photos[3];   -- I
    v_photo4 := v_photos[4];   -- J

    -- Guard against a VACUOUS case B. An exception handler cannot tell "denied"
    -- from "function does not exist", so B would pass in the red phase for the
    -- wrong reason. Assert the function is actually there first.
    assert to_regprocedure('public.sponsor_stream_seat(uuid, uuid)') is not null,
        'B: sponsor_stream_seat is missing; case B would pass vacuously';

    -- B: a non-admin must not be able to do this.
    perform pg_temp.become(v_par);
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_seat, v_par);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'B: a non-admin sponsored a seat';
    assert not exists (select 1 from public.stream_entitlement e
                        where e.account_id = v_par and e.status = 'active'),
        'B: a non-admin call still granted an entitlement';

    -- A. The admin sponsors.
    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat, v_par);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'A: sponsored parent is not active';
    assert v_source = 'school_sponsored', 'A: source is not school_sponsored';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat;
    assert v_assg = v_par, 'A: seat not assigned to the parent';
    assert public._stream_entitlement_admits(v_par), 'A: gate does not admit the sponsored parent';

    -- C. A photographer seat cannot sponsor.
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_photo, v_payer);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'C: a photographer seat was used to sponsor receive';

    -- D. Precedence: an own subscription is not overwritten.
    perform pg_temp.become(v_payer);
    perform public.sync_stream_subscription(
        'apple_iap'::public.subscription_provider, 'storekit-sp-payer', 'stream', null, null);
    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat2, v_payer);
    select e.source into v_source from public.stream_entitlement e where e.account_id = v_payer;
    assert v_source = 'own_subscription', 'D: sponsorship overwrote an own subscription';

    -- G. ESCALATION. The parent holds a paid STREAMING seat (case A). Put them in
    --    a SCHOOL Click so the free_personal arm cannot mask the result, and
    --    assert accept_capture REFUSES. Before the product predicate landed in
    --    _licence_applies_to_click this succeeded: kind='paid' was the whole test.
    perform pg_temp.become(v_admin);
    v_click := public.create_click(encode('greenfield-3b'::bytea, 'base64'), 'school');
    v_ctok  := public.create_invite(v_click, now() + interval '1 day', null);
    perform pg_temp.become(v_par);
    perform public.join_click(v_ctok);
    v_raised := false;
    begin
        perform public.accept_capture(v_click);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a sponsored parent self-granted capture from a streaming seat';
    assert not exists (select 1 from public.membership m
                        where m.click_id = v_click and m.account_id = v_par and m.can_capture),
        'G: can_capture was set despite the raise';

    -- E. Withdrawal RESTORES the pre-sponsorship state, frees the seat, owes ONE
    --    notice. v_par had NO entitlement row before case A sponsored them, so
    --    the state being restored is the LATENT-TRIAL arm: status 'none' with
    --    trial_started_at still null. _stream_entitlement_admits admits exactly
    --    that, and denies 'lapsed' — which is why hard-coding 'lapsed' here would
    --    have left the parent WORSE OFF than if the school had never touched
    --    them, with no way back except paying. That is founder decision D2, and
    --    this pair of assertions is what pins it.
    perform pg_temp.become(v_admin);
    perform public.withdraw_stream_sponsorship(v_seat);
    select e.status, e.source, e.trial_started_at, e.sponsoring_organisation_id,
           e.pre_sponsorship_status
      into v_status, v_source, v_started, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'none',
        'E: withdrawal did not restore the latent state, got ' || v_status;
    assert v_source is null, 'E: withdrawal left a stale source behind';
    assert v_started is null, 'E: withdrawal invented a trial start';
    assert v_sporg is null, 'E: withdrawal left the sponsoring organisation set';
    assert v_prestat is null, 'E: withdrawal did not clear the pre-sponsorship snapshot';
    assert public._stream_entitlement_admits(v_par),
        'E: the delivery gate no longer admits a parent restored to the latent arm';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat;
    assert v_assg is null, 'E: seat not returned to the pool';

    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'E: expected exactly one owed notice, got ' || v_n;
    select d.actor_account_id, d.licence_id into v_actor, v_licref
      from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_actor = v_admin, 'E: the owed notice does not name who did it';
    assert v_licref = v_seat, 'E: the owed notice does not name the seat';
    assert exists (select 1 from public.account_notice_delivery d
                    where d.target_account_id = v_par
                      and d.kind = 'sponsorship-withdrawn'
                      and d.channel = 'email'
                      and d.organisation_id = v_org),
        'E: the owed notice is not routed to email for this organisation';

    -- E2. A second withdrawal on the same, now-unassigned seat is a no-op and
    --     owes nothing further.
    perform public.withdraw_stream_sponsorship(v_seat);
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'E2: an idempotent re-withdrawal owed a second notice, count = ' || v_n;

    -- E3. The other two restore paths, so all three of D2's outcomes are covered
    --     rather than only the latent one.
    --
    --     v_trial is mid-trial when the school sponsors them. Their trial clock is
    --     untouched by sponsorship — sponsor_stream_seat never writes
    --     trial_started_at or trial_expires_at — so withdrawal must hand them back
    --     the trial they still had, not lapse them out of it.
    perform pg_temp.become(v_admin);
    insert into public.stream_entitlement
        (account_id, status, source, trial_started_at, trial_expires_at, updated_at)
    values
        (v_trial, 'trial', 'trial', now() - interval '2 days', now() + interval '28 days', now());
    perform public.sponsor_stream_seat(v_seat6, v_trial);
    select e.status, e.pre_sponsorship_status into v_status, v_prestat
      from public.stream_entitlement e where e.account_id = v_trial;
    assert v_status = 'active', 'E3: sponsorship did not activate the mid-trial parent';
    assert v_prestat = 'trial', 'E3: the snapshot did not record the trial, got ' || v_prestat;
    perform public.withdraw_stream_sponsorship(v_seat6);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_trial;
    assert v_status = 'trial',
        'E3: an in-window trial was not restored, got ' || v_status;
    assert v_source = 'trial', 'E3: the restored trial has the wrong source, got ' || v_source;
    assert public._stream_entitlement_admits(v_trial),
        'E3: the delivery gate does not admit a restored in-window trial';

    --     v_stale started a trial that has since expired. The snapshot says
    --     'trial' but the clock says otherwise, so the honest restore is 'lapsed'
    --     — the sponsorship is undone, not improved on. Deriving from the snapshot
    --     alone would hand them a dead trial; deriving from the clock alone would
    --     be right here and WRONG for a row that was already lapsed with no trial
    --     ever started, which is why both are read.
    insert into public.stream_entitlement
        (account_id, status, source, trial_started_at, trial_expires_at, updated_at)
    values
        (v_stale, 'trial', 'trial', now() - interval '40 days', now() - interval '10 days', now());
    perform public.sponsor_stream_seat(v_seat7, v_stale);
    assert public._stream_entitlement_admits(v_stale),
        'E3: sponsorship did not admit the expired-trial parent';
    perform public.withdraw_stream_sponsorship(v_seat7);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_stale;
    assert v_status = 'lapsed',
        'E3: an expired trial was not restored to lapsed, got ' || v_status;
    assert not public._stream_entitlement_admits(v_stale),
        'E3: the gate admits a parent whose trial genuinely expired';

    -- F. Withdrawal leaves a self-paying account alone, and owes it NOTHING.
    perform public.withdraw_stream_sponsorship(v_seat2);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_payer;
    assert v_status = 'active' and v_source = 'own_subscription',
        'F: withdrawal lapsed an account that pays for itself';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_payer;
    assert v_n = 0, 'F: a self-paying account was told its sponsorship lapsed';

    -- F2. TWO ORGANISATIONS, ONE PARENT (founder decision D3). A family with
    --     children at two schools. Both schools sponsor v_sib, both hold their own
    --     assigned seat and both are billed. Withdrawing either one must leave the
    --     parent active for as long as the other's seat is still assigned, and the
    --     entitlement must end up pointing at the school that IS still paying —
    --     otherwise the column names a former sponsor and the next withdrawal
    --     reasons from a lie.
    perform pg_temp.become(v_other);
    v_org2 := public.create_organisation('Riverside School', 'billing@riverside.test');
    perform public.sync_organisation_subscription(v_org2, 'web-sponsor-002', 0, 2, 'org', null);
    --     The sibling joins Riverside too: D8 scopes the membership requirement to
    --     the organisation whose seat is being handed over, so being a Greenfield
    --     parent does not admit them to a Riverside seat.
    v_tok := public.create_organisation_invitation(
        v_org2, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_sib); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_other);
    --     Only ONE Riverside seat is ever taken, so a single ordered pick is
    --     unambiguous here in a way that repeated picks from Greenfield were not.
    select l.id into v_seat_b from public.licence l
      where l.organisation_id = v_org2 and l.product = 'streaming' and l.assignee_id is null
      order by l.id limit 1;

    perform pg_temp.become(v_admin);
    perform public.sponsor_stream_seat(v_seat_a, v_sib);
    select e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_sporg = v_org, 'F2: the first sponsorship did not name Greenfield';
    assert v_prestat = 'none', 'F2: the first sponsorship snapshot is wrong, got ' || v_prestat;

    perform pg_temp.become(v_other);
    perform public.sponsor_stream_seat(v_seat_b, v_sib);
    select e.status, e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_status, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_status = 'active', 'F2: the second sponsorship disturbed the entitlement';
    assert v_sporg = v_org2, 'F2: the second sponsorship did not take the pointer';
    assert v_prestat = 'none',
        'F2: the second sponsorship overwrote the snapshot with its own state, got ' || v_prestat;
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat_a;
    assert v_assg = v_sib, 'F2: the second sponsorship stole the first school''s seat';
    assert exists (select 1 from public.audit_log a
                    where a.action = 'organisation.sponsorship_displaced_prior'
                      and a.target_id = v_org2),
        'F2: displacing a prior sponsor was not recorded';

    --     Riverside withdraws first. Greenfield's seat is still assigned, so the
    --     parent stays active and the pointer moves BACK to Greenfield. Nothing
    --     lapsed, so nothing is owed.
    perform public.withdraw_stream_sponsorship(v_seat_b);
    select e.status, e.source, e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_status, v_source, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_status = 'active',
        'F2: the first withdrawal lapsed a parent the other school is still paying for';
    assert v_source = 'school_sponsored', 'F2: the first withdrawal changed the source';
    assert v_sporg = v_org,
        'F2: the entitlement still names the school that stopped paying';
    assert v_prestat = 'none', 'F2: the first withdrawal cleared the snapshot too early';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_sib;
    assert v_n = 0, 'F2: a parent who never lost access was told their sponsorship ended';

    --     Greenfield withdraws second. Nothing funds them now, so the restore
    --     fires and the notice is finally owed.
    perform pg_temp.become(v_admin);
    perform public.withdraw_stream_sponsorship(v_seat_a);
    select e.status, e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_status, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_sib;
    assert v_status = 'none',
        'F2: the last withdrawal did not restore the pre-sponsorship state, got ' || v_status;
    assert v_sporg is null, 'F2: the last withdrawal left a sponsoring organisation';
    assert v_prestat is null, 'F2: the last withdrawal did not clear the snapshot';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_sib and d.state = 'pending';
    assert v_n = 1, 'F2: expected exactly one owed notice after the last withdrawal, got ' || v_n;

    -- H. SEAT RETURN via revoke_licence. Re-sponsor onto a fresh seat, then
    --    revoke it as a plain seat operation. The entitlement must follow.
    --    revoke_licence is deliberately NOT given the streaming refusal that
    --    assign_licence and transfer_licence get in cases I and J: FREEING a seat
    --    is not HANDING ONE OUT, and freeing one is exactly what has to keep
    --    working for the entitlement to be able to follow it.
    perform public.sponsor_stream_seat(v_seat3, v_par);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'H: re-sponsorship did not reactivate the parent';

    perform public.revoke_licence(v_seat3);
    select e.status, e.source, e.sponsoring_organisation_id
      into v_status, v_source, v_sporg
      from public.stream_entitlement e where e.account_id = v_par;
    --    The seat-return assertion is that the SPONSORSHIP ended, not that the
    --    parent landed on any particular tier — which tier is D2's business and
    --    is asserted in E and E3. v_par never started a trial, so the restore puts
    --    them back on the latent arm.
    assert v_source is distinct from 'school_sponsored',
        'H: revoke_licence left the previous assignee sponsored';
    assert v_sporg is null, 'H: revoke_licence left the sponsoring organisation set';
    assert v_status = 'none',
        'H: revoke_licence did not restore the pre-sponsorship state, got ' || v_status;
    -- One live notice per (account, organisation): the re-arm updates, never duplicates.
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_n = 1, 'H: the owed notice duplicated instead of re-arming, count = ' || v_n;
    select d.licence_id into v_licref from public.account_notice_delivery d
     where d.target_account_id = v_par and d.state = 'pending';
    assert v_licref = v_seat3, 'H: the re-armed notice still names the old seat';

    -- I. transfer_licence. A GENERIC seat path must not be able to hand out an
    --    organisation STREAMING seat, because it writes licence.assignee_id and
    --    nothing else: no entitlement is created, so the school pays for a seat
    --    that funds nothing, the seat counts towards D4's assigned-seat pre-flight
    --    so the school can no longer cancel it, and _release_sponsored_receive's
    --    survivor probe counts it as a live funder. Nothing anywhere reconciles
    --    "assigned streaming seat with no entitlement" — _stream_entitlement_admits
    --    reads status alone and no read RPC joins the two. sponsor_stream_seat is
    --    the only path that may assign one, and it writes both halves together.
    perform public.sponsor_stream_seat(v_seat4, v_par);
    v_raised := false;
    begin
        perform public.transfer_licence(v_seat4, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: transfer_licence handed out an organisation streaming seat';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat4;
    assert v_assg = v_par, 'I: the refused transfer still moved the streaming seat';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'I: the refused transfer disturbed the sponsorship, got ' || v_status;

    --    A PHOTOGRAPHER seat still transfers — the guard must not break what it is
    --    meant to allow — and doing so does NOT lapse the receive entitlement that
    --    v_seat4 is funding, because the helper reads the moved seat's own product.
    perform public.assign_licence(v_photo3, v_par);
    perform public.transfer_licence(v_photo3, v_other);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo3;
    assert v_assg = v_other, 'I: transfer_licence did not re-point a photographer seat';
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active',
        'I: transferring a photographer seat lapsed an entitlement a streaming seat funds';

    --    STRUCTURAL, for the same reason as case L: with the refusal in place no
    --    reachable input lets transfer_licence re-point a seat the helper acts on,
    --    so the release call is defence in depth and is asserted against the
    --    shipped definition rather than by weakening the guard to test it.
    assert pg_get_functiondef(to_regprocedure('public.transfer_licence(uuid, uuid)'))
             like '%_release_sponsored_receive%',
        'I: transfer_licence does not route through the shared release helper';

    --    Put v_seat4 back so the inventory is clean for the cases below.
    perform public.withdraw_stream_sponsorship(v_seat4);

    -- J. assign_licence, the same three halves. It has the same shape as
    --    transfer_licence and therefore the same hole, and it is additionally the
    --    path an admin would most naturally reach for when seating a parent.
    perform public.sponsor_stream_seat(v_seat5, v_par);
    v_raised := false;
    begin
        perform public.assign_licence(v_seat5, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: assign_licence handed out an organisation streaming seat';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat5;
    assert v_assg = v_par, 'J: the refused assignment still moved the streaming seat';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'J: the refused assignment disturbed the sponsorship, got ' || v_status;

    perform public.assign_licence(v_photo4, v_other);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo4;
    assert v_assg = v_other, 'J: assign_licence did not assign a photographer seat';
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active',
        'J: assigning a photographer seat lapsed an entitlement a streaming seat funds';

    assert pg_get_functiondef(to_regprocedure('public.assign_licence(uuid, uuid)'))
             like '%_release_sponsored_receive%',
        'J: assign_licence does not route through the shared release helper';

    --    Free v_seat5 and v_par's entitlement again, so case K and case L start from
    --    the same place the original file left them.
    perform public.withdraw_stream_sponsorship(v_seat5);
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'none' and v_source is null,
        'J: withdrawing the last seat did not restore the parent, got ' || v_status;

    -- K. propose_capture is the seat re-point path that looks least like one, and
    --    its first fix is a hard refusal, the same one cases I and J assert for
    --    transfer_licence and assign_licence. v_par is a member of v_click from
    --    case G, and v_admin owns every org seat through is_licence_owner's
    --    organisation arm, so today this call silently hands a receive-only R49
    --    seat over as the licence half of a photographer offer. It must raise, and
    --    leave the seat alone. v_seat3 is unassigned: case H revoked it and
    --    nothing since has touched it.
    perform pg_temp.become(v_admin);
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat3;
    assert v_assg is null, 'K: precondition — v_seat3 should be unassigned after case H';
    v_raised := false;
    begin
        perform public.propose_capture(v_click, v_par, v_seat3);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'K: propose_capture offered a streaming seat as a capture licence';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat3;
    assert v_assg is null, 'K: the refused offer still assigned the streaming seat';

    -- L. The second fix. Two halves, and the note matters.
    --
    --    BEHAVIOURAL half: a PHOTOGRAPHER seat is still offerable (the guard must
    --    not break what it is meant to allow), re-pointing it works, and doing so
    --    does NOT lapse a sponsored receive entitlement that a DIFFERENT seat is
    --    funding. That last assertion is the live consequence of routing through
    --    the helper, which reads the seat's own product before it touches
    --    anything.
    --
    --    STRUCTURAL half: with fix 1 in place a streaming seat can never reach
    --    the update inside propose_capture, so there is no reachable input for
    --    which the release call changes an entitlement. It is defence in depth —
    --    against a third product, against a loosened guard, and against the
    --    ADR-0050 accident of a later rebuild dropping the line. A behavioural
    --    assertion would require deliberately weakening fix 1, which is testing a
    --    bug. So the call is asserted against the SHIPPED definition instead.
    --    That is honest, and it still fails in the red phase.
    --
    --    v_seat is unassigned: case E withdrew it. Re-sponsor v_par on it, so the
    --    parent's live entitlement is funded by a STREAMING seat while the
    --    PHOTOGRAPHER seat moves underneath them.
    perform public.sponsor_stream_seat(v_seat, v_par);
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'L: re-sponsorship did not reactivate the parent';

    -- v_photo is still unassigned: case C only tried to SPONSOR from it, and that
    -- raised. (v_photo3 and v_photo4 went to v_other in cases I and J; v_photo2 is
    -- held back for cases N and O.)
    perform public.propose_capture(v_click, v_par, v_photo);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo;
    assert v_assg = v_par, 'L: propose_capture did not assign the photographer seat';
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active', 'L: assigning a photographer seat lapsed a streaming sponsorship';

    -- Re-point it to somebody else. v_other joins the same Click on the reusable
    -- invite from case G. The OLD assignee's sponsorship is funded by v_seat, a
    -- different seat, and must survive.
    perform pg_temp.become(v_other);
    perform public.join_click(v_ctok);
    perform pg_temp.become(v_admin);
    perform public.propose_capture(v_click, v_other, v_photo);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo;
    assert v_assg = v_other, 'L: propose_capture did not re-point the photographer seat';
    select e.status into v_status from public.stream_entitlement e where e.account_id = v_par;
    assert v_status = 'active',
        'L: re-pointing a photographer seat lapsed an entitlement a different seat funds';

    assert pg_get_functiondef(to_regprocedure('public.propose_capture(uuid, uuid, uuid)'))
             like '%_release_sponsored_receive%',
        'L: propose_capture does not route through the shared release helper';

    -- N. SEAT RETURN via remove_organisation_member (founder decision D1). This is
    --    the case the design document asserted as a fact and the plan used to
    --    decline to implement. v_staff joins the organisation, is given BOTH a
    --    photographer seat and a sponsored streaming seat, and is then removed.
    --    Both seats must come back, and the sponsorship on the streaming one must
    --    be released — otherwise the school keeps paying for somebody it removed
    --    while that person keeps receiving every photo, and the removed staffer's
    --    publishes keep debiting the school's Flow pool.
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_staff);
    perform public.accept_organisation_invitation(v_tok);

    perform pg_temp.become(v_admin);
    perform public.assign_licence(v_photo2, v_staff);
    perform public.sponsor_stream_seat(v_seat8, v_staff);
    select e.status, e.sponsoring_organisation_id into v_status, v_sporg
      from public.stream_entitlement e where e.account_id = v_staff;
    assert v_status = 'active' and v_sporg = v_org,
        'N: precondition — the staffer should be sponsored before removal';

    perform public.remove_organisation_member(v_org, v_staff);

    select l.assignee_id into v_assg from public.licence l where l.id = v_seat8;
    assert v_assg is null, 'N: removal did not return the STREAMING seat to the pool';
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo2;
    assert v_assg is null, 'N: removal did not return the PHOTOGRAPHER seat to the pool';

    select e.status, e.source, e.sponsoring_organisation_id, e.pre_sponsorship_status
      into v_status, v_source, v_sporg, v_prestat
      from public.stream_entitlement e where e.account_id = v_staff;
    assert v_source is distinct from 'school_sponsored',
        'N: removal freed the seat but left the sponsorship riding on it';
    assert v_sporg is null, 'N: removal left the sponsoring organisation set';
    assert v_status = 'none',
        'N: removal did not restore the pre-sponsorship state, got ' || v_status;
    assert v_prestat is null, 'N: removal did not clear the pre-sponsorship snapshot';
    select count(*) into v_n from public.account_notice_delivery d
     where d.target_account_id = v_staff and d.state = 'pending';
    assert v_n = 1, 'N: removal owed ' || v_n || ' notices, expected exactly one';

    --    And the photographer seat really is free: the removed staffer no longer
    --    resolves onto the organisation's Flow pool, so their publishes would go
    --    back to their own allowance rather than the school's.
    assert public._flow_pool_for_publisher(v_staff) is null,
        'N: a removed staffer still draws on the organisation Flow pool';

    -- O. AN ACTIVE ORGANISATION MEMBERSHIP IS A PRECONDITION FOR A SEAT (founder
    --    decision D8). Case N freed both of the staffer's seats. D8 is what turns
    --    that one-shot sweep into an invariant the schema holds: until an
    --    administrator reinstates them BY NAME, the removed account cannot be
    --    sponsored and cannot be handed an organisation seat at all. Without this
    --    guard the very next call could put the same seat straight back onto the
    --    same removed person, with no error, and the school would be paying for
    --    somebody it had removed again by the end of the afternoon.
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_seat8, v_staff);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'O: a removed member was re-sponsored without being reinstated';
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat8;
    assert v_assg is null, 'O: the refused sponsorship still assigned the seat';
    select e.source into v_source from public.stream_entitlement e where e.account_id = v_staff;
    assert v_source is distinct from 'school_sponsored',
        'O: the refused sponsorship still wrote the entitlement';

    v_raised := false;
    begin
        perform public.assign_licence(v_photo2, v_staff);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'O: a removed member was handed an organisation photographer seat';
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo2;
    assert v_assg is null, 'O: the refused assignment still moved the photographer seat';

    --    Reinstatement is the named admin act that admits them again, and only
    --    then do both seats become grantable.
    perform public.reinstate_organisation_member(v_org, v_staff);
    perform public.sponsor_stream_seat(v_seat8, v_staff);
    select l.assignee_id into v_assg from public.licence l where l.id = v_seat8;
    assert v_assg = v_staff, 'O: a reinstated member could not be re-seated';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_staff;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'O: re-sponsoring a reinstated member did not light the entitlement, got ' || v_status;
    perform public.assign_licence(v_photo2, v_staff);
    select l.assignee_id into v_assg from public.licence l where l.id = v_photo2;
    assert v_assg = v_staff, 'O: a reinstated member could not be handed a photographer seat';

    --    AND THE PERSONAL ARM OF assign_licence IS UNTOUCHED. A personally-owned
    --    seat has organisation_id null, so the membership guard cannot fire and the
    --    behaviour is exactly what it is today. create_account mints one
    --    free_personal seat per account, which is the seat used here.
    select l.id into v_pers from public.licence l
      where l.owner_id = v_other and l.organisation_id is null
      order by l.created_at, l.id limit 1;
    assert v_pers is not null, 'O: precondition — v_other has no personal seat to assign';
    perform pg_temp.become(v_other);
    perform public.assign_licence(v_pers, v_par);
    select l.assignee_id into v_assg from public.licence l where l.id = v_pers;
    assert v_assg = v_par,
        'O: the membership guard broke the personal (non-organisation) arm of assign_licence';
    perform pg_temp.become(v_admin);

    -- Q. A SUSPENDED ORGANISATION IS REFUSED BY EVERY GATED FUNCTION (founder
    --    decision D7). Case E of 0104 asserts the predicate itself. This is the
    --    other half of the claim the deferral rests on — that ONE line in
    --    is_organisation_admin removes the whole write surface, so slice 1 needs no
    --    suspend_organisation RPC and no sweep — and it can only be asserted here,
    --    where every gated function exists. There is no RPC that suspends an
    --    organisation, so the column is stamped directly; that is the same device
    --    case E uses, and it writes exactly the column the predicate reads.
    --
    --    The token is minted BEFORE the suspension on purpose. The accept path does
    --    not go through is_organisation_admin — an invitee is not an admin — so it
    --    carries its OWN state guard, and a live token in an outsider's hands is the
    --    one way new membership could still reach a suspended school. v_out is a
    --    member of nothing, so nothing but that guard can refuse them.
    v_tok := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);

    update public.organisation set state = 'suspended' where id = v_org;

    --    Every write refuses. Each call is one that would otherwise SUCCEED: the
    --    seat is unassigned and v_par is an active member, v_photo2 is a
    --    photographer seat held by a reinstated member, v_seat8 is genuinely
    --    sponsored, and the reconcile asks for exactly the counts it already has.
    --    So the only thing refusing any of them is the organisation's state.
    v_raised := false;
    begin
        perform public.sponsor_stream_seat(v_seat9, v_par);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still sponsored a parent';

    v_raised := false;
    begin
        perform public.assign_licence(v_photo2, v_par);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still handed out a seat';

    v_raised := false;
    begin
        perform public.withdraw_stream_sponsorship(v_seat8);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still withdrew a sponsorship';

    v_raised := false;
    begin
        perform public.create_organisation_invitation(
            v_org, 'member'::public.organisation_role, now() + interval '1 day', 1);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still minted an invitation';

    v_raised := false;
    begin
        perform public.sync_organisation_subscription(
            v_org, 'web-sponsor-001', 4, 12, 'org', null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a suspended organisation still reconciled its subscription';

    --    And no new member can walk in on a token minted while it was still active.
    perform pg_temp.become(v_out);
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_tok);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'Q: a token minted before suspension still admitted a new member';
    assert not exists (select 1 from public.organisation_membership m
                        where m.organisation_id = v_org and m.account_id = v_out),
        'Q: the refused accept still wrote a membership row';

    --    The admin READS go quiet rather than raising — they are gated inside their
    --    own queries, which is what design section 4.5 claims for all four.
    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_seats(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its seat inventory, got ' || v_n;
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its roster, got ' || v_n;
    select count(*) into v_n from public.list_organisation_invitations(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its invitations, got ' || v_n;
    select count(*) into v_n from public.get_organisation_flow_pool(v_org);
    assert v_n = 0, 'Q: a suspended organisation still returned its Flow gauge, got ' || v_n;

    --    Restore, and check the surface came back with it — nothing above was a
    --    one-way door, and the later cases need an active organisation.
    update public.organisation set state = 'active' where id = v_org;
    assert public.is_organisation_admin(v_org),
        'Q: reactivating the organisation did not restore its admin';
    select count(*) into v_n from public.list_organisation_seats(v_org);
    assert v_n = 16, 'Q: reactivating did not restore the seat inventory, got ' || v_n;

    -- M. The outbox is deny-all and its enqueue helper is granted to nobody.
    assert not has_table_privilege('authenticated', 'public.account_notice_delivery', 'SELECT'),
        'M: authenticated can select account_notice_delivery directly';
    assert not has_function_privilege('authenticated',
             'public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid)', 'EXECUTE'),
        'M: authenticated can call _enqueue_account_notice';
    assert not has_function_privilege('authenticated',
             'public._release_sponsored_receive(uuid, uuid)', 'EXECUTE'),
        'M: authenticated can call _release_sponsored_receive';

    -- P. STRUCTURAL: the row locks are in the shipped definitions, in the order the
    --    plan's lock hierarchy names — ORGANISATION, then LICENCE, then
    --    STREAM_ENTITLEMENT. A single transaction has one session, so write skew is
    --    not expressible behaviourally here; asserting the shipped text is the
    --    honest alternative and it is red until the locks are written. This is the
    --    same device 0105 case P uses for the governance trio.
    --
    --    Every function below reads a column and then writes it, and each one is a
    --    concrete failure without its lock: two admins sponsoring different parents
    --    from the same free seat both clearing the "already assigned" guard, and
    --    two concurrent withdrawals each seeing the other's seat and both
    --    re-pointing, leaving an active school_sponsored entitlement funded by
    --    nothing.
    --
    --    EACH PATTERN IS DERIVED FROM THE PLAN'S LOCK-HIERARCHY TABLE: one
    --    'for update' for every level the function takes IN ITS OWN BODY, and the
    --    message names those levels. A single-'for update' pattern on a two-lock
    --    function is not a weaker check, it is a WRONG one — it passes with either
    --    lock deleted. That is precisely how sponsor_stream_seat, the only
    --    cross-account entitlement write in the slice, came to hold two locks under
    --    an assertion that required one.
    assert pg_get_functiondef(to_regprocedure('public._release_sponsored_receive(uuid, uuid)'))
             like '%for update%',
        'P: _release_sponsored_receive does not lock the STREAM_ENTITLEMENT row before its survivor probe';
    --    sponsor_stream_seat takes all three levels: the ORGANISATION row (D8 reads
    --    organisation_membership and then writes a seat and an entitlement, and the
    --    removal sweep that changes that answer serialises on the organisation), the
    --    LICENCE row (the "already assigned to another account" refusal), and the
    --    STREAM_ENTITLEMENT row (the precedence read and write). The triple is what
    --    stops any one of them being deleted silently.
    assert pg_get_functiondef(to_regprocedure('public.sponsor_stream_seat(uuid, uuid)'))
             like '%for update%for update%for update%',
        'P: sponsor_stream_seat does not lock ORGANISATION, then LICENCE, then STREAM_ENTITLEMENT';
    assert pg_get_functiondef(to_regprocedure('public.withdraw_stream_sponsorship(uuid)'))
             like '%for update%',
        'P: withdraw_stream_sponsorship reads licence.assignee_id without locking the LICENCE row';
    assert pg_get_functiondef(to_regprocedure('public.revoke_licence(uuid)'))
             like '%for update%',
        'P: revoke_licence reads licence.assignee_id without locking the LICENCE row';
    assert pg_get_functiondef(to_regprocedure('public.transfer_licence(uuid, uuid)'))
             like '%for update%',
        'P: transfer_licence reads licence.assignee_id without locking the LICENCE row';
    --    assign_licence takes two: the ORGANISATION row for its D8 membership guard
    --    — the organisation arm only, which is why the doubled pattern and not the
    --    triple — and then the LICENCE row. Its entitlement lock is the helper's.
    assert pg_get_functiondef(to_regprocedure('public.assign_licence(uuid, uuid)'))
             like '%for update%for update%',
        'P: assign_licence does not lock ORGANISATION for its D8 guard and then the LICENCE row';
    assert pg_get_functiondef(to_regprocedure('public.propose_capture(uuid, uuid, uuid)'))
             like '%for update%',
        'P: propose_capture reads the offered licence without locking the LICENCE row';
    --    remove_organisation_member needs BOTH — the ORGANISATION row for the
    --    last-admin count it inherited from Task 2, and then the LICENCE rows its D1
    --    sweep is about to unassign. The doubled pattern is what distinguishes
    --    "still has the Task 2 lock" from "has the sweep lock too".
    assert pg_get_functiondef(to_regprocedure('public.remove_organisation_member(uuid, uuid)'))
             like '%for update%for update%',
        'P: remove_organisation_member does not lock the ORGANISATION row and then the LICENCE rows its sweep unassigns';

    raise notice '0108 organisation sponsored receive: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0108_organisation_sponsored_receive.test.sql
```
Expected: FAIL with `ERROR:  B: sponsor_stream_seat is missing; case B would pass vacuously`, followed by a `CONTEXT:  PL/pgSQL function inline_code_block line N at ASSERT` line, and a non-zero exit. That guard exists precisely so the red phase cannot be satisfied by case B's exception handler swallowing a missing-function error.

Note the exact shape of that message, because it is the one Expected string in this plan that matches assertion text rather than a relation or function name. `plpgsql`'s `ASSERT` calls `errmsg_internal("%s", message)` when a message is supplied, so the message **replaces** the default primary error text — there is no `assertion failed` prefix in front of it. The bare `ERROR: assertion failed` appears only for an assert with no message, and every assert in all six of this plan's test files supplies one.

**Two direct writes to `public.stream_entitlement` in case E3, and they are unavoidable.** There is no RPC that can put an account into a mid-trial or an expired-trial state: the trial clock is started only by the latent-trial bootstrap inside `fetch_stream_blob_ciphertext`, which would require a whole publish-and-deliver pipeline to reach, and it can only ever produce a trial that starts *now*. Seeding the two rows directly is the only way to exercise the second and third of D2's three restore paths, and those two paths are precisely where a hard-coded `lapsed` and a clock-only derivation give different answers. Everything else in the file goes through an RPC.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0108_organisation_sponsored_receive.sql`:

```sql
-- 0108_organisation_sponsored_receive.sql
--
-- ADR-0055 — an organisation may fund a parent's Streaming licence.
--
-- The stream_entitlement_source enum ALREADY carries 'school_sponsored' (added
-- in 0042) and the table already has sponsoring_click_id. Sponsorship is
-- organisation-level, not Click-level, so this adds the organisation column and
-- leaves sponsoring_click_id unused. No new enum value.

alter table public.stream_entitlement
    add column if not exists sponsoring_organisation_id uuid
        references public.organisation (id) on delete set null;

-- THE PRE-SPONSORSHIP SNAPSHOT (founder decision D2, 2026-07-28).
--
-- Withdrawing a sponsorship must put the parent back where they were, not below
-- it. 'lapsed' is strictly BELOW an untouched parent: _stream_entitlement_admits
-- admits an account with NO ROW at all and admits status='none' with a null
-- trial_started_at, but denies 'lapsed'; and the latent-trial bootstrap in
-- fetch_stream_blob_ciphertext sits BEHIND that predicate's raise and its UPDATE
-- requires status='none', so a lapsed row reaches neither branch. The only thing
-- in the schema that writes status='none' is _release_sponsored_receive's latent
-- arm, and it fires only for a school_sponsored row whose snapshot was 'none' or
-- 'trial' — a 'lapsed' snapshot restores to 'lapsed' — and nothing deletes from
-- this table. So a parent dropped to 'lapsed' by a school's administrative act
-- could only recover by paying. These two columns are what make the restore
-- possible.
--
-- WRITTEN ON THE TRANSITION INTO SPONSORSHIP ONLY, and cleared on release. A
-- second sponsor, or a re-sponsor of an already-sponsored account, PRESERVES the
-- existing snapshot rather than overwriting it with ('active','school_sponsored')
-- — which would be self-referential and would restore the parent into the very
-- state being unwound. That is what makes the pair survive any number of
-- sponsor/withdraw cycles and any number of simultaneous sponsors.
--
-- pre_sponsorship_status is NOT NULL exactly when a snapshot is held, because
-- stream_entitlement.status is NOT NULL. pre_sponsorship_source may legitimately
-- be null (a latent-trial row has no source), so it cannot carry that signal
-- itself. An account with NO ROW before sponsorship snapshots as ('none', null),
-- which is precisely the latent-trial state the insert would otherwise have
-- destroyed.
alter table public.stream_entitlement
    add column if not exists pre_sponsorship_status public.stream_entitlement_status,
    add column if not exists pre_sponsorship_source public.stream_entitlement_source;

create index if not exists stream_entitlement_sponsoring_org_idx
    on public.stream_entitlement (sponsoring_organisation_id);

comment on column public.stream_entitlement.sponsoring_organisation_id is
    'ADR-0055 — an organisation currently funding this receive entitlement when source = school_sponsored. A POINTER TO ONE LIVE FUNDER, not the authoritative set: two organisations may sponsor the same parent (siblings at different schools), and the authoritative set is the assigned streaming seats. _release_sponsored_receive re-points this at a surviving seat''s organisation when one exists. Account-scoped by decision: the licence covers the parent''s whole myClick, not only the sponsor''s photos.';
comment on column public.stream_entitlement.pre_sponsorship_status is
    'ADR-0055 — the status this row held immediately before organisation sponsorship first overwrote it. NULL when no sponsorship snapshot is held. Written on the transition INTO sponsorship only and cleared on release, so it survives repeated sponsor/withdraw cycles and simultaneous sponsors.';
comment on column public.stream_entitlement.pre_sponsorship_source is
    'ADR-0055 — the source held alongside pre_sponsorship_status. May legitimately be NULL (a latent-trial row has no source); pre_sponsorship_status is what signals that a snapshot exists.';

-- ---------------------------------------------------------------------------
-- account_notice_delivery — the owed-notice outbox.
--
-- Founder decision, 2026-07-27: a sponsorship lapse is SILENT in-app (no
-- interactive prompt) but the parent must still be TOLD, by email, what happened
-- and who did it. Slice 1 has no email provider, so slice 1 records the owed row
-- and slice 2's delivery drains it. No SMTP is invented here, and the
-- requirement is not dropped.
--
-- Faithful copy of the existing outbox idiom (approval_notification_delivery,
-- 0063; stream_notification_delivery, 0065): the same seven lifecycle columns,
-- the same four states, the same three indexes, the same on-conflict re-arm.
-- Three deliberate differences:
--   1. ACCOUNT-KEYED, not device-keyed. Both existing outboxes have
--      push_token_id NOT NULL, so an account with no registered device gets ZERO
--      owed rows. The parent whose sponsorship lapsed is exactly the person who
--      may have no device — which is why the channel is email.
--   2. A channel column, checked at exactly ('email'). Widening it later is a
--      one-line constraint swap; claiming channels we cannot send is dishonest.
--   3. NO email address, ever. auth.users is the only holder of an address
--      (0072 / 0081); the address is resolved at claim time, which is slice 2.
--
-- All four states ship now so slice 2 adds no ALTER. claim_* / mark_* and the
-- edge function are deliberately absent: they are the surface that must read
-- auth.users.email, and that is a posture decision outside slice 1's scope.
-- ---------------------------------------------------------------------------
create table if not exists public.account_notice_delivery (
    id                uuid primary key default gen_random_uuid(),
    target_account_id uuid not null references public.account (id) on delete cascade,
    channel           text not null default 'email',
    kind              text not null,
    organisation_id   uuid references public.organisation (id) on delete cascade,
    licence_id        uuid references public.licence (id) on delete set null,
    -- Who did it. The founder decision requires the notice to say so.
    actor_account_id  uuid references public.account (id) on delete set null,
    occurred_at       timestamptz not null default now(),
    state             text not null default 'pending',
    attempt_count     integer not null default 0,
    available_at      timestamptz not null default now(),
    locked_at         timestamptz,
    sent_at           timestamptz,
    last_error        text,
    created_at        timestamptz not null default now(),
    updated_at        timestamptz not null default now(),
    constraint account_notice_delivery_channel_check check (channel in ('email')),
    constraint account_notice_delivery_kind_check    check (kind in ('sponsorship-withdrawn')),
    constraint account_notice_delivery_state_check
        check (state in ('pending', 'sending', 'sent', 'failed'))
);

alter table public.account_notice_delivery enable row level security;
revoke all on public.account_notice_delivery from anon, authenticated;

create index if not exists account_notice_delivery_pending_idx
    on public.account_notice_delivery (state, available_at, created_at)
    where state = 'pending';

create index if not exists account_notice_delivery_target_idx
    on public.account_notice_delivery (target_account_id);

-- One live notice per account per channel per kind per organisation; sent and
-- failed history is retained. The coalesce is the 0063 idiom and is load-bearing:
-- organisation_id is nullable, and under Postgres' default NULLS DISTINCT two
-- NULL rows would not conflict, so the ON CONFLICT re-arm would silently stop
-- firing and every lapse would write another row.
create unique index if not exists account_notice_delivery_live_unique
    on public.account_notice_delivery (
        target_account_id,
        channel,
        kind,
        coalesce(organisation_id, '00000000-0000-0000-0000-000000000000'::uuid)
    )
    where state in ('pending', 'sending');

comment on table public.account_notice_delivery is
    'ADR-0055 — durable owed-notice outbox for account-addressed notices that are not push. Written in slice 1, drained by slice 2''s email delivery. Account-keyed (not device-keyed) and holds NO email address: auth.users is the only holder and the address is resolved at claim time. Deny-all: RLS on, no policies, no grants.';
```

- [ ] **Step 4: Write _enqueue_account_notice**

Create `supabase/schema/functions/_enqueue_account_notice.sql`:

```sql
-- public._enqueue_account_notice
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _enqueue_account_notice(account, kind, channel, organisation, licence, actor)
--   -> rows written
--
-- Records that a notice is OWED to an account. Slice 2's delivery drains it.
-- Body copied from _enqueue_approval_notification_for_account: the same
-- allow-list validation, the same ON CONFLICT re-arm against the live-unique
-- key, the same row_count return.
--
-- RE-ARM, NOT DUPLICATE. A parent whose sponsorship lapses, is re-sponsored and
-- lapses again gets ONE email describing the most recent lapse — so the update
-- refreshes occurred_at, the actor and the seat, and clears any prior error.
-- Because the unique index is partial on ('pending','sending'), sent and failed
-- history is retained and never blocks a genuinely new later notice.
--
-- NEVER STORES AN ADDRESS. The row keys on target_account_id; auth.users is the
-- only holder of an email address, and resolving it is the deferred claim RPC's
-- job (see 0072 / 0081 for the posture this preserves).
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._enqueue_account_notice(
    p_account_id       uuid,
    p_kind             text,
    p_channel          text default 'email',
    p_organisation_id  uuid default null,
    p_licence_id       uuid default null,
    p_actor_account_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer := 0;
begin
    if p_account_id is null then
        return 0;
    end if;
    if p_kind not in ('sponsorship-withdrawn') then
        raise exception '_enqueue_account_notice: unsupported kind %', p_kind;
    end if;
    if coalesce(p_channel, 'email') not in ('email') then
        raise exception '_enqueue_account_notice: unsupported channel %', p_channel;
    end if;

    insert into public.account_notice_delivery (
        target_account_id,
        channel,
        kind,
        organisation_id,
        licence_id,
        actor_account_id,
        occurred_at
    )
    values (
        p_account_id,
        coalesce(p_channel, 'email'),
        p_kind,
        p_organisation_id,
        p_licence_id,
        p_actor_account_id,
        now()
    )
    on conflict (target_account_id, channel, kind,
                 coalesce(organisation_id, '00000000-0000-0000-0000-000000000000'::uuid))
        where state in ('pending', 'sending')
    do update set
        occurred_at      = excluded.occurred_at,
        licence_id       = excluded.licence_id,
        actor_account_id = excluded.actor_account_id,
        available_at     = now(),
        updated_at       = now(),
        last_error       = null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

comment on function public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid) is
    'ADR-0055 — internal helper: records that a notice is OWED to an account, for slice 2''s email delivery to drain. Re-arms an existing live row rather than duplicating. Keys on target_account_id and NEVER stores an email address.';

revoke execute on function public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid) from public, anon, authenticated;
```

- [ ] **Step 5: Write _release_sponsored_receive**

Create `supabase/schema/functions/_release_sponsored_receive.sql`:

```sql
-- public._release_sponsored_receive
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _release_sponsored_receive(licence_id, previous_assignee) -> entitlements lapsed
--
-- THE ONE PLACE THE ENTITLEMENT FOLLOWS THE SEAT. Every path that frees or
-- re-points a seat calls this — SIX of them: withdraw_stream_sponsorship,
-- revoke_licence, transfer_licence, assign_licence, propose_capture and
-- remove_organisation_member, whose D1 sweep unassigns every organisation seat a
-- removed account held and calls this on each. Before it existed, none of them
-- touched stream_entitlement, there is no trigger on public.licence, and
-- _stream_entitlement_admits gates on status alone — so revoke-then-re-sponsor
-- let ONE billed seat back an unlimited number of live entitlements, and a
-- transfer left the old assignee entitled. sponsor_stream_seat is the SEVENTH
-- writer of licence.assignee_id and does not call this: it refuses a seat already
-- assigned to somebody else, so it never has a previous assignee to release.
-- Six callers, seven writers. The same two numbers are in the SQL COMMENT at the
-- foot of this file, in the lock note further down this header, and in the plan's
-- invariant table; if this block and any of those three disagree, the enumeration
-- a reviewer is meant to check against is the thing that has drifted.
--
-- READS THE PRODUCT ITSELF, and does nothing for a photographer seat. A staffer
-- may hold BOTH a photographer seat and a sponsored streaming seat; releasing
-- the photographer seat must not lapse a receive entitlement that a different
-- seat is funding.
--
-- ANY SURVIVING SEAT KEEPS THEM ALIVE, FROM ANY ORGANISATION (founder decision
-- D3, 2026-07-28). Two organisations sponsoring one parent is ordinary — siblings
-- at different schools — and stream_entitlement is one row per account, so that
-- single row can only name one sponsor at a time. Scoping this guard to the
-- releasing organisation was wrong twice over: school B withdrawing lapsed a
-- parent school A was still being billed for, and school A withdrawing first left
-- a stale pointer at an organisation that no longer funded anything. The check
-- below ignores organisation entirely and asks the only question that matters —
-- is ANY streaming seat still assigned to this account? If one is, the entitlement
-- stays active and sponsoring_organisation_id is RE-POINTED at that seat's
-- organisation, so the column never names a former sponsor. The set of funders is
-- the set of assigned streaming seats; this column is a pointer into it, and this
-- function is what keeps the pointer honest.
--
-- IT RESTORES; IT DOES NOT ASSERT 'lapsed' (founder decision D2, 2026-07-28).
-- 'lapsed' is strictly BELOW where an untouched parent sits, and there is no path
-- back up from it: _stream_entitlement_admits admits a no-row account and admits
-- status='none' with a null trial_started_at but DENIES 'lapsed'; the latent-trial
-- bootstrap in fetch_stream_blob_ciphertext sits behind that raise and its UPDATE
-- requires status='none'; and the only thing that writes status='none' is this
-- function's own latent arm below, which fires only for a school_sponsored row
-- whose snapshot was 'none' or 'trial' — a 'lapsed' snapshot restores to
-- 'lapsed', so it is no way back up either — and nothing deletes from the
-- table. Dropping a parent to 'lapsed' would have permanently burnt the
-- free trial they held before the school ever touched them, recoverable only by
-- paying. So the restore reads the snapshot taken when sponsorship was granted and
-- combines it with the LIVE trial clock, because time passes during a sponsorship:
--
--   snapshot none/trial + no trial ever started -> 'none'   (latent arm again)
--   snapshot none/trial + trial still in window -> 'trial'
--   snapshot none/trial + trial has expired     -> 'lapsed'
--   snapshot 'active'   (own or family funded)  -> 'active'
--   snapshot 'lapsed', or no snapshot at all    -> 'lapsed'
--
-- The snapshot is what stops the last two rows collapsing into the first three. A
-- row that was ALREADY lapsed before sponsorship — a subscription that ended
-- without a trial ever starting — has a null trial_started_at, so deriving from
-- the clock alone would restore it to 'none' and hand it a free trial it never
-- had. Restoring is meant to undo the sponsorship, not to improve on it.
--
-- The 'no snapshot at all' branch is unreachable in a database this slice built:
-- sponsorship did not exist before it, so every school_sponsored row carries one.
-- It is DEFINED rather than left to chance because the alternative is an
-- unhandled NULL silently deciding a billing outcome.
--
-- THE NOTICE IS GATED ON AN ACTUAL RELEASE. row_count > 0 is the test. A
-- self-paying parent matches zero rows — their access never changed, and telling
-- them their sponsorship lapsed would be a support ticket we manufactured. A
-- parent still funded by another organisation's seat returns above without
-- reaching the update, for the same reason.
--
-- IT LOCKS THE ENTITLEMENT ROW FIRST, AND THAT IS LOAD-BEARING, NOT TIDY. The D3
-- survivor probe below reads OTHER licence rows and then writes THIS entitlement
-- row — rows read are not rows written, which is textbook write skew, and under
-- READ COMMITTED nothing at the storage layer detects it. Concretely: a parent
-- funded by seat A (school A) and seat B (school B); both schools withdraw at
-- once; each transaction's probe sees the other's seat still assigned, each
-- re-points to the other school, both commit, and the parent is left status
-- 'active', source 'school_sponsored', with ZERO assigned seats funding them, the
-- pre-sponsorship snapshot still populated so a later genuine release restores
-- from stale data, and no owed notice because both callers took the early return.
-- That is the exact inverse of the failure D3 exists to prevent.
--
-- The fix is one statement: take the row lock on the entitlement BEFORE the probe.
-- Every release path for one account writes that single row, so they all serialise
-- on it. The blocked caller resumes after the winner commits and its survivor
-- SELECT — a new statement, therefore a new snapshot under READ COMMITTED —
-- correctly sees the other seat already unassigned, so exactly one of the two
-- performs the restore and exactly one notice is enqueued. It is STREAM_ENTITLEMENT,
-- the LAST level of the lock hierarchy, and every caller already holds the seat's
-- LICENCE lock before calling, so the order is never inverted. A seventh caller
-- added later must take the licence lock first; that is the one rule a reviewer has
-- to enforce by reading, because nothing here can check it.
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._release_sponsored_receive(
    p_licence_id        uuid,
    p_previous_assignee uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org        uuid;
    v_product    public.licence_product;
    v_survivor   uuid;
    v_lapsed     integer := 0;
    v_pre_status public.stream_entitlement_status;
    v_pre_source public.stream_entitlement_source;
    v_started    timestamptz;
    v_expires    timestamptz;
    v_new_status public.stream_entitlement_status;
    v_new_source public.stream_entitlement_source;
begin
    if p_licence_id is null or p_previous_assignee is null then
        return 0;
    end if;

    select l.organisation_id, l.product
      into v_org, v_product
      from public.licence l where l.id = p_licence_id;

    -- A personal seat funds no sponsorship; a photographer seat funds no receive
    -- entitlement. Either way there is nothing riding on this seat.
    if v_org is null or v_product is distinct from 'streaming' then
        return 0;
    end if;

    -- LOCK ORDER, LAST LEVEL — STREAM_ENTITLEMENT. Taken BEFORE the survivor probe
    -- so every release path for this account serialises on the one row they all
    -- write; without it two concurrent withdrawals each see the other's seat and
    -- both re-point, leaving an active entitlement with nothing funding it. The
    -- caller already holds this seat's licence lock, so ORGANISATION -> LICENCE ->
    -- STREAM_ENTITLEMENT is preserved. A row that does not exist locks nothing,
    -- which is correct: there is no entitlement to strand.
    perform 1 from public.stream_entitlement e
      where e.account_id = p_previous_assignee
        for update;

    -- D3: does ANY other streaming seat, from ANY organisation, still fund them?
    select l2.organisation_id into v_survivor
      from public.licence l2
     where l2.product = 'streaming'
       and l2.organisation_id is not null
       and l2.assignee_id = p_previous_assignee
       and l2.id <> p_licence_id
     order by l2.created_at
     limit 1;

    if v_survivor is not null then
        -- Still funded. Keep the entitlement and re-point it at an organisation
        -- whose seat really is paying. Nothing lapsed, so nothing is owed.
        update public.stream_entitlement e
           set sponsoring_organisation_id = v_survivor,
               updated_at                 = now()
         where e.account_id = p_previous_assignee
           and e.source = 'school_sponsored'
           and e.sponsoring_organisation_id is distinct from v_survivor;
        return 0;
    end if;

    -- Nothing funds them any more. Read the snapshot and the live trial clock.
    select e.pre_sponsorship_status, e.pre_sponsorship_source,
           e.trial_started_at, e.trial_expires_at
      into v_pre_status, v_pre_source, v_started, v_expires
      from public.stream_entitlement e
     where e.account_id = p_previous_assignee
       and e.source = 'school_sponsored';

    if not found then
        return 0;   -- self-paying, or never sponsored: there is nothing to release
    end if;

    v_new_status := (case
        when v_pre_status = 'active' then 'active'
        when v_pre_status in ('none', 'trial') then
            case
                when v_started is null                           then 'none'
                when v_expires is not null and v_expires > now() then 'trial'
                else 'lapsed'
            end
        else 'lapsed'      -- pre_status was 'lapsed', or no snapshot was held
    end)::public.stream_entitlement_status;

    v_new_source := case
        when v_new_status = 'trial' then 'trial'::public.stream_entitlement_source
        else v_pre_source
    end;

    update public.stream_entitlement e
       set status                     = v_new_status,
           source                     = v_new_source,
           sponsoring_organisation_id = null,
           pre_sponsorship_status     = null,
           pre_sponsorship_source     = null,
           updated_at                 = now()
     where e.account_id = p_previous_assignee
       and e.source = 'school_sponsored';
    get diagnostics v_lapsed = row_count;

    if v_lapsed > 0 then
        -- Founder decision, 2026-07-27: silent in-app, but a notice is owed. It is
        -- owed whatever state the restore landed on — the fact being explained is
        -- that the school-funded licence ended, not the tier they came back to.
        perform public._enqueue_account_notice(
            p_previous_assignee,
            'sponsorship-withdrawn',
            'email',
            v_org,
            p_licence_id,
            auth.uid()
        );
    end if;

    return v_lapsed;
end;
$$;

comment on function public._release_sponsored_receive(uuid, uuid) is
    'ADR-0055 — internal helper: the single place a sponsored receive entitlement follows its seat. Called by withdraw_stream_sponsorship, revoke_licence, transfer_licence, assign_licence, propose_capture and remove_organisation_member — six paths, one implementation. Locks the account''s entitlement row before its survivor probe, so concurrent releases serialise instead of both re-pointing. Any surviving assigned streaming seat, from ANY organisation, keeps the entitlement active and re-points it at that organisation; only when none remains does it RESTORE the pre-sponsorship state from the snapshot — never a hard-coded ''lapsed'' — and enqueue the owed email notice.';

revoke execute on function public._release_sponsored_receive(uuid, uuid) from public, anon, authenticated;
```

- [ ] **Step 6: Write sponsor_stream_seat**

Create `supabase/schema/functions/sponsor_stream_seat.sql`:

```sql
-- public.sponsor_stream_seat
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- sponsor_stream_seat(licence_id, account_id)
--
-- THE ONE CROSS-ACCOUNT WRITE IN SLICE 1 (ADR-0055 §2.4). Every other
-- entitlement path is self-scoped; this one lets an organisation admin light up
-- somebody else's receive entitlement. The gate is therefore narrow:
--   - the caller must be an ACTIVE ADMIN of an ACTIVE organisation owning the seat
--   - the seat must be an organisation-owned STREAMING seat
--   - the seat must be unassigned, or already assigned to this same account
--   - the target must hold an ACTIVE membership of that organisation (D8)
-- and the ONLY row it may write is the entitlement of that seat's assignee.
--
-- IT TAKES THE SEAT ROW LOCK BEFORE IT READS assignee_id, and the "already
-- assigned to another account" guard is only true because of it. Unlocked, that
-- guard is a read followed by a write with a window in between: two admins of the
-- same organisation sponsoring two different parents from the same free seat both
-- read assignee_id = null, both clear the guard, the second UPDATE overwrites the
-- first, and BOTH write a stream_entitlement row — on different primary keys, so
-- nothing conflicts at the storage layer. One billed seat then backs two live
-- entitlements, and the loser is unreachable forever: every release path is keyed
-- on a licence id, and after the race no licence names that account, so no
-- withdrawal, revoke, transfer, assignment, offer or removal sweep can ever find
-- them. This function's exemption from the shared release helper rests entirely on
-- that guard holding, so the lock is part of the guarantee rather than a
-- performance detail.
--
-- THE TARGET MUST BE AN ACTIVE MEMBER (founder decision D8, 2026-07-28). Checking
-- only that the account exists made D1's removal sweep a one-shot action: an admin
-- could remove a parent, watch the seat come back, and re-sponsor the same removed
-- account in the very next call with no error. With the membership guard, removal
-- frees the seats and KEEPS them free until reinstate_organisation_member admits
-- the account again by name.
--
-- AND THAT GUARD NEEDS THE ORGANISATION LOCK, WHICH IS WHY THE SEAT IS READ TWICE.
-- The guard reads organisation_membership — a table this function does not write —
-- and then writes licence.assignee_id and stream_entitlement. Rows read are not
-- rows written, which is the same write-skew shape locked against everywhere else
-- in this slice. remove_organisation_member holds the ORGANISATION row and then
-- locks only the seats ALREADY ASSIGNED to the account it is removing, so an
-- unassigned seat sat outside its lock set entirely: under READ COMMITTED the two
-- lock sets were provably disjoint, and admin B could pass this guard on a
-- pre-removal snapshot and commit a billed seat funding a live entitlement for an
-- account admin A had just stamped 'removed'. Nothing reconciles that afterwards —
-- _stream_entitlement_admits reads entitlement status alone and no read RPC joins a
-- seat to an entitlement.
--
-- ORGANISATION is the level both sides have in common, so it is taken FIRST, ahead
-- of the seat. The organisation to lock is named by the seat, so the seat has to be
-- read before the lock can be taken, and reading it 'for update' first would invert
-- the hierarchy. Hence the two-phase read: a PLAIN read of licence.organisation_id,
-- then the organisation lock, then the seat's own 'for update'. The unlocked
-- pre-read is safe because licence.organisation_id is IMMUTABLE once the row is
-- minted — it is written only on INSERT by sync_organisation_subscription and
-- sync_subscription, no function in the schema updates it, and the foreign key is
-- 'on delete restrict' so the organisation cannot vanish underneath it. If that
-- column is ever made mutable, this is the function that breaks.
--
-- PRECEDENCE: a SELF-FUNDED entitlement wins, and that means own_subscription OR
-- family_shared. A parent who already pays, or who is covered by a household
-- through Apple Family Sharing, is not downgraded, and the school is not billed
-- for an existing customer — the seat is still assigned so the admin's inventory
-- is honest, but the entitlement row is left alone. An earlier draft checked
-- own_subscription only, which would have overwritten a family-shared parent and
-- then, on withdrawal, dropped them below where the household had them.
--
-- PRECEDENCE IS ENFORCED TWICE, AND BOTH ARE NEEDED. The pre-check below reads the
-- entitlement under its row lock and returns early, which is what produces the
-- honest "skipped, they pay for themselves" audit event. The same rule is ALSO
-- written into the ON CONFLICT ... WHERE clause, so the decision and the write are
-- one statement even in the one interleaving the lock cannot order: an account
-- with NO entitlement row has no row to lock, so a self-scoped
-- sync_stream_subscription inserting one concurrently would otherwise slip between
-- the read and the write and be overwritten. With the WHERE clause the update
-- simply matches zero rows, and the row_count check turns that into the same early
-- return and the same audit event. Where a row DOES already exist the lock is what
-- serialises us against every other writer of that row, sync_stream_subscription
-- included: any statement that writes an existing row must take its row lock, so a
-- concurrent self-funding write either lands before our read or waits behind us,
-- and both orders reach the right answer.
--
-- IT TAKES A SNAPSHOT ON THE WAY IN (founder decision D2), so withdrawal can put
-- the parent back. pre_sponsorship_status / pre_sponsorship_source record what
-- the row held immediately before sponsorship overwrote it — for an account with
-- no row at all that is ('none', null), which is exactly the latent-trial state
-- the plain insert would otherwise have destroyed.
--
-- IT PRESERVES AN EXISTING SNAPSHOT (founder decisions D2 and D3). If the row is
-- ALREADY school_sponsored with a snapshot held, re-sponsoring it — or a SECOND
-- organisation sponsoring the same parent — must not overwrite that snapshot with
-- ('active','school_sponsored'), which is self-referential and would restore the
-- parent into the very state being unwound. The case expression in the conflict
-- clause is what makes the pair survive any number of sponsor/withdraw cycles and
-- any number of simultaneous sponsors.
--
-- IT DOES NOT SILENTLY CLOBBER ANOTHER ORGANISATION'S SPONSORSHIP (D3). Two
-- schools funding one parent is ordinary and is allowed — each holds its own
-- assigned seat, and _release_sponsored_receive keeps the entitlement alive for
-- as long as either does. What the single-row model cannot express is two
-- sponsors at once, so sponsoring_organisation_id names the most recent one and
-- the displacement is AUDITED rather than passing unremarked.
-- ---------------------------------------------------------------------------
create or replace function public.sponsor_stream_seat(
    p_licence_id uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org       uuid;
    v_product   public.licence_product;
    v_assignee  uuid;
    v_source    public.stream_entitlement_source;
    v_status    public.stream_entitlement_status;
    v_prior_org uuid;
    v_written   integer;
begin
    -- PHASE 1 — resolve which organisation to lock, with a PLAIN read. See the
    -- header: licence.organisation_id is immutable once the row is minted, so this
    -- unlocked read cannot name the wrong organisation, and locking the seat here
    -- instead would take LICENCE before ORGANISATION and invert the hierarchy.
    -- No comment inside this body may spell the lock keywords out; see the plan's
    -- lock-hierarchy subsection for why.
    select l.organisation_id into v_org
      from public.licence l
     where l.id = p_licence_id;

    if not found then
        raise exception 'sponsor_stream_seat: licence % does not exist', p_licence_id;
    end if;
    if v_org is null then
        raise exception 'sponsor_stream_seat: % is not an organisation seat', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;

    -- LOCK ORDER STEP 1 — ORGANISATION. Serialises this call against
    -- remove_organisation_member, whose seat sweep locks only the seats already
    -- assigned to the account it removes — so without this level, sponsoring an
    -- UNASSIGNED seat to that account touches no row the sweep holds, and the D8
    -- membership guard below becomes an unlocked read-then-write.
    perform 1 from public.organisation o
      where o.id = v_org
        for update;

    -- LOCK ORDER STEP 2 — LICENCE. The lock is taken by the SAME statement that
    -- reads assignee_id, because the guard below is only sound if no other
    -- transaction can assign this seat between the read and the write.
    select l.organisation_id, l.product, l.assignee_id
      into v_org, v_product, v_assignee
      from public.licence l
     where l.id = p_licence_id
       for update;

    -- The seat can be deleted between the two reads — sync_organisation_subscription
    -- deletes unassigned surplus — so this is checked again rather than assumed.
    if not found then
        raise exception 'sponsor_stream_seat: licence % does not exist', p_licence_id;
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'sponsor_stream_seat: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;
    if v_product <> 'streaming' then
        raise exception 'sponsor_stream_seat: seat % is a % seat, not a streaming seat', p_licence_id, v_product;
    end if;
    if v_assignee is not null and v_assignee <> p_account_id then
        raise exception 'sponsor_stream_seat: seat % is already assigned to another account', p_licence_id;
    end if;
    if not exists (select 1 from public.account a
                    where a.id = p_account_id and a.closed_at is null) then
        raise exception 'sponsor_stream_seat: account % does not exist', p_account_id;
    end if;
    -- D8: a seat only ever reaches somebody the organisation has actually admitted,
    -- and a removed member stays unseatable until an admin reinstates them by name.
    if not exists (select 1 from public.organisation_membership m
                    where m.organisation_id = v_org
                      and m.account_id = p_account_id
                      and m.state = 'active') then
        raise exception 'sponsor_stream_seat: account % is not an active member of organisation %; invite or reinstate them first',
            p_account_id, v_org
            using errcode = 'insufficient_privilege';
    end if;

    update public.licence set assignee_id = p_account_id where id = p_licence_id;

    -- LOCK ORDER STEP 3 — STREAM_ENTITLEMENT. Held from before the precedence read
    -- until the transaction ends, so the read and the write below see the same row.
    perform 1 from public.stream_entitlement e
      where e.account_id = p_account_id
        for update;

    select e.status, e.source, e.sponsoring_organisation_id
      into v_status, v_source, v_prior_org
      from public.stream_entitlement e where e.account_id = p_account_id;

    -- Precedence: never downgrade somebody who is already funded for themselves,
    -- whether they pay directly or a household covers them.
    if v_status = 'active' and v_source in ('own_subscription', 'family_shared') then
        perform public._audit_append(
            null, 'organisation.sponsorship_skipped_self_paying', 'organisation', v_org,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'existing_source', v_source)
        );
        return;
    end if;

    insert into public.stream_entitlement
        (account_id, status, source, sponsoring_organisation_id,
         pre_sponsorship_status, pre_sponsorship_source, updated_at)
    values
        (p_account_id, 'active', 'school_sponsored', v_org,
         -- No row existed: the state being displaced is the latent-trial arm.
         'none', null, now())
    on conflict (account_id) do update
        set status                     = 'active',
            source                     = 'school_sponsored',
            sponsoring_organisation_id = v_org,
            -- D2/D3: snapshot the state being displaced, ONCE. If a snapshot is
            -- already held (this row is already school_sponsored) keep it, so a
            -- second sponsor or a re-sponsor cannot overwrite it with
            -- ('active','school_sponsored') and make the restore circular.
            pre_sponsorship_status     = case
                when public.stream_entitlement.source = 'school_sponsored'
                     and public.stream_entitlement.pre_sponsorship_status is not null
                  then public.stream_entitlement.pre_sponsorship_status
                else public.stream_entitlement.status
              end,
            pre_sponsorship_source     = case
                when public.stream_entitlement.source = 'school_sponsored'
                     and public.stream_entitlement.pre_sponsorship_status is not null
                  then public.stream_entitlement.pre_sponsorship_source
                else public.stream_entitlement.source
              end,
            updated_at                 = now()
      -- The precedence rule again, this time inside the write. See the header: the
      -- pre-check above cannot see a row that did not exist when it ran, so this is
      -- what makes "a self-funded entitlement always wins" true rather than merely
      -- usually true.
      where public.stream_entitlement.status is distinct from 'active'
         or public.stream_entitlement.source is null
         or public.stream_entitlement.source not in ('own_subscription', 'family_shared');

    get diagnostics v_written = row_count;

    if v_written = 0 then
        -- A self-funded row appeared between the pre-check and the write. Same
        -- outcome as the pre-checked branch: the seat stays assigned so the admin's
        -- inventory is honest, the entitlement is left alone, and the skip is
        -- recorded rather than passing as a successful sponsorship. The source is
        -- re-read rather than assumed, because it may be own_subscription or
        -- family_shared and an audit entry that guesses is worse than none.
        select e.source into v_source
          from public.stream_entitlement e where e.account_id = p_account_id;
        perform public._audit_append(
            null, 'organisation.sponsorship_skipped_self_paying', 'organisation', v_org,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'existing_source', v_source)
        );
        return;
    end if;

    if v_prior_org is not null and v_prior_org <> v_org then
        -- D3: a second organisation is now funding this parent, and the single
        -- per-account row can only name one. Both seats stay assigned and both
        -- schools stay billed; the entitlement survives either one withdrawing.
        -- Recorded rather than silent, because "who is paying for this parent" is
        -- a commercial question somebody will eventually ask.
        perform public._audit_append(
            null, 'organisation.sponsorship_displaced_prior', 'organisation', v_org,
            jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id,
                               'previous_sponsoring_organisation_id', v_prior_org)
        );
    end if;

    perform public._audit_append(
        null, 'organisation.receive_sponsored', 'organisation', v_org,
        jsonb_build_object('account_id', p_account_id, 'licence_id', p_licence_id)
    );
end;
$$;

comment on function public.sponsor_stream_seat(uuid, uuid) is
    'ADR-0055 — an organisation admin funds a parent''s receive entitlement from an unassigned organisation streaming seat. The only cross-account entitlement write in the system. Takes all three levels of the slice''s lock hierarchy — the organisation row, then the seat, then the target''s entitlement. Locking the seat before reading assignee_id is what makes the "already assigned to another account" refusal true under concurrency and is why this function needs no release helper; locking the organisation first is what stops the membership guard below being an unlocked read-then-write against a concurrent member removal. Requires the target to hold an ACTIVE organisation membership (founder decision D8), so a removed member cannot be re-seated until an admin reinstates them. A self-funded entitlement (own_subscription or family_shared) always wins, enforced both before the write and inside it. Records a snapshot of the displaced state so withdrawal can restore it, preserving an existing snapshot so repeated or simultaneous sponsorships cannot make the restore circular, and audits the displacement when a second organisation takes over the pointer.';

revoke execute on function public.sponsor_stream_seat(uuid, uuid) from public, anon;
grant execute on function public.sponsor_stream_seat(uuid, uuid)  to authenticated;
```

- [ ] **Step 7: Write withdraw_stream_sponsorship**

Create `supabase/schema/functions/withdraw_stream_sponsorship.sql`:

```sql
-- public.withdraw_stream_sponsorship
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- withdraw_stream_sponsorship(licence_id)
-- Admin-gated. Frees the seat and drops the entitlement DOWN the precedence
-- list: an account with its own active subscription is untouched; an account
-- that was only sponsored lapses. Forward-only — photos already downloaded stay
-- with the parent, as everywhere else in the product. Idempotent.
--
-- The lapse itself is delegated to _release_sponsored_receive, which is also what
-- the other five callers use: revoke_licence, transfer_licence, assign_licence,
-- propose_capture and remove_organisation_member. Six callers in all, and
-- sponsor_stream_seat is the seventh writer of licence.assignee_id that
-- deliberately does not call it. There is exactly one implementation of "the
-- entitlement follows the seat", so no path can drift from the others. The lapse
-- is SILENT in-app; the helper enqueues the owed email notice (founder decision,
-- 2026-07-27).
--
-- The audit append fires whether or not anything lapsed — it records the ACT.
-- The owed notice does not: it is gated inside the helper on a row actually
-- having lapsed, so a self-paying parent is never told otherwise.
--
-- LOCK ORDER — LICENCE, THEN (INSIDE THE HELPER) STREAM_ENTITLEMENT. The seat row
-- is locked by the same statement that reads assignee_id, so the previous assignee
-- handed to the helper is provably the one this call displaced rather than one a
-- concurrent transaction has already moved. The helper then takes the entitlement
-- lock, which is what stops two withdrawals of two different seats funding the same
-- parent from both deciding the other seat is still paying.
-- ---------------------------------------------------------------------------
create or replace function public.withdraw_stream_sponsorship(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org      uuid;
    v_product  public.licence_product;
    v_assignee uuid;
begin
    select l.organisation_id, l.product, l.assignee_id
      into v_org, v_product, v_assignee
      from public.licence l
     where l.id = p_licence_id
       for update;

    if not found then
        raise exception 'withdraw_stream_sponsorship: licence % does not exist', p_licence_id;
    end if;
    if v_org is null then
        raise exception 'withdraw_stream_sponsorship: % is not an organisation seat', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'withdraw_stream_sponsorship: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;
    if v_product <> 'streaming' then
        raise exception 'withdraw_stream_sponsorship: seat % is a % seat, not a streaming seat', p_licence_id, v_product;
    end if;

    update public.licence set assignee_id = null where id = p_licence_id;

    if v_assignee is null then
        return;  -- idempotent
    end if;

    perform public._release_sponsored_receive(p_licence_id, v_assignee);

    perform public._audit_append(
        null, 'organisation.sponsorship_withdrawn', 'organisation', v_org,
        jsonb_build_object('account_id', v_assignee, 'licence_id', p_licence_id)
    );
end;
$$;

comment on function public.withdraw_stream_sponsorship(uuid) is
    'ADR-0055 — ends a sponsorship: frees the seat and lapses the entitlement unless the account pays for itself. Locks the seat row before reading its assignee, so the account handed to the release helper is the one this call actually displaced. Forward-only.';

revoke execute on function public.withdraw_stream_sponsorship(uuid) from public, anon;
grant execute on function public.withdraw_stream_sponsorship(uuid)  to authenticated;
```

- [ ] **Step 8: Rebuild revoke_licence, transfer_licence and assign_licence**

All three are canonical files defined exactly once, in `0010_licences_billing.sql`, and never revised — so that is the true-latest base for each. Keep each file's existing ADR-0050 header block and replace the function body. The gate, the existence check, the signature and the EXECUTE posture are untouched in all three. What changes:

- **All three** lock the seat row in the same statement that reads `assignee_id`, so the previous assignee handed to the helper is provably the one this call displaced. This is a tightening with no new lock object: the `update` two lines later takes the same row-exclusive lock anyway, so all the `for update` does is move the acquisition earlier, closing the read-then-write window.
- **All three** capture the previous assignee and call the shared helper.
- **`transfer_licence` and `assign_licence` additionally REFUSE an organisation `streaming` seat**, mirroring `propose_capture`. They write `licence.assignee_id` and nothing else, so handing out a streaming seat through either of them produces a seat the school is billed for that funds no entitlement at all — counted by `list_organisation_seats`, counted by D4's assigned-seat pre-flight so the school can no longer cancel it, and counted by the helper's D3 survivor probe as a live funder, while the parent receives nothing. Nothing anywhere reconciles that state: `_stream_entitlement_admits` reads entitlement status alone and no read RPC joins a seat to an entitlement. `sponsor_stream_seat` is the only path that may assign a streaming seat, and it writes both halves in one call. `revoke_licence` is deliberately **not** given this refusal: freeing a seat is not handing one out, and freeing one is exactly what has to keep working for the entitlement to be able to follow it.
- **`assign_licence` additionally requires an active organisation membership on the target** when the seat is organisation-owned (founder decision D8). The personal arm is untouched — a personally-owned or `free_personal` seat has `organisation_id is null`, so the guard cannot fire.

`supabase/schema/functions/revoke_licence.sql`:

```sql
-- ---------------------------------------------------------------------------
-- revoke_licence(licence_id)
--   Revokes a seat (§7.8). Owner-gated. Unassigns (assignee_id := null). The
--   seat remains owned and re-assignable. Idempotent.
--
--   ADR-0055: a seat can now fund a RECEIVE ENTITLEMENT, so freeing it must free
--   that too. Without this, revoke-then-re-sponsor lets ONE billed seat back an
--   unlimited number of live entitlements — there is no trigger on public.licence
--   and _stream_entitlement_admits gates on status alone. The helper is a no-op
--   for a personal seat or a photographer seat, so nothing else changes.
--
--   The row is locked in the same statement that reads assignee_id (lock order:
--   LICENCE, then STREAM_ENTITLEMENT inside the helper), so the account handed to
--   the helper is the one this call actually displaced rather than one a concurrent
--   transfer has already moved. The UPDATE below takes that same row lock anyway;
--   `for update` only moves it earlier, closing the read-then-write window.
--
--   Revoking a STREAMING seat stays allowed, deliberately, where assigning one
--   through this family does not: freeing a seat is not handing one out, and it is
--   the path the entitlement follows back down.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_licence(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'revoke_licence: caller does not own licence %', p_licence_id;
    end if;

    select l.assignee_id into v_previous
      from public.licence l
     where l.id = p_licence_id
       for update;

    update public.licence set assignee_id = null where id = p_licence_id;

    perform public._release_sponsored_receive(p_licence_id, v_previous);
end;
$$;

comment on function public.revoke_licence(uuid) is
    'data-model.md §7.8 / ADR-0055 — revokes (unassigns) a licence seat (is_licence_owner-gated; idempotent). Locks the seat row before reading its assignee. A sponsored receive entitlement riding on the seat is released with it.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.revoke_licence(uuid)           from public, anon;
grant execute on function public.revoke_licence(uuid)            to authenticated;
```

`supabase/schema/functions/transfer_licence.sql`:

```sql
-- ---------------------------------------------------------------------------
-- transfer_licence(licence_id, new_assignee)
--   Re-assigns a seat (§7.8). Owner-gated. Re-points assignee_id. The new
--   assignee must exist. Idempotent.
--
--   ADR-0055 adds two things, and nothing else here changes.
--
--   1. AN ORGANISATION STREAMING SEAT CANNOT BE HANDED OUT THROUGH THIS FUNCTION.
--      It writes licence.assignee_id and nothing else, so moving a receive-only
--      seat here produces a seat the school is billed for that funds no
--      entitlement at all — counted by list_organisation_seats, counted by D4's
--      assigned-seat pre-flight so the school can no longer cancel it, and counted
--      by the release helper's D3 survivor probe as a live funder, while the
--      person holding it receives nothing. Nothing reconciles that state later:
--      _stream_entitlement_admits reads entitlement status alone and no read RPC
--      joins a seat to an entitlement. sponsor_stream_seat writes both halves in
--      one call and is the only path that may assign one. Fail loud instead.
--
--   2. THE ENTITLEMENT FOLLOWS THE SEAT. It releases the OLD assignee's sponsored
--      receive entitlement. Without this, a transfer left the previous holder
--      entitled AND made the new one entitled — one seat, two live entitlements.
--      The `is distinct from` guard means re-transferring to the same account stays
--      a true no-op and does not lapse somebody who still holds the seat.
--
--      With guard 1 in place the helper is a no-op on every seat this function can
--      now move — it returns 0 for a photographer seat and for a personal seat.
--      That is deliberate defence in depth, exactly as in propose_capture: it keeps
--      this path correct if a third product is ever added or guard 1 is loosened,
--      and it has a live consequence today in the negative — moving a staffer's
--      PHOTOGRAPHER seat must NOT lapse a receive entitlement that a DIFFERENT seat
--      funds, and routing through the helper, which reads the moved seat's own
--      product, is what guarantees that.
--
--   The row is locked in the same statement that reads assignee_id (lock order:
--   LICENCE, then STREAM_ENTITLEMENT inside the helper).
-- ---------------------------------------------------------------------------
create or replace function public.transfer_licence(
    p_licence_id   uuid,
    p_new_assignee uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
    v_org      uuid;
    v_product  public.licence_product;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'transfer_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_assignee and a.closed_at is null) then
        raise exception 'transfer_licence: new assignee account % does not exist', p_new_assignee;
    end if;

    select l.assignee_id, l.organisation_id, l.product
      into v_previous, v_org, v_product
      from public.licence l
     where l.id = p_licence_id
       for update;

    if v_org is not null and v_product = 'streaming' then
        raise exception 'transfer_licence: licence % is an organisation streaming seat; use sponsor_stream_seat, which assigns the seat and lights the receive entitlement together', p_licence_id;
    end if;

    update public.licence set assignee_id = p_new_assignee where id = p_licence_id;

    if v_previous is distinct from p_new_assignee then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;
end;
$$;

comment on function public.transfer_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 — re-assigns a licence seat to a new account (is_licence_owner-gated). Refuses an organisation streaming seat outright, because handing one out without the matching entitlement write bills the organisation for a seat that funds nothing; sponsor_stream_seat is the only path that may assign one. Locks the seat row before reading its assignee, and the previous assignee''s sponsored receive entitlement is released with the seat.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.transfer_licence(uuid, uuid)   from public, anon;
grant execute on function public.transfer_licence(uuid, uuid)    to authenticated;
```

`supabase/schema/functions/assign_licence.sql`:

```sql
-- ---------------------------------------------------------------------------
-- assign_licence(licence_id, assignee_account_id)
--   Assigns a seat (§7.8; usually bundled into propose_capture's offer).
--   Owner-gated. Sets assignee_id. Idempotent. The two-sided accept half is
--   accept_licence. The target account must exist.
--
--   ADR-0055 adds three things, and nothing else here changes.
--
--   1. AN ORGANISATION STREAMING SEAT CANNOT BE HANDED OUT THROUGH THIS FUNCTION,
--      for the reason spelled out in transfer_licence: this function writes
--      licence.assignee_id and nothing else, so it would produce a billed seat
--      that funds no entitlement, which D4 then refuses to let the organisation
--      cancel and which nothing anywhere reconciles. sponsor_stream_seat assigns
--      the seat and lights the entitlement in one call and is the only path that
--      may assign one.
--
--   2. THE ORGANISATION ARM REQUIRES AN ACTIVE ORGANISATION MEMBERSHIP (founder
--      decision D8, 2026-07-28). An organisation seat only ever reaches somebody
--      the organisation has actually admitted, which is what makes D1's removal
--      sweep an invariant rather than a one-shot: a removed member cannot be
--      re-seated until an admin reinstates them by name. THE PERSONAL ARM IS
--      UNTOUCHED — a personally-owned or free_personal seat has organisation_id
--      null, so this branch cannot fire and that path behaves exactly as before.
--
--      THAT GUARD TAKES THE ORGANISATION LOCK, AND ONLY ON THIS ARM. It reads
--      organisation_membership and then writes licence.assignee_id — rows read are
--      not rows written — while remove_organisation_member, the function that
--      changes the answer, locks the organisation row and then only the seats
--      ALREADY assigned to the account it removes. An unassigned seat is outside
--      that lock set, so without this level the two lock sets are disjoint and a
--      removed staffer can be handed a capture seat concurrently with their own
--      removal: a seat that keeps contributing 200 GB to the organisation's Flow
--      bundle and keeps redirecting their publishes onto its pool. The PERSONAL arm
--      takes no organisation lock at all, because there is no organisation to lock.
--
--   3. THE ENTITLEMENT FOLLOWS THE SEAT. Assigning OVER an existing assignee is
--      the same hole as transfer_licence — the third of six seat re-point paths,
--      closed by the same helper. (propose_capture's bundled offer is the fourth,
--      and it inlines this logic rather than calling this function.) Assigning an
--      unassigned seat is unaffected: v_previous is null and the helper returns 0
--      immediately.
--
--   Lock order: ORGANISATION (organisation arm only), then LICENCE, then
--   STREAM_ENTITLEMENT inside the helper. The seat is read twice for the same
--   reason sponsor_stream_seat reads it twice: the organisation to lock is named by
--   the seat, so a plain read resolves it, the organisation lock is taken, and only
--   then is the seat re-read 'for update' in the same statement that reads
--   assignee_id. The unlocked pre-read is safe because licence.organisation_id is
--   immutable once minted, and the locked re-read is the one every guard below
--   uses, so nothing downstream depends on the pre-read's value.
-- ---------------------------------------------------------------------------
create or replace function public.assign_licence(
    p_licence_id          uuid,
    p_assignee_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_previous uuid;
    v_org      uuid;
    v_product  public.licence_product;
begin
    if not public.is_licence_owner(p_licence_id) then
        raise exception 'assign_licence: caller does not own licence %', p_licence_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_assignee_account_id and a.closed_at is null) then
        raise exception 'assign_licence: assignee account % does not exist', p_assignee_account_id;
    end if;

    -- PHASE 1 — resolve whether this is an organisation seat at all, with a PLAIN
    -- read. Only the organisation arm needs the organisation lock; taking one here
    -- for a personal seat would put a lock on a path that has no organisation.
    select l.organisation_id into v_org
      from public.licence l
     where l.id = p_licence_id;

    if v_org is not null then
        -- LOCK ORDER STEP 1 — ORGANISATION, for the D8 guard below. Serialises this
        -- call against remove_organisation_member, whose sweep does not lock an
        -- unassigned seat and so shares no row with this one otherwise.
        perform 1 from public.organisation o
          where o.id = v_org
            for update;
    end if;

    -- LOCK ORDER STEP 2 — LICENCE. This read is the authoritative one: every guard
    -- below reads the values it returns, so a stale pre-read cannot reach them.
    select l.assignee_id, l.organisation_id, l.product
      into v_previous, v_org, v_product
      from public.licence l
     where l.id = p_licence_id
       for update;

    if v_org is not null then
        if v_product = 'streaming' then
            raise exception 'assign_licence: licence % is an organisation streaming seat; use sponsor_stream_seat, which assigns the seat and lights the receive entitlement together', p_licence_id;
        end if;
        if not exists (select 1 from public.organisation_membership m
                        where m.organisation_id = v_org
                          and m.account_id = p_assignee_account_id
                          and m.state = 'active') then
            raise exception 'assign_licence: account % is not an active member of organisation %; invite or reinstate them first',
                p_assignee_account_id, v_org
                using errcode = 'insufficient_privilege';
        end if;
    end if;

    update public.licence set assignee_id = p_assignee_account_id where id = p_licence_id;

    if v_previous is distinct from p_assignee_account_id then
        perform public._release_sponsored_receive(p_licence_id, v_previous);
    end if;
end;
$$;

comment on function public.assign_licence(uuid, uuid) is
    'data-model.md §7.8 / ADR-0055 — assigns a licence seat to an account (is_licence_owner-gated). An ORGANISATION seat additionally requires the target to hold an active organisation membership (founder decision D8) and refuses a streaming seat outright, which sponsor_stream_seat handles instead; the personal arm is unchanged and takes no extra lock. Locks the organisation row before that membership guard — on the organisation arm only — so it cannot race a member removal, then locks the seat row before reading its assignee; re-pointing an already-assigned seat releases the previous assignee''s sponsored receive entitlement.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.assign_licence(uuid, uuid)     from public, anon;
grant execute on function public.assign_licence(uuid, uuid)      to authenticated;
```

- [ ] **Step 9: Rebuild propose_capture with both fixes**

`propose_capture` is defined **exactly once** in migration history — `0007_clicks_membership_optin.sql` — and has never been revised, so that is its true-latest base and the canonical file currently holds it verbatim. Keep the file's existing ADR-0050 header block (including the `Resolved from migration history` provenance lines) and replace the function body below it. Before writing, diff your replacement against the current canonical file line by line; the ADR-0050 defect class is a rebuild that silently drops a line nobody was looking at, and the two guards at the top of this function — `is_admin` and the membership check — are exactly the kind of thing that goes missing.

Everything the function does today is preserved: the `is_admin(p_click_id)` gate, the `state in ('pending', 'active')` membership requirement on the target, the `is_licence_owner(p_licence_offer)` gate on the offered seat, the null-offer path that assigns nothing, the "no durable pending-capture column" comment and early `return`, the signature, and the EXECUTE posture. **Two things are added and nothing is removed.**

`supabase/schema/functions/propose_capture.sql`:

```sql
-- ---------------------------------------------------------------------------
-- propose_capture(click_id, account_id, licence_offer?)  [2]
--   Proposes the photographer role — the billing moment (§7.4). Admin-gated.
--   If a licence is offered, it is assigned to the target (the assign half of
--   the bundle). The proposal does NOT flip can_capture on; accept_capture does,
--   and only after the licence rule is satisfied. v1 records the proposal as a
--   validated precondition (no pending-capture column in 2a) plus the optional
--   licence assignment. The target must be a member of the Click.
--
--   ADR-0055 adds two things to the bundled assignment, and nothing else here
--   changes.
--
--   1. A STREAMING SEAT CANNOT BE OFFERED AS A CAPTURE LICENCE. Before the
--      product axis existed every paid seat was a capture seat, so there was
--      nothing to check. Now there is: offering a receive-only R49 seat as the
--      licence half of a photographer proposal is meaningless — accept_capture
--      would refuse it anyway once _licence_applies_to_click requires
--      product = 'photographer' — and silently assigning it burns a seat the
--      organisation is paying to give a parent. Fail loud instead.
--
--   2. THE ENTITLEMENT FOLLOWS THE SEAT. This is one of the six paths that
--      re-point licence.assignee_id, and it was the one most easily missed: it
--      does not look like a seat function, and the assignment is a three-line side
--      effect of an offer. Its only seat gate is is_licence_owner, which ADR-0055
--      widens to admit organisation admins. So it locks the offered seat, captures
--      the previous assignee and calls the shared release helper when the assignee
--      actually changes, exactly as assign_licence and transfer_licence do.
--
--      With guard 1 in place the helper is a no-op on every offer this function
--      can now accept — it returns 0 for a photographer seat. That is deliberate
--      defence in depth, not dead weight: it is what keeps this path correct if
--      a third product is ever added, or if guard 1 is ever loosened, and it is
--      what stops the function drifting away from the other five re-point
--      writers. It also has a live consequence today, in the negative: re-pointing a
--      staffer's PHOTOGRAPHER seat must NOT lapse a sponsored receive
--      entitlement that a DIFFERENT seat is funding, and routing through the
--      helper — which reads the seat's own product — is what guarantees that.
-- ---------------------------------------------------------------------------
create or replace function public.propose_capture(
    p_click_id   uuid,
    p_account_id uuid,
    p_licence_offer uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_product  public.licence_product;
    v_previous uuid;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'propose_capture: caller is not an admin of %', p_click_id;
    end if;
    if not exists (
        select 1 from public.membership m
        where m.click_id = p_click_id and m.account_id = p_account_id
          and m.state in ('pending', 'active')
    ) then
        raise exception 'propose_capture: target % is not a member of %', p_account_id, p_click_id;
    end if;

    -- Optional bundled licence assignment (assign half). Owner-gated via the
    -- licence's owner; the proposing admin must own the offered seat.
    if p_licence_offer is not null then
        if not public.is_licence_owner(p_licence_offer) then
            raise exception 'propose_capture: caller does not own offered licence %', p_licence_offer;
        end if;

        -- Lock order: LICENCE, then STREAM_ENTITLEMENT inside the helper. The row
        -- is locked by the same statement that reads assignee_id, so the previous
        -- assignee handed to the helper is the one this offer actually displaced.
        select l.product, l.assignee_id
          into v_product, v_previous
          from public.licence l
         where l.id = p_licence_offer
           for update;

        if v_product = 'streaming' then
            raise exception 'propose_capture: offered licence % is a streaming seat and confers no capture right; offer a photographer seat', p_licence_offer;
        end if;

        update public.licence
           set assignee_id = p_account_id
         where id = p_licence_offer;

        if v_previous is distinct from p_account_id then
            perform public._release_sponsored_receive(p_licence_offer, v_previous);
        end if;
    end if;

    -- Proposal intent recorded; accept_capture flips can_capture after the
    -- licence rule check. (No durable pending-capture column in 2a.)
    return;
end;
$$;

comment on function public.propose_capture(uuid, uuid, uuid) is
    'data-model.md §7.4 [2] / ADR-0055 — proposes the photographer role (billing moment); optionally assigns a licence seat. is_admin-gated. Refuses a streaming seat as the offered licence, and releases the previous assignee''s sponsored receive entitlement when the bundled assign re-points the seat.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.propose_capture(uuid, uuid, uuid)            from public, anon;
grant execute on function public.propose_capture(uuid, uuid, uuid)             to authenticated;
```

- [ ] **Step 10: Rebuild remove_organisation_member and add the seat sweep (founder decision D1)**

Task 2 wrote this file with the seat sweep explicitly deferred, because it could not be written then: it reads `licence.organisation_id` and `licence.product` (migration 0106) and calls `_release_sponsored_receive` (this task), and a Task 2 body that touched any of the three would have failed the first time a Task 2 test removed anybody. Everything Task 2 wrote is preserved — the admin gate, the organisation-row lock, the prior-state read, the no-membership-row raise, the already-removed early return, the last-admin guard, the state stamp and the gated audit append. **One block is inserted, between the state stamp and the audit append, and nothing is removed.** Diff your replacement against the current canonical file line by line before writing; a rebuild that silently drops a guard is the ADR-0050 defect class this plan keeps warning about, and this function now carries six of them.

Replace the header comment's rebuild note and the function body in `supabase/schema/functions/remove_organisation_member.sql`:

```sql
-- ---------------------------------------------------------------------------
-- remove_organisation_member(organisation_id, account_id)
-- Admin-gated. Stamps 'removed', RETURNS EVERY SEAT THE ACCOUNT HELD FROM THIS
-- ORGANISATION, and releases any sponsorship riding on one. Refuses to remove the
-- last active admin. Idempotent.
--
-- THE SEAT SWEEP IS THE POINT (founder decision D1, 2026-07-28). An earlier draft
-- left seat reclamation as a separate admin act, which meant an administrator
-- could remove a sponsored parent and the school would keep paying for a seat
-- held by somebody it had removed, while that person kept receiving every photo
-- published to every Click they were still in — nothing would notice, because
-- _stream_entitlement_admits gates on entitlement status alone and there is no
-- trigger on public.licence. The same held for a removed staffer, whose
-- photographer seat kept redirecting their publishes onto the school's Flow pool
-- and kept contributing 200 GB to the pool's bundle.
--
-- ONE LOOP HANDLES BOTH PRODUCTS. Each seat is unassigned and then passed to
-- _release_sponsored_receive, which reads the seat's own product: a streaming
-- seat releases the sponsorship riding on it (restoring the parent's
-- pre-sponsorship state, per D2, unless another organisation's seat still funds
-- them, per D3), and a photographer seat is simply returned to the pool because
-- the helper does nothing for one. There is no second code path to keep in step.
--
-- The unassign comes BEFORE the helper call, matching every other writer. The
-- helper excludes the seat it was handed from its own survivor check either way,
-- so the order is a consistency choice rather than a correctness one — but a
-- reader should not have to work that out.
--
-- THIS FUNCTION IS THE LONGEST LOCK CHAIN IN THE SLICE, AND IT IS WHAT FIXES THE
-- ORDER FOR EVERYTHING ELSE: ORGANISATION, then LICENCE, then STREAM_ENTITLEMENT.
-- The organisation row is locked before the count, for the write-skew reason
-- spelled out in set_organisation_role: the last-admin guard counts rows it does
-- not write, so two concurrent removals of DIFFERENT admins both pass and leave
-- zero active admins — a state no RPC can recover from, because
-- is_organisation_admin gates reinstatement, invitation and every seat write. The
-- sweep then locks the seats it is about to unassign, and the helper locks the
-- entitlement it is about to write. No function in this slice acquires those three
-- in any other order.
--
-- REMOVAL FREEING THE SEAT IS ONLY HALF THE INVARIANT. This sweep returns the
-- seats; founder decision D8 is what keeps them returned, by requiring an ACTIVE
-- organisation membership in sponsor_stream_seat and in the organisation arm of
-- assign_licence. Without that guard an admin could remove somebody and re-seat
-- the same removed account in the next call with no error, and D1 would be a
-- gesture rather than a rule.
--
-- IT NEVER REPORTS SUCCESS FOR A REMOVAL THAT DID NOT HAPPEN. The prior state is
-- resolved first: no membership row at all raises (a mistyped account id, or an
-- account belonging to a different organisation, must not come back as success
-- with a corroborating audit entry); an already-removed member returns silently,
-- which is what idempotent means here and is why it sweeps nothing and audits
-- nothing the second time.
--
-- REMOVAL IS TERMINAL, and it deliberately does NOT reset role. The removed row
-- keeps whatever role it held, because the row is a record of what this account
-- was, and rewriting it would lose that. Normalising the role is
-- reinstate_organisation_member's job — it brings the account back as 'member'
-- whatever it was, so a departed admin cannot recover governance by being let
-- back in. Reinstatement does NOT return the seats either: a readmitted member is
-- re-seated deliberately through assign_licence or sponsor_stream_seat, which is
-- the same two-sided discipline every other grant follows.
-- ---------------------------------------------------------------------------
create or replace function public.remove_organisation_member(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_admins      int;
    v_prior_state public.organisation_member_state;
    v_seat        record;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'remove_organisation_member: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    select m.state into v_prior_state
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.account_id = p_account_id;
    if v_prior_state is null then
        raise exception 'remove_organisation_member: % has no membership row in %',
            p_account_id, p_organisation_id;
    end if;
    if v_prior_state = 'removed' then
        return;   -- idempotent: already gone, nothing changed, nothing audited
    end if;

    select count(*) into v_admins
      from public.organisation_membership m
     where m.organisation_id = p_organisation_id
       and m.role = 'admin' and m.state = 'active'
       and m.account_id <> p_account_id;
    if v_admins = 0 then
        raise exception 'remove_organisation_member: refusing to remove the last active admin';
    end if;

    update public.organisation_membership
       set state = 'removed', removed_at = now()
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state <> 'removed';

    -- D1: the seat sweep. Every organisation seat this account held goes back to
    -- the pool, and the shared helper decides what that means for the entitlement
    -- riding on each one.
    --
    -- LOCK ORDER STEP 2 — LICENCE, after the organisation row above and before the
    -- helper's entitlement lock. The cursor query locks the rows it is about to
    -- unassign: without it the sweep enumerates an unlocked snapshot, and a
    -- concurrent assignment committing after that snapshot leaves the removed
    -- member holding a funded seat — exactly what D1 exists to prevent. The stable
    -- `created_at, id` order matters for the same reason it does in
    -- sync_organisation_subscription: two multi-row lock steps must never take
    -- their rows in opposite orders. (The organisation lock already serialises two
    -- sweeps of the same organisation; the ordering is what keeps that true if the
    -- organisation lock is ever narrowed.)
    for v_seat in
        select l.id
          from public.licence l
         where l.organisation_id = p_organisation_id
           and l.assignee_id = p_account_id
         order by l.created_at, l.id
           for update
    loop
        update public.licence set assignee_id = null where id = v_seat.id;
        perform public._release_sponsored_receive(v_seat.id, p_account_id);
    end loop;

    perform public._audit_append(
        null, 'organisation.member_removed', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id)
    );
end;
$$;

comment on function public.remove_organisation_member(uuid, uuid) is
    'ADR-0055 — admin removes a member (state -> removed; terminal for every invitation token) AND returns every organisation seat they held, releasing any sponsorship riding on one through the shared helper. Role is deliberately NOT reset: reinstate_organisation_member normalises it to member on the way back in, and does not return the seats. Raises on an account with no membership row; an already-removed member is a silent no-op. Locks the organisation row so two concurrent removals cannot strand the organisation with zero admins, then locks the seats the sweep is about to unassign so a concurrent assignment cannot leave a removed member holding a funded one. Keeping them returned is founder decision D8''s active-membership guard in sponsor_stream_seat and assign_licence, not this function.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.remove_organisation_member(uuid, uuid) from public, anon;
grant execute on function public.remove_organisation_member(uuid, uuid)  to authenticated;
```

- [ ] **Step 11: Register the new function files in `supabase/config.toml`**

Four new files, all `language plpgsql`: `_enqueue_account_notice.sql`, `_release_sponsored_receive.sql`, `sponsor_stream_seat.sql`, `withdraw_stream_sponsorship.sql`. `assign_licence.sql`, `revoke_licence.sql`, `transfer_licence.sql`, `propose_capture.sql` and `remove_organisation_member.sql` are already listed — they were edited in place, so nothing about their registration changes.

Every caller here is `plpgsql` and resolves references at runtime, so nothing in this task imposes an ordering constraint. Confirm with the sync check rather than by inspection:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 12: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation \
         0106_organisation_owned_seats 0107_organisation_flow_pool \
         0108_organisation_sponsored_receive; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0108_organisation_sponsored_receive.test.sql
```
Expected: PASS, ending with `NOTICE: 0108 organisation sponsored receive: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 13: Run the licence, capture, governance and streaming regression tests**

Rebuilding five functions that every seat and governance operation goes through earns its own check, separate from the full sweep in Task 7. `propose_capture` is in that set, so the Click-side capture tests run here too — it is the one rebuild in this task that sits on a path with no organisation in it at all — and so is Task 2's governance test, because `remove_organisation_member` was rebuilt in Step 10 and Task 2's cases I, K, M and N all exercise it.

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

fail=0
for t in supabase/tests/0096_stream_subscription_owner_immutable.test.sql \
         supabase/tests/0042_consent_gating.test.sql \
         supabase/tests/0105_organisation_invitation.test.sql \
         supabase/tests/0106_organisation_owned_seats.test.sql; do
  echo "--- $t"
  out="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$t" 2>&1)" \
    || { echo "FAILED: $t"; echo "$out" | tail -20; fail=1; }
done
[ "$fail" -eq 0 ] || { echo "REGRESSION FAILED"; exit 1; }
echo "REGRESSION GREEN"
```
Expected: `REGRESSION GREEN`. Task 3's seat test exercises `assign_licence` and `accept_licence` on unassigned seats, which is exactly the path the rebuild must leave alone. `0042_consent_gating.test.sql` is the only file in the suite that calls `propose_capture` or `accept_capture` (`grep -l "propose_capture\|accept_capture" supabase/tests/*.test.sql` returns it and nothing else), so it is the one existing test that would catch a dropped guard in the propose_capture rebuild. Task 2's test is the one that would catch a dropped guard in the `remove_organisation_member` rebuild — it removes members with no seats at all, so the sweep must be a no-op there and every governance assertion must still hold.

- [ ] **Step 14: Commit**

```bash
git add supabase/config.toml supabase/migrations/0108_organisation_sponsored_receive.sql supabase/schema/functions/_enqueue_account_notice.sql supabase/schema/functions/_release_sponsored_receive.sql supabase/schema/functions/sponsor_stream_seat.sql supabase/schema/functions/withdraw_stream_sponsorship.sql supabase/schema/functions/revoke_licence.sql supabase/schema/functions/transfer_licence.sql supabase/schema/functions/assign_licence.sql supabase/schema/functions/propose_capture.sql supabase/schema/functions/remove_organisation_member.sql supabase/tests/0108_organisation_sponsored_receive.test.sql
git commit -m "feat(org): sponsored receive with a restoring release helper across all six re-point paths, cross-organisation sponsorship, and the owed-notice outbox"
```

---

### Task 6: Salesperson and the commission ledger

**Files:**
- Create: `supabase/migrations/0109_salesperson_and_commission.sql`
- Create: `supabase/schema/functions/set_salesperson.sql`
- Create: `supabase/schema/functions/assign_organisation_salesperson.sql`
- Create: `supabase/schema/functions/set_organisation_discount.sql`
- Create: `supabase/schema/functions/accrue_organisation_commission.sql`
- Test: `supabase/tests/0109_salesperson_and_commission.test.sql`

**Interfaces:**
- Consumes: `public.organisation` from Task 1.
- Produces:
  - `public.salesperson` table: `account_id, default_rate_percent, state, created_at`
  - `public.commission_accrual` table: `id, organisation_id, salesperson_account_id, period_start, period_end, net_revenue, rate_percent, amount, created_at`
  - `public.commission_payout` table: `id, salesperson_account_id, period_covered, amount, paid_at, reference, method`
  - `public.set_salesperson(p_account_id uuid, p_default_rate_percent numeric, p_active boolean) returns void` — **operator only, granted to nobody**
  - `public.assign_organisation_salesperson(p_organisation_id uuid, p_account_id uuid) returns void` — **operator only**
  - `public.set_organisation_discount(p_organisation_id uuid, p_discount_percent numeric) returns void` — **operator only**
  - `public.accrue_organisation_commission(p_organisation_id uuid, p_period_start date, p_period_end date, p_net_revenue numeric) returns uuid` — **operator only**

Operator-only functions are `SECURITY DEFINER` with **no** `grant execute` at all, so they are reachable only with the service role. That is the whole access-control mechanism for them, and the test asserts it.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/0109_salesperson_and_commission.test.sql`:

```sql
-- 0109_salesperson_and_commission.test.sql
--
-- Contract under test:
--   A. The operator functions are granted to NOBODY (not authenticated, not anon).
--   B. accrue_organisation_commission records the rate and revenue at the time,
--      using the per-organisation override when set and the default otherwise.
--   C. The accrual is computed on revenue AFTER the organisation discount.
--   D. Reassigning the salesperson does not rewrite past accruals.
--   E. An organisation with no salesperson accrues nothing.
--   F. The operator writes RAISE on an unknown organisation instead of reporting
--      success for an UPDATE that matched no rows. A mistyped id must not leave an
--      operator believing a negotiated discount was applied, because the accrual
--      it feeds is an immutable ledger row nothing can correct afterwards.

begin;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_sales1 uuid := gen_random_uuid();
    v_sales2 uuid := gen_random_uuid();
    -- An organisation id that is well-formed and belongs to nothing. Case F.
    v_ghost  uuid := gen_random_uuid();
    v_org    uuid;
    v_acc    uuid;
    v_who    uuid;
    v_amount numeric;
    v_rate   numeric;
    v_n      int;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'c-admin@test.local'), (v_sales1, 'c-s1@test.local'), (v_sales2, 'c-s2@test.local');
    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);
    perform public.create_account('c-admin@test.local');
    perform set_config('request.jwt.claim.sub', v_sales1::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_sales1::text)::text, true);
    perform public.create_account('c-s1@test.local');
    perform set_config('request.jwt.claim.sub', v_sales2::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_sales2::text)::text, true);
    perform public.create_account('c-s2@test.local');

    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');

    -- A. Operator-only posture.
    assert not has_function_privilege('authenticated', 'public.set_salesperson(uuid, numeric, boolean)', 'EXECUTE'),
        'A: authenticated can call set_salesperson';
    assert not has_function_privilege('authenticated', 'public.set_organisation_discount(uuid, numeric)', 'EXECUTE'),
        'A: authenticated can call set_organisation_discount';
    assert not has_function_privilege('authenticated', 'public.accrue_organisation_commission(uuid, date, date, numeric)', 'EXECUTE'),
        'A: authenticated can call accrue_organisation_commission';
    assert not has_function_privilege('anon', 'public.assign_organisation_salesperson(uuid, uuid)', 'EXECUTE'),
        'A: anon can call assign_organisation_salesperson';

    -- E. No salesperson -> no accrual.
    v_acc := public.accrue_organisation_commission(v_org, date '2026-08-01', date '2026-08-31', 10000);
    assert v_acc is null, 'E: accrued commission with no salesperson assigned';

    -- B. Default rate.
    perform public.set_salesperson(v_sales1, 12.5, true);
    perform public.assign_organisation_salesperson(v_org, v_sales1);
    v_acc := public.accrue_organisation_commission(v_org, date '2026-08-01', date '2026-08-31', 10000);
    select a.amount, a.rate_percent into v_amount, v_rate
      from public.commission_accrual a where a.id = v_acc;
    assert v_rate = 12.5, 'B: wrong rate, got ' || v_rate;
    assert v_amount = 1250, 'B: wrong amount, got ' || v_amount;

    -- C. Discount applies before commission.
    perform public.set_organisation_discount(v_org, 10);
    v_acc := public.accrue_organisation_commission(v_org, date '2026-09-01', date '2026-09-30', 10000);
    select a.amount into v_amount from public.commission_accrual a where a.id = v_acc;
    assert v_amount = 1125, 'C: discount not applied before commission, got ' || v_amount;

    -- D. Reassignment is forward-only.
    perform public.set_salesperson(v_sales2, 20, true);
    perform public.assign_organisation_salesperson(v_org, v_sales2);
    select count(*) into v_n from public.commission_accrual a
      where a.organisation_id = v_org and a.salesperson_account_id = v_sales1;
    assert v_n = 2, 'D: reassignment rewrote past accruals, sales1 rows = ' || v_n;
    v_acc := public.accrue_organisation_commission(v_org, date '2026-10-01', date '2026-10-31', 10000);
    select a.salesperson_account_id into v_who from public.commission_accrual a where a.id = v_acc;
    assert v_who = v_sales2, 'D: new accrual did not go to the new salesperson';

    -- F. An unknown organisation is a loud failure, not a silent no-op.
    v_raised := false;
    begin
        perform public.set_organisation_discount(v_ghost, 25);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: set_organisation_discount reported success for an unknown organisation';

    v_raised := false;
    begin
        perform public.assign_organisation_salesperson(v_ghost, v_sales1);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: assign_organisation_salesperson reported success for an unknown organisation';

    --    And the real organisation is untouched by either refused call.
    select o.discount_percent, o.salesperson_account_id into v_rate, v_who
      from public.organisation o where o.id = v_org;
    assert v_rate = 10, 'F: a refused discount write changed the real organisation, got ' || v_rate;
    assert v_who = v_sales2, 'F: a refused salesperson write changed the real organisation';

    raise notice '0109 salesperson and commission: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run test to verify it fails**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0109_salesperson_and_commission.test.sql
```
Expected: FAIL at the FIRST assertion of case A with `ERROR: function "public.set_salesperson(uuid, numeric, boolean)" does not exist`, and a non-zero exit.

It is **not** `relation "public.commission_accrual" does not exist`, and the reason is worth knowing before you read the failure: `has_function_privilege` parses its second argument as a `regprocedure`, so a missing function makes it **raise** rather than return false. Case A therefore aborts the block before anything reaches the table. The same trap makes a `has_function_privilege` assertion useless as a "this is not granted" check when the function might legitimately be absent — here it is exactly what we want, because in the green phase the function must exist and must be ungranted.

- [ ] **Step 3: Write the migration**

Create `supabase/migrations/0109_salesperson_and_commission.sql`:

```sql
-- 0109_salesperson_and_commission.sql
--
-- ADR-0055 §2.5 — the salesperson is a MUTABLE ASSIGNMENT over an IMMUTABLE
-- LEDGER. organisation.salesperson_account_id is current state; commission
-- accruals are history, each recording the revenue and the rate at the time it
-- was computed, so a later rate change or reassignment can never rewrite them.

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'salesperson_state'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.salesperson_state as enum ('active', 'inactive');
  end if;
end $$;

create table if not exists public.salesperson (
    account_id           uuid primary key references public.account (id) on delete cascade,
    default_rate_percent numeric(5,2) not null default 0,
    state                public.salesperson_state not null default 'active',
    created_at           timestamptz not null default now(),
    constraint salesperson_rate_range check (default_rate_percent >= 0 and default_rate_percent <= 100)
);

create table if not exists public.commission_accrual (
    id                    uuid primary key default gen_random_uuid(),
    organisation_id       uuid not null references public.organisation (id) on delete cascade,
    salesperson_account_id uuid not null references public.account (id) on delete restrict,
    period_start          date not null,
    period_end            date not null,
    -- Net of processor fees and AFTER the organisation discount, per ADR-0055.
    net_revenue           numeric(12,2) not null,
    -- The rate AT THE TIME. Never re-read from the salesperson row.
    rate_percent          numeric(5,2) not null,
    amount                numeric(12,2) not null,
    created_at            timestamptz not null default now(),
    constraint commission_accrual_period unique (organisation_id, period_start, period_end)
);

create index if not exists commission_accrual_salesperson_idx
    on public.commission_accrual (salesperson_account_id, period_start);

create table if not exists public.commission_payout (
    id                     uuid primary key default gen_random_uuid(),
    salesperson_account_id uuid not null references public.account (id) on delete restrict,
    period_covered         daterange not null,
    amount                 numeric(12,2) not null,
    paid_at                timestamptz,
    reference              text,
    method                 text,
    created_at             timestamptz not null default now()
);

alter table public.salesperson        enable row level security;
alter table public.commission_accrual enable row level security;
alter table public.commission_payout  enable row level security;
revoke all on public.salesperson        from anon, authenticated;
revoke all on public.commission_accrual from anon, authenticated;
revoke all on public.commission_payout  from anon, authenticated;

comment on table public.commission_accrual is
    'ADR-0055 §2.5 — immutable commission history. Records the rate and the revenue at the time; reassigning or removing a salesperson affects future periods only.';
```

- [ ] **Step 4: Write the operator-only functions**

Create `supabase/schema/functions/set_salesperson.sql`:

```sql
-- public.set_salesperson
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_salesperson(account_id, default_rate_percent, active)
-- OPERATOR ONLY — granted to NOBODY. Reachable with the service role and no
-- other way. Never self-serve: being a salesperson is a commercial arrangement.
-- Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.set_salesperson(
    p_account_id           uuid,
    p_default_rate_percent numeric,
    p_active               boolean default true
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_default_rate_percent < 0 or p_default_rate_percent > 100 then
        raise exception 'set_salesperson: rate must be between 0 and 100';
    end if;

    insert into public.salesperson (account_id, default_rate_percent, state)
    values (p_account_id, p_default_rate_percent,
            case when p_active then 'active' else 'inactive' end::public.salesperson_state)
    on conflict (account_id) do update
        set default_rate_percent = excluded.default_rate_percent,
            state                = excluded.state;
end;
$$;

comment on function public.set_salesperson(uuid, numeric, boolean) is
    'ADR-0055 — operator flags an account as a salesperson and sets its default rate. Granted to nobody; service role only.';

revoke all on function public.set_salesperson(uuid, numeric, boolean) from public, anon, authenticated;
```

Create `supabase/schema/functions/assign_organisation_salesperson.sql`:

```sql
-- public.assign_organisation_salesperson
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- assign_organisation_salesperson(organisation_id, account_id)
-- OPERATOR ONLY — granted to NOBODY. Points FUTURE accruals at a salesperson.
-- Passing NULL clears the assignment, after which the organisation accrues to
-- nobody. Never touches existing commission_accrual rows.
--
-- IT NEVER REPORTS SUCCESS FOR A WRITE THAT DID NOT HAPPEN. A bare UPDATE against
-- a mistyped or stale organisation id matches zero rows and returns void, which is
-- indistinguishable from success — and the organisation then goes on accruing to
-- whoever was assigned before, or to nobody. That is the same silent-fallback
-- defect set_organisation_role and remove_organisation_member were hardened
-- against, and credit_organisation_flow_pack — an operator-only function in this
-- same slice — already sets the standard by raising on an unknown organisation.
-- ---------------------------------------------------------------------------
create or replace function public.assign_organisation_salesperson(
    p_organisation_id uuid,
    p_account_id      uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_changed integer;
begin
    if p_account_id is not null
       and not exists (select 1 from public.salesperson s
                        where s.account_id = p_account_id and s.state = 'active') then
        raise exception 'assign_organisation_salesperson: % is not an active salesperson', p_account_id;
    end if;

    update public.organisation
       set salesperson_account_id = p_account_id
     where id = p_organisation_id;

    get diagnostics v_changed = row_count;
    if v_changed = 0 then
        raise exception 'assign_organisation_salesperson: organisation % does not exist', p_organisation_id;
    end if;
end;
$$;

comment on function public.assign_organisation_salesperson(uuid, uuid) is
    'ADR-0055 — operator points future accruals at a salesperson (NULL clears). Forward-only; never rewrites history. Raises on an unknown organisation rather than reporting success for a write that matched no rows.';

revoke all on function public.assign_organisation_salesperson(uuid, uuid) from public, anon, authenticated;
```

Create `supabase/schema/functions/set_organisation_discount.sql`:

```sql
-- public.set_organisation_discount
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_discount(organisation_id, discount_percent)
-- OPERATOR ONLY — granted to NOBODY. There is no published volume curve
-- (ADR-0055 §3); a discount is a negotiated field. Commission is computed AFTER
-- it, so a discount reduces the salesperson's share too.
--
-- IT NEVER REPORTS SUCCESS FOR A WRITE THAT DID NOT HAPPEN, and here the cost of
-- that is permanent. discount_percent is NOT NULL DEFAULT 0, so a zero-row update
-- silently leaves it at 0; accrue_organisation_commission then computes the period
-- on undiscounted revenue and writes ONE immutable ledger row per (organisation,
-- period). There is no update or delete path on commission_accrual anywhere in the
-- slice, and re-running the accrual after the operator fixes the discount returns
-- the existing stale row rather than correcting it. An over-accrual is forever.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_discount(
    p_organisation_id  uuid,
    p_discount_percent numeric
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_changed integer;
begin
    if p_discount_percent < 0 or p_discount_percent > 100 then
        raise exception 'set_organisation_discount: discount must be between 0 and 100';
    end if;

    update public.organisation
       set discount_percent = p_discount_percent
     where id = p_organisation_id;

    get diagnostics v_changed = row_count;
    if v_changed = 0 then
        raise exception 'set_organisation_discount: organisation % does not exist', p_organisation_id;
    end if;
end;
$$;

comment on function public.set_organisation_discount(uuid, numeric) is
    'ADR-0055 — operator sets a negotiated discount. Raises on an unknown organisation: a silent no-op here would be accrued against undiscounted revenue into an immutable ledger row that nothing can correct. Granted to nobody; service role only.';

revoke all on function public.set_organisation_discount(uuid, numeric) from public, anon, authenticated;
```

Create `supabase/schema/functions/accrue_organisation_commission.sql`:

```sql
-- public.accrue_organisation_commission
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- accrue_organisation_commission(org, period_start, period_end, net_revenue)
--   -> accrual id, or NULL when nobody is assigned
-- OPERATOR ONLY — granted to NOBODY. Writes ONE immutable ledger row per
-- (organisation, period), stamping the rate and the discounted revenue at the
-- time. Idempotent: re-running the same period returns the existing row rather
-- than double-paying.
-- p_net_revenue is revenue net of processor fees, BEFORE the organisation
-- discount; the discount is applied here so the ledger records what the
-- organisation was actually billed.
-- ---------------------------------------------------------------------------
create or replace function public.accrue_organisation_commission(
    p_organisation_id uuid,
    p_period_start    date,
    p_period_end      date,
    p_net_revenue     numeric
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_sales    uuid;
    v_discount numeric;
    v_rate     numeric;
    v_override numeric;
    v_billed   numeric;
    v_id       uuid;
begin
    select o.salesperson_account_id, o.discount_percent, o.commission_rate_override
      into v_sales, v_discount, v_override
      from public.organisation o where o.id = p_organisation_id;

    if v_sales is null then
        return null;   -- nobody assigned: accrues to nobody
    end if;

    select a.id into v_id
      from public.commission_accrual a
     where a.organisation_id = p_organisation_id
       and a.period_start = p_period_start
       and a.period_end = p_period_end;
    if v_id is not null then
        return v_id;   -- idempotent
    end if;

    v_rate := coalesce(v_override,
                       (select s.default_rate_percent from public.salesperson s
                         where s.account_id = v_sales));
    if v_rate is null then
        raise exception 'accrue_organisation_commission: no rate for salesperson %', v_sales;
    end if;

    v_billed := p_net_revenue * (1 - coalesce(v_discount, 0) / 100);

    insert into public.commission_accrual
        (organisation_id, salesperson_account_id, period_start, period_end,
         net_revenue, rate_percent, amount)
    values
        (p_organisation_id, v_sales, p_period_start, p_period_end,
         v_billed, v_rate, round(v_billed * v_rate / 100, 2))
    returning id into v_id;

    return v_id;
end;
$$;

comment on function public.accrue_organisation_commission(uuid, date, date, numeric) is
    'ADR-0055 §2.5 — writes one immutable commission accrual per organisation period, stamping the rate and discounted revenue at the time. Granted to nobody; service role only.';

revoke all on function public.accrue_organisation_commission(uuid, date, date, numeric) from public, anon, authenticated;
```

- [ ] **Step 5: Add the commission rate override column**

The organisation table from Task 1 does not yet carry the override. Append to `supabase/migrations/0109_salesperson_and_commission.sql`:

```sql
alter table public.organisation
    add column if not exists commission_rate_override numeric(5,2);

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'organisation_commission_override_range') then
    alter table public.organisation add constraint organisation_commission_override_range
        check (commission_rate_override is null
               or (commission_rate_override >= 0 and commission_rate_override <= 100));
  end if;
end $$;

comment on column public.organisation.commission_rate_override is
    'ADR-0055 §2.5 — per-organisation commission rate, overriding the salesperson default. NULL means use the default.';
```

- [ ] **Step 6: Register the four new function files in `supabase/config.toml`**

All four are `language plpgsql` and belong in the first group: `accrue_organisation_commission.sql`, `assign_organisation_salesperson.sql`, `set_organisation_discount.sql`, `set_salesperson.sql`. They are granted to nobody, which is an `EXECUTE` posture inside each file and nothing to do with this list; both apply paths apply them regardless.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`.

- [ ] **Step 7: Run the test to verify it passes**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

for m in 0104_organisation_foundation 0105_organisation_invitation \
         0106_organisation_owned_seats 0107_organisation_flow_pool \
         0108_organisation_sponsored_receive 0109_salesperson_and_commission; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "supabase/migrations/${m}.sql"
done
files=(); while IFS= read -r l; do files+=("$l"); done < <(python3 scripts/sql_functions.py apply-order)
for f in "${files[@]}"; do
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "CANONICAL APPLY FAILED: $f"; exit 1; }
done
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0109_salesperson_and_commission.test.sql
```
Expected: PASS, ending with `NOTICE: 0109 salesperson and commission: all assertions passed` and `ROLLBACK`, exit 0.

- [ ] **Step 8: Commit**

```bash
git add supabase/config.toml supabase/migrations/0109_salesperson_and_commission.sql supabase/schema/functions/set_salesperson.sql supabase/schema/functions/assign_organisation_salesperson.sql supabase/schema/functions/set_organisation_discount.sql supabase/schema/functions/accrue_organisation_commission.sql supabase/tests/0109_salesperson_and_commission.test.sql
git commit -m "feat(org): salesperson flag, operator discount, and the immutable commission ledger"
```

---

### Task 7: Full-suite regression and advisor check

**Files:**
- Test: every file in `supabase/tests/`

**Interfaces:**
- Consumes: everything from Tasks 1 to 6.
- Produces: no new code. This task is the gate that says slice 1 did not break the product it was added to.

Relaxing `owner_id` on two tables and rewriting `is_licence_owner`, `_licence_applies_to_click`, `_flow_debit`, `publish_stream_blob`, `assign_licence`, `revoke_licence`, `transfer_licence`, `propose_capture` and `remove_organisation_member` touches paths that existing features depend on — including the capture-licence rule, the photographer offer, the publish path and every seat operation in the product. That is the whole reason this is its own task with its own reviewer gate.

- [ ] **Step 1: Rebuild the database from zero and apply every migration cleanly**

Run the **cold rebuild** block from Global Constraints in full. It destroys the local volume, so warn first.

Expected: `Applied 105 migrations from zero.` (99 existing plus this slice's six) and `Applied 176 canonical function files (ADR-0050 apply-order).`, exit 0 — that is, migrations 0001 to 0109 apply with no error. If the migration count is not 105, a file is missing or an ordinal collided; stop and check `python3 scripts/check-migration-ordinals.py` before going further.

The function count is 147 existing plus **29** new, and the 29 break down per task so a shortfall names its own culprit: Task 1 two (`is_organisation_admin`, `create_organisation`), Task 2 nine (the five invitation RPCs plus `set_organisation_role`, `remove_organisation_member`, `reinstate_organisation_member`, `list_organisation_members`), Task 3 two (`sync_organisation_subscription`, `list_organisation_seats`), Task 4 eight (`_flow_pool_for_publisher`, `_organisation_flow_bundled_gb`, `_organisation_flow_pack_available`, `_organisation_flow_reconcile_exhaustion`, `_organisation_flow_grace_window`, `_organisation_flow_admits_publish`, `get_organisation_flow_pool`, `credit_organisation_flow_pack`), Task 5 four (`_enqueue_account_notice`, `_release_sponsored_receive`, `sponsor_stream_seat`, `withdraw_stream_sponsorship`), Task 6 four. **Nine** further files are modified in place and add nothing to the count: `is_licence_owner`, `_licence_applies_to_click`, `_flow_debit`, `publish_stream_blob`, `assign_licence`, `revoke_licence`, `transfer_licence`, `propose_capture` and `remove_organisation_member` — the last of which is written in Task 2 and rebuilt in Task 5, so it counts once as new and once as modified.

- [ ] **Step 2: Run every test in the suite, and fail loudly**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"

fail=0
for f in supabase/tests/*.test.sql; do
  echo "--- $f"
  if ! out="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$f" 2>&1)"; then
    echo "FAILED: $f"
    echo "$out" | tail -20
    fail=1
  fi
done
if [ "$fail" -ne 0 ]; then
  echo "SUITE FAILED"
  exit 1
fi
echo "SUITE GREEN"
```
Expected: `SUITE GREEN` and exit 0 — 35 files (29 existing plus this slice's six).

`-v ON_ERROR_STOP=1` is what makes this loop mean anything. Without it, a failed `plpgsql` `assert` aborts the transaction but the trailing `rollback` succeeds, `psql` exits **0**, and the loop reports green while asserting nothing. Capturing output, echoing `FAILED:`, setting the flag and exiting non-zero is the second half: a loop that only prints a failure is invisible to CI.

- [ ] **Step 3: Assert every new function pins its search path and none is over-granted**

```bash
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 -c "
select p.proname,
       p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_can_execute
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and (p.proname like '%organisation%'
        or p.proname in ('sponsor_stream_seat','withdraw_stream_sponsorship',
                         'set_salesperson','_flow_pool_for_publisher','_flow_debit',
                         'is_licence_owner','_licence_applies_to_click',
                         '_enqueue_account_notice','_release_sponsored_receive',
                         'assign_licence','revoke_licence','transfer_licence',
                         'propose_capture','publish_stream_blob'))
 order by p.proname;"
```
Expected: every row's `proconfig` contains a `search_path` entry (never NULL), and `authenticated_can_execute` is **false** for all **fifteen** internal and operator-only functions: `set_salesperson`, `set_organisation_discount`, `assign_organisation_salesperson`, `accrue_organisation_commission`, `credit_organisation_flow_pack`, `_flow_debit`, `_flow_pool_for_publisher`, `_organisation_flow_bundled_gb`, `_organisation_flow_pack_available`, `_organisation_flow_reconcile_exhaustion`, `_organisation_flow_grace_window`, `_organisation_flow_admits_publish`, `_licence_applies_to_click`, `_enqueue_account_notice` and `_release_sponsored_receive`. `_organisation_flow_grace_window` is the one of the fifteen that is not `security definer` — it is a constant with no table access — but it pins `search_path` like the rest, so this check needs no exception for it. Any other row may be true — `propose_capture`, `publish_stream_blob`, `get_organisation_flow_pool`, `reinstate_organisation_member` and the rest of the client RPC surface are `authenticated`-only by design.

The `p.proname like '%organisation%'` wildcard is what pulls in `reinstate_organisation_member`, `create_organisation`, `is_organisation_admin`, every invitation and membership RPC, `sync_organisation_subscription`, `list_organisation_seats`, the seven `%organisation_flow%` functions, `assign_organisation_salesperson`, `set_organisation_discount` and `accrue_organisation_commission` without listing them one by one; the explicit list is only for the functions whose names do not contain "organisation".

The `0029_authenticated_security_definer_function_executable` advisor will keep firing on the new RPCs. That is the intended posture — deny-all tables plus `EXECUTE`-only `SECURITY DEFINER` functions — and is not a defect.

- [ ] **Step 4: Verify no function was changed by a migration, and every new file is registered**

```bash
grep -lE "create or replace function" supabase/migrations/010[4-9]_*.sql
```
Expected: no output. ADR-0050 requires every function change to live in `supabase/schema/functions/`.

```bash
python3 scripts/check-migration-ordinals.py
```
Expected: exit 0, with only the allowlisted `0065` pair reported. This slice's ordinals are 0104 to 0109 and none of them may collide.

```bash
for f in $(git diff --name-only origin/staging...HEAD -- supabase/schema/functions/); do
  b=$(basename "$f")
  grep -q "$b" supabase/config.toml || echo "UNREGISTERED: $b"
done
```
Expected: no line beginning with `UNREGISTERED:`. An unregistered function file is invisible to the CLI seed path and to the deploy.

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```
Expected: `IN SYNC`. This is the stronger check of the two — `config.toml` and `apply-order` must stay byte-order-identical, because CI applies the function set through `apply-order` and the CLI applies it through `config.toml`.

- [ ] **Step 5: Commit**

```bash
git commit --allow-empty -m "test(org): full suite green after organisation slice 1"
```

---

### Task 8: Amend the documents this work supersedes

**Files:** (all paths below are inside the ephemeral `origin/main` worktree cut in Step 1, not in this checkout)
- Modify: `docs/adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md`
- Modify: `docs/organisation-portal-slice-1-design.md`
- Modify: `docs/organisation-portal-slice-1-plan.md`
- Modify: `docs/data-model.md` (section 6)
- Modify: `docs/myClick_founding_brief.md` (sections 5 and 14)
- Modify: `docs/library/library.json`, and regenerate `docs/library/index.html`

**Interfaces:**
- Consumes: the shipped schema from Tasks 1 to 6.
- Produces: documentation matching the code.

**These are documents, so every edit in this task happens in a worktree cut from `origin/main` — not in this one.** That is not a style preference, it is the only way the task can run at all. The checkout you have been working in is on `feat/org-portal`, whose `docs/` tree differs from `main` by **282 files** and which does not contain `docs/adr/0055-...md` at all (`ls docs/adr/ | grep 0055` returns nothing here). Editing `docs/` here and running `git add docs/ && git push origin HEAD:main` would either fail on a missing file or push 282 unrelated files onto `main`. Step 1 below cuts the worktree first; every later step runs inside it.

- [ ] **Step 1: Cut an ephemeral worktree from `origin/main`**

```bash
set -euo pipefail

REPO=/Users/chm/dev/myclick-org-portal      # this checkout, on feat/org-portal
WT=/tmp/mc-org-portal-docs                  # the ephemeral docs worktree

git -C "$REPO" fetch origin main
git -C "$REPO" worktree remove --force "$WT" 2>/dev/null || true
rm -rf "$WT"
git -C "$REPO" worktree prune

# --detach with an EXPLICIT origin/main. Never `git worktree add "$WT" main`:
# that resolves the STALE LOCAL branch ref, which in this repo is behind.
git -C "$REPO" worktree add --detach "$WT" origin/main

# Refuse to edit anything until the worktree is demonstrably the right tree.
test -f "$WT/docs/adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md" \
  || { echo "ADR-0055 missing: this is not origin/main. Refusing to continue."; exit 1; }
test -f "$WT/scripts/build-library.py" \
  || { echo "build-library.py missing: this is not origin/main. Refusing to continue."; exit 1; }
echo "Docs worktree ready at $WT ($(git -C "$WT" rev-parse --short HEAD))"
```
Expected: `Docs worktree ready at /tmp/mc-org-portal-docs (<sha>)`, exit 0, and `git -C "$WT" status --short` clean. **Every path in Steps 2 to 7 is relative to `$WT`.**

- [ ] **Step 2: Correct ADR-0055 — all six stale claims, plus the nine founder decisions**

`$WT/docs/adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md` was written before the founder decisions and before the seat-return hole was found. Two of its claims were overturned, and each appears in **more than one place**. Fixing "the status paragraph and §2.3" leaves an ADR that still asserts both. All six locations, with the replacement for each, then a seventh edit carrying the 2026-07-28 decisions:

**(1) The status paragraph — the `org_sponsored` claim.**

Replace:

> ...and may **sponsor a parent's Streaming licence** through a new `org_sponsored` entitlement source — the first case in the system where one account's action writes another account's entitlement...

with:

> ...and may **sponsor a parent's Streaming licence** through the existing `school_sponsored` entitlement source — added by migration 0042 along with a `sponsoring_click_id` that was never used, so no new enum value is introduced and the only new column is a nullable `sponsoring_organisation_id`. It is the first case in the system where one account's action writes another account's entitlement...

Also amend the status line itself from `*Status: Accepted (2026-07-27).` to `*Status: Accepted (2026-07-27), amended 2026-07-27 after implementation (the sponsored-receive source already existed, the delivery gate does not change, the seat lifecycle does, organisation removal is terminal, and the lapse has no grace window) and again 2026-07-28 with the nine binding founder decisions in §2.6.`

Two dates, deliberately. The five corrections above came from reading the code on 2026-07-27; the founder decisions edit (7) adds are dated 2026-07-28 and the design document's own front matter says so. A status line reading "amended the same day" would date the whole amendment to the 27th and disagree with the design being pushed in the same commit — and it would describe an amendment that does not include the part a reader most needs to find.

**(2) §2.2 — the seat lifecycle claim.**

Replace:

> The existing assign, accept, revoke and transfer functions carry the whole lifecycle; only the ownership predicate changes, to admit an organisation admin acting for a licence their organisation owns.

with:

> The ownership predicate widens, to admit an organisation admin acting for a licence their organisation owns — but that is not the only change, and an earlier draft of this ADR was wrong to say it was. Once a seat can fund a **receive** entitlement, every path that frees or re-points one has to release the entitlement riding on it, and none of them did: there is no trigger on `licence`, and the delivery gate's predicate reads entitlement `status` alone. **Six** functions write `licence.assignee_id` on an existing row — `assign_licence`, `revoke_licence`, `transfer_licence`, `propose_capture`, the new `withdraw_stream_sponsorship` and `remove_organisation_member`, which sweeps every organisation seat a removed account held — and all six now route through one shared release helper. `propose_capture`, `assign_licence` and `transfer_licence` additionally **refuse** a `streaming` seat outright: a receive-only seat is not a capture licence, and handing one out through a path that writes only `assignee_id` bills the organisation for a seat that funds nothing. The capture-licence predicate gains the matching requirement, `product = 'photographer'` on its paid arm, without which a sponsored parent could self-grant capture in every Click they belong to and buy the R99 role for R49.

**(3) §2.3 — the metering claim.**

Replace:

> The delivery meter, which ticks in `fetch_stream_blob_ciphertext` once per recipient per photo, must first resolve **which** pool to debit: an organisation's pool when the publisher holds an active organisation-owned photographer seat, otherwise their personal or household allowance as now. This is the only hot-path change in the design and the one most able to do damage, since it either bills the wrong party or fails to bill at all.

with:

> The meter still ticks in `fetch_stream_blob_ciphertext` once per recipient per photo, but **that function is not edited.** Migration 0076 already routes the tick through `_flow_debit(account, bytes)`, a deliberately stable seam whose own comment says the pricing implementation can back it without touching the hot path. Pool resolution therefore lands inside `_flow_debit`: an organisation's pool when the publisher holds an organisation-owned photographer seat, otherwise their personal or household allowance exactly as now. The change that this ADR's first draft called the most dangerous item in the design is not made at all.

**(4) §2.4 — two separate claims in one section.**

*(4a)* Replace:

> `stream_entitlement.source` gains `org_sponsored`, with the sponsoring organisation recorded.

with:

> `stream_entitlement.source` already carries `school_sponsored` — migration 0042 added it, alongside a `sponsoring_click_id` that was never used. No enum value is added. The only new column is a nullable `sponsoring_organisation_id`, because sponsorship is organisation-level rather than Click-level; `sponsoring_click_id` stays unused.

*(4b)* Replace:

> When sponsorship ends the entitlement falls back down that list, lapsing after a grace window with honest copy, and photos already downloaded remain the parent's — the forward-only rule stated everywhere else.

with:

> When sponsorship ends the entitlement falls back down that list **immediately**. There is no grace window and no in-app prompt: founder decision, 2026-07-27, the lapse is **silent in the app** — nothing that turns a school's administrative act into an interruption the parent has to dismiss — but a notice is **owed** to them by email, naming the organisation and who did it. Slice 1 writes that owed row into `account_notice_delivery` at the moment the seat is freed, and only when something actually lapsed; slice 2's email delivery drains it. Photos already downloaded remain the parent's — the forward-only rule stated everywhere else.

**(5) §4 Consequences — the delivery-gate bullet.**

Replace:

> - **The delivery gate becomes pool-aware**, adding the first billing branch to the hot path of every photo delivery.

with:

> - **The Flow debit becomes pool-aware and the delivery gate does not change.** Resolution lands inside `_flow_debit`, the seam migration 0076 already created for exactly this; `fetch_stream_blob_ciphertext` is untouched and no billing branch is added to the hot path.
> - **A seat and the entitlement it funds can no longer drift apart.** Six functions re-point `licence.assignee_id` — `assign_licence`, `revoke_licence`, `transfer_licence`, `propose_capture`, `withdraw_stream_sponsorship` and `remove_organisation_member` — and all six release through one helper; a seventh writer added later that forgets it is the residual risk, and it is a review rule rather than something the schema enforces.
> - **Organisation removal is terminal, and it does not merely free the seat — it keeps it free.** A removed member cannot rejoin on any invitation, however fresh, mirroring `join_click`. Readmission is a named admin act that restores the account as a plain `member`, so a removed admin cannot recover governance by being let back in. Removal returns every seat the account held, and sponsoring or seating anybody requires an active organisation membership, so a removed account cannot be re-seated through either of those paths until an administrator reinstates it by name.

**(6) §5 Relates to — the ADR-0016 line.**

Replace:

> - **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the receive subscription that sponsorship funds, and the blind relay whose gate now resolves a pool.

with:

> - **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the receive subscription that sponsorship funds. Its blind relay is **unchanged**: pool resolution happens one layer below the gate, inside `_flow_debit`, so `fetch_stream_blob_ciphertext` is not edited.

Finally, add the terminal-removal decision to §2.1, whose membership paragraph currently stops at "Belonging to an organisation is not the same as holding a seat." Append:

> Membership has two states, `active` and `removed`, and **`removed` is terminal**: a removed account cannot rejoin by presenting an invitation, however recently minted. That mirrors `join_click`, where an admin-removed member likewise stays removed for every token. Readmission is `reinstate_organisation_member`, an admin-gated act that restores the account as a plain `member` whatever role it held at removal — removal deliberately does not reset `role`, so without that normalisation a removed admin would recover full seat and sponsorship control on readmission. Readmission does **not** reset `joined_at`, which records original tenure, and it does **not** return the seats: a readmitted member is re-seated deliberately, through the same grants everybody else goes through. **Removal itself returns every seat the account held from that organisation** and releases any sponsorship riding on one, so a school never keeps paying for somebody it has removed.

**(7) A new §2.6 — the founder decisions of 2026-07-28.** The ADR predates all nine. Add them as a section after §2.5, worded as decisions rather than as implementation notes. D9 — the prepaid Flow Expansion Pack living on its own per-organisation row rather than on the monthly period row — belongs in that section with the rest, because it is the one that changes a table the ADR describes.

**Write it as a real heading at the same level §2.5 uses (`###`), not as bold body text**, and add the matching line to the ADR's table of contents immediately after the 2.5 entry:

```markdown
   - [2.6 Decisions taken on implementation (2026-07-28)](#26-decisions-taken-on-implementation-2026-07-28)
```

The TOC edit is not optional tidying. `CLAUDE.md` requires every markdown document to open with a TOC of anchor-linked headings, this is the one section carrying all nine binding decisions, and a bold line inside a blockquote generates no anchor at all — so getting the heading level wrong would leave the TOC entry pointing at nothing. Step 8's verification greps for both the heading text and the anchor.

The section itself:

> ### 2.6 Decisions taken on implementation (2026-07-28)
>
> Nine questions surfaced while the implementation plan was being reviewed, each of which the design could not settle on its own.
>
> 1. **Removal frees the seat and releases the sponsorship.** Removing an organisation member unassigns every organisation licence assigned to that account — a streaming seat through the sponsorship release path, a photographer seat straight back to the pool. The alternative, leaving the seat and requiring a separate revoke, means a school keeps paying for somebody it removed while that person keeps receiving every photo.
> 2. **Withdrawing a sponsorship restores the pre-sponsorship state; it never asserts `lapsed`.** `lapsed` is strictly below where an untouched parent sits — the delivery predicate admits an account with no entitlement row at all, and admits `none` with no trial started, but denies `lapsed` — so a term of sponsorship would otherwise have permanently burnt a free trial the parent held before the school touched them. The entitlement therefore records what it was before sponsorship overwrote it, and restores to the latent state, to a still-live trial, or to `lapsed` only when the trial has genuinely expired.
> 3. **Two organisations may sponsor the same parent.** Siblings at different schools is ordinary. The entitlement is one row per account, so the release path is not organisation-scoped: any still-assigned streaming seat, from any organisation, keeps the entitlement alive, and the recorded sponsor is re-pointed at whichever organisation is still paying.
> 4. **Cancelling assigned seats raises.** Reconciling an organisation's seat count below the number still assigned is refused, naming the product and how many must be withdrawn first, rather than silently under-deleting and leaving funded entitlements live against a subscription that no longer pays for them.
> 5. **Reinstatement returns a plain member and does not reset the join date.** `joined_at` is original tenure, so a readmitted member does not sort as a fresh joiner. `admin` is never restored automatically.
> 6. **The organisation Flow pool ships whole, with its overflow behaviour enforced.** The monthly pool row carries its period window, the seat bundle of 200 GB per assigned photographer seat, the consumption, and the instant the allowance was first crossed — that month's usage and that month's allowance, and nothing that outlives the month (see decision 9). ADR-0042 §2.5's **seven-day grace window and publishing pause are wired into `publish_stream_blob`**, not merely modelled: once the grace window has run out, a *new* publish is refused. Capture keeps working, published photos stay live, personal publishers are unaffected, and an idempotent republish of an already-published blob is never turned into an error. The **80% and 90% warnings get their denominator here and a computed state on the pool read (`warning`, `critical`), but slice 1 sends them to nobody** — there is no portal UI and no email provider — so a school can reach the pause without having been warned first. Delivering the warnings belongs to the slice that adds the portal and the email channel, and saying they are "wired" today would overstate what ships.
> 7. **A suspended organisation loses its write surface immediately; sweeping its live sponsorships is deferred.** `organisation.state` is now part of `is_organisation_admin`, so a suspended or closed organisation instantly loses seat minting, sponsoring, withdrawal, governance, invitations, the subscription reconcile and every seat operation — one predicate, no second code path — and its admin reads return empty. What is deliberately not built is a `suspend_organisation` RPC and a sweep of the organisation's live streaming seats; suspension only becomes meaningful once a processor can report a failed payment, so both belong to the payments slice. The accepted exposure until then, stated rather than discovered: **a suspended school's already-sponsored parents keep receiving, and its seated photographers keep publishing against its Flow pool**, because both follow the assigned seat and nothing frees a seat on a state change. The exposure cannot grow, since nothing further can be sponsored, seated or bought. Unwinding it before that slice ships means returning the organisation to active, withdrawing the seats and suspending it again — the predicate that removes the write surface removes the remedy with it, which is the argument for putting the sweep inside the suspension act.
> 8. **A seat or sponsorship target must hold an active organisation membership.** `sponsor_stream_seat` and the organisation arm of `assign_licence` require an active `organisation_membership` row for that organisation, which is what turns decision 1 from a one-shot sweep into an invariant: removal frees the seats and keeps them free until an administrator reinstates the account by name. The personal arm of `assign_licence` has no organisation and is untouched.
> 9. **The prepaid Flow Expansion Pack lives on its own per-organisation row, not on the monthly pool row.** A pack has a roughly twelve-month runway of its own; the pool row above is keyed on a calendar month, so a pack stored there was destroyed at the first month boundary after it was bought — the next delivery minted a fresh row with a zero balance and no expiry, and a school that bought 20 GB on 20 August silently lost the remainder on 1 September. `organisation_flow_pack` is therefore keyed on the organisation alone and holds `balance_gb`, `expires_at` and `charged_from`. The balance is drawn down only after the seat bundle is spent, by arithmetic over the period rows' overflow rather than by a second ledger that could drift from the byte counters. Each credit **settles** rather than accumulates: the new balance is what was still live plus what was just bought, and `charged_from` re-anchors to the current month, so a lapsed balance is never resurrected and over-draw from a month that **closed** before the credit is never charged against a later purchase. Over-draw in the month of the credit itself is deliberately **not** written off — a top-up settles what the school has already over-spent this month before it adds headroom, so a 200 GB bundle that has drawn 230 GB against a 20 GB pack leaves 10 GB of runway when another 20 GB is bought, publishing readmitted. That is the same arithmetic as a first pack bought mid-month, and forgiving it would make the same consumption free or charged according to nothing but a calendar boundary. Seeding the balance forward into each new monthly row was the alternative and was rejected: it makes every monthly row a copy of a fact that belongs to the organisation, and a copy is a thing that can drift.

- [ ] **Step 3: Carry the amended design document and plan across, then verify them**

Both `docs/organisation-portal-slice-1-design.md` and `docs/organisation-portal-slice-1-plan.md` are tracked on `main` and were amended in **this** checkout while the slice was being planned — for §4.2, §4.3, §4.5, §5, §8 and §11 on 2026-07-27, and again for the terminal-removal and `propose_capture` decisions. The copies sitting in the fresh worktree are the pre-amendment versions, so this is a copy, not a fresh edit:

```bash
set -euo pipefail
REPO=/Users/chm/dev/myclick-org-portal
WT=/tmp/mc-org-portal-docs

cp "$REPO/docs/organisation-portal-slice-1-design.md" "$WT/docs/organisation-portal-slice-1-design.md"
cp "$REPO/docs/organisation-portal-slice-1-plan.md"   "$WT/docs/organisation-portal-slice-1-plan.md"
git -C "$WT" status --short -- docs/
```
Expected: two `M` lines and nothing else from that `status`.

Then read `$WT/docs/organisation-portal-slice-1-design.md` and confirm each of the following reads true of what actually shipped. Fix it in **both** copies if not — the two must not diverge. **The list below is the whole checklist, and it names §2, §4.1, §4.4 and §4.6 deliberately**: an earlier version covered §3, §4.3, §4.5, §5, §6, §9, §10 and §11 and skipped those four, and Step 8's grep guard had no phrase matching any of them, so a worker could follow the checklist faithfully, get a green light, and push a design that contradicted the ADR being pushed in the same commit — or one that asserted a role restriction the shipped grant does not implement.

- **§2's reuse table** says `fetch_stream_blob_ciphertext` is **unchanged** and that pool resolution lands one layer below, inside `_flow_debit` — not that the gate "gains pool resolution". Its `sync_subscription` row also records that the organisation sibling **raises** rather than under-deleting when the requested count is below the assigned count.
- **§2's `stream_entitlement` row** lists all four values of `stream_entitlement_source` — `own_subscription`, `family_shared`, `trial`, `school_sponsored` — and says plainly that **no source is added**: `school_sponsored` already exists from migration 0042, and the only new columns are `sponsoring_organisation_id` and the `pre_sponsorship` pair. It must not say the enum "gains" anything, which is the exact claim Step 2 above deletes from the ADR in this same commit. Its `_stream_entitlement_admits` row says "the sponsored source", not "the new source".
- §3 carries decisions 11 (terminal removal) and 12 (a receive-only seat is never offerable as a capture licence), **and** decisions 13 to 21, the nine founder decisions of 2026-07-28.
- §4.2 says `joined_at` is original tenure and that reinstatement does not reset it.
- §4.3 names **six** seat re-point paths including `propose_capture` and `remove_organisation_member`; says a streaming seat is refused by `propose_capture`, `assign_licence` and `transfer_licence` alike; enumerates the read-only functions completely rather than stopping at two; carries the **seat-deleting** category as a fourth kind so `sync_organisation_subscription` is accounted for, and says the completeness sentence covers **sixteen** functions rather than fifteen; states the active-membership requirement on `sponsor_stream_seat` and the organisation arm of `assign_licence`, **under the organisation row lock**; and does not claim any of the four original seat functions needs no behavioural change.
- **§4.4's table** lists the columns that were actually built on the **period** row — `organisation_id`, `period_start`, `period_end`, `bytes_used`, `consumed_gb`, `bundled_gb`, `exhausted_at` — and carries a **second table for `organisation_flow_pack`** (`organisation_id`, `balance_gb`, `expires_at`, `charged_from`), stating that the prepaid pack is **one row per organisation and not per month** because its runway is roughly twelve months and a pack on the monthly row died at every calendar-month boundary. It names `pack_balance_gb` as the **gauge's** remaining-balance field rather than a stored column. It states the seven-day grace window explicitly, and says plainly what slice 1 enforces: the **grace window and the pause** are wired into `publish_stream_blob`, and the 80/90% warnings ship as a computed state with **no delivery channel**. It also states the top-up rule at its real width — over-draw is written off only for months that **closed** before the credit, and the credit's own month is settled by the top-up rather than forgiven — and carries the paragraph of user-facing copy that consequence owes, so a 20 GB purchase that moves the gauge by 10 is explained before it is bought rather than after.
- §4.5 says `school_sponsored` already exists and only `sponsoring_organisation_id` and the two snapshot columns are new; says the lapse is silent in-app with an email notice owed, with **no grace window**; says withdrawal **restores** the pre-sponsorship state rather than lapsing; says two organisations may sponsor the same parent; and records the **suspension deferral** explicitly — what a suspended organisation loses immediately, what is not built, which slice owns it, and that a suspended school's already-sponsored parents keep receiving until it ships.
- **§4.6, §4.1's `created_by` row and §5's "Opening an organisation" paragraph** all say the same true thing: opening an organisation is **self-scoped and open to any authenticated account**. `create_organisation` is granted to `authenticated` and is explicitly not gated on the salesperson flag (Task 1, Step 5), the caller becomes the organisation's first active admin by construction, and **the salesperson flag carries no privileged act at all in slice 1** — it records who is credited, through `created_by` and `salesperson_account_id`. None of the three may present creating an organisation as a salesperson or operator privilege. The SQL is right and is not to be changed to match the older prose.
- §5 says removal is terminal on every token, names `reinstate_organisation_member` as the only way back restoring the account as `member` without resetting `joined_at`, and says removal returns every seat and releases the sponsorship.
- §6 says `_flow_debit` is the seam and `fetch_stream_blob_ciphertext` is untouched, and names the one place a billing decision *is* now taken on a write path: `publish_stream_blob`'s overflow pause.
- §10 carries the sponsorship-write risk and the seat/entitlement-drift risk, and does **not** carry a delivery-gate risk.
- §11 names migration ordinals 0104 to 0109.
- §9's ADR-0055 bullet is rewritten to past tense — the amendment landed in Step 2 of this task, so it is no longer owed. Say what changed, not what is outstanding.

- [ ] **Step 4: Add the organisation entities to the data model**

In `$WT/docs/data-model.md` §6, after the existing `Subscription` and `Licence` table, add a row for `Organisation`, `OrganisationMembership`, `OrganisationInvitation`, `OrganisationFlowPeriod`, `OrganisationFlowPack`, `Salesperson`, `CommissionAccrual` and `AccountNoticeDelivery`, each with its purpose and key fields, plus a sentence stating that these sit outside the encryption boundary and carry no key and no ciphertext. Note on `OrganisationFlowPack` that it is keyed on the organisation alone, deliberately not on a period, because the prepaid runway outlives the month. Note in the `Licence` row that `product` (`photographer` / `streaming`) is orthogonal to `kind`, and that only `photographer` confers capture.

- [ ] **Step 5: Rewrite founding brief §5**

In `$WT/docs/myClick_founding_brief.md`, replace the paragraph asserting that a school's install "is just one Apple ID with the app installed on the marketing iPad" and that it "doesn't need special infrastructure, special pricing, or special engineering". The replacement states that a school registers an organisation, buys photographer and streaming seats in bulk under one web payment relationship, assigns them to staff and optionally to parents, shares one Flow pool, and is served by a salesperson who earns a recurring share. Keep the workflow-replacement pitch and the Mode B argument, which are unaffected.

- [ ] **Step 6: Rebase the §14 revenue projection**

Recompute the projection off the ADR-0042 prices: R99 per photographer seat per month, R49 per streaming seat, Flow Expansion Packs at R0.50/GB, less any negotiated organisation discount, less the salesperson commission share. State the assumptions inline so the arithmetic can be re-checked.

- [ ] **Step 7: Refresh the Library entries and rebuild**

Both documents are **already** in `$WT/docs/library/library.json` under "Specs & plans", so nothing is added and the document count does **not** change — it stays at 216. What is stale is the plan's description, which still reads "Eight TDD tasks across migrations 0099-0103". Replace that entry's `desc` with:

```json
          "desc": "Eight TDD tasks across migrations 0104-0109: organisation and membership, token invitations with terminal removal and admin-gated reinstatement, org-owned seats with a product axis, the whole shared Flow pool with a prepaid Expansion Pack on its own per-organisation row and ADR-0042's overflow pause wired into publish, sponsored receive with a single restoring seat-release helper across all six re-point paths, and the immutable commission ledger. Opens with seven corrections to the design found by reading the code, and nine binding founder decisions taken at the third, fourth and fifth review gates."
```

Then rebuild:

```bash
cd /tmp/mc-org-portal-docs
python3 scripts/build-library.py
```
Expected: `Built docs/library/index.html  (216 documents, ... KB)`, exit 0, and **no** `! MISSING source, skipped:` warning. The document count is the assertion — it must read **216**, because nothing is added here. The KB figure moves whenever any document changes and is not checked.

- [ ] **Step 8: Verify, then commit direct to main and remove the worktree**

The verification runs before the commit, and it is what this task previously lacked. It greps for every overturned claim in the two documents that carry them, and for every replacement that must now be present.

```bash
set -euo pipefail
WT=/tmp/mc-org-portal-docs
ADR="$WT/docs/adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md"
DES="$WT/docs/organisation-portal-slice-1-design.md"
PLN="$WT/docs/organisation-portal-slice-1-plan.md"
LIB="$WT/docs/library/library.json"

fail=0

# DOC-VERIFY BLOCK BEGIN
#
# EVERYTHING FROM THIS MARKER TO THE MATCHING END MARKER IS STRIPPED BEFORE THE
# PLAN IS SCANNED, AND THAT IS NOT AN OPTIMISATION — IT IS THE ONLY WAY THE PLAN
# CAN BE SCANNED AT ALL. This guard lives inside the plan, so the plan contains
# every phrase this guard searches for; grepping the raw file would match each
# phrase against the list that names it and report a failure for every one of
# them on a perfectly correct document. Stripping the guard's own block leaves
# the prose,
# the SQL and the test files, which is what the scan is actually about. The two
# markers are unique anchored lines and the sed pattern that removes them does
# not itself start at column zero, so the range is unambiguous.
#
# 1. No overturned claim survives anywhere. Each phrase is the narrowest string
#    that matches ONLY the stale wording. Three of them are narrowed deliberately:
#    the guard is 'lapsing after a grace window', not 'grace window' on its own,
#    because the Flow overflow grace window inherited from ADR-0042 is legitimate
#    and appears in both documents; it is 'the first billing branch to the hot
#    path', not 'becomes pool-aware', because the replacement wording says
#    "becomes pool-aware and the delivery gate does not change" and would flag
#    itself; and it is 'a change to the gate RPC', not 'the gate RPC', because the
#    replacement sentence names the gate RPC in order to say it is NOT changed.
#    Note also that the markdown bold in the stale bullet puts '**' between
#    'pool-aware' and the comma, so a phrase spanning them never matches.
#
#    'Gains pool resolution', 'a change to the gate RPC', 'are separate acts',
#    'bytes_used, updated_at' and 'Eight TDD tasks across migrations 0099' ARE THE
#    ONES THIS GUARD PREVIOUSLY LACKED. The design doc's section 2 reuse table and
#    section 6 both asserted the overturned delivery-gate change, its section 4.4
#    specified a Flow pool nobody had built, and its section 5 and the plan
#    disagreed about whether removal frees the seat — and NOT ONE of the original
#    seven phrases matched any of them, so all four could ship to main under a
#    green DOC VERIFY alongside an ADR saying the opposite.
#
#    THIS LIST IS THE DOCUMENT-ONLY HALF. Every phrase in it appears LEGITIMATELY
#    somewhere in the plan — Steps 2, 3 and 7 above quote the stale wording in order
#    to tell a worker what to replace, and 'bytes_used, updated_at' is a real column
#    list in _flow_debit's personal-period INSERT. Scanning the plan for these would
#    fire on the instructions that fix them, so the plan is scanned against the
#    second list below instead. 'amended the same day' is the status line that dated
#    the whole ADR amendment to 2026-07-27 while the section it introduces is dated
#    the 28th; the corrected text carries two dates.
#
#    'Gains a third source', 'the new source resolves to' and 'the only privileged
#    act the role carries' ARE THE THREE ADDED BY THE SEVENTH GATE, and they are the
#    reason this guard now reads the design's section 2 reuse table and its sections
#    4.1, 4.6 and 5 at all. The first two are section 2 still saying the entitlement
#    source enum gains a value for organisation sponsorship — the exact claim Step 2
#    above deletes from the ADR in the same commit, and false twice over, because
#    migration 0042 line 45 creates the type with FOUR values including
#    school_sponsored and nothing is added to it. The third is section 4.6 presenting
#    organisation creation as a salesperson privilege, while create_organisation is
#    granted to authenticated and is explicitly not gated on the flag; sections 4.1
#    and 5 carried the same claim in different words, and Step 3's checklist now
#    names all three. That gate proved the gap empirically rather than by reading:
#    stripping this block exactly as the scan below does and running every phrase in
#    both lists returned zero hits while all three sentences were still in the
#    documents, so DOC VERIFY would have reported GREEN with them shipping to main.
for phrase in \
  'org_sponsored' \
  'lapsing after a grace window' \
  'only the ownership predicate changes' \
  'the first billing branch to the hot path' \
  'gate now resolves a pool' \
  'does reinstate them' \
  '0099-0103' \
  'Gains pool resolution' \
  'a change to the gate RPC' \
  'are separate acts' \
  'bytes_used, updated_at' \
  'Eight TDD tasks across migrations 0099' \
  'amended the same day' \
  'Gains a third source' \
  'the new source resolves to' \
  'the only privileged act the role carries'; do
  if grep -Fq "$phrase" "$ADR" "$DES" "$LIB"; then
    echo "STALE CLAIM STILL PRESENT: $phrase"
    grep -Fn "$phrase" "$ADR" "$DES" "$LIB" || true
    fail=1
  fi
done

# 1b. THE COUNT AND ENUMERATION PHRASES, SCANNED ACROSS ALL FOUR FILES INCLUDING
#     THE PLAN. Every one of these is a number that has drifted at least once, and
#     the plan is where four of them drifted LAST — under a green DOC VERIFY,
#     because until now this guard never read the plan at all. That is the exact
#     failure mode the guard exists to prevent, reproduced in the one file it did
#     not scan.
#
#     'Five functions re-point' / 'Five functions write' are the ADR replacement
#     text still counting the release paths as five after D1 made
#     remove_organisation_member the sixth. 'a sixth writer added later' is the
#     residual-risk clause that was off by one for the same reason.
#     'six binding founder decisions' and 'Six further decisions' are the pre-D7/D8
#     counts in the design's front matter and section 3; the corrected text says
#     eight. 'assign_licence and propose_capture' is the FIVE-caller enumeration in
#     _release_sponsored_receive's own header, which disagreed with the SQL COMMENT
#     at the foot of the same file, with a lock note inside the same header block
#     and with the plan's invariant table — all three of which said six; the
#     corrected list ends '...propose_capture and remove_organisation_member'.
#     'all eleven other rebuilt' counted a rebuild set of twelve where the plan's
#     own Task 7 enumerates nine. '0 of 400 GB' is the illustration that
#     contradicted the ASSIGNED-seat rule and the plan's own case G.1. 'five locks'
#     is the assertion count that stopped matching the assertions actually written.
#     'pack_balance_gb numeric(12,2)' is the pack column on the MONTHLY period row,
#     which destroyed a prepaid pack at every calendar-month boundary, and
#     'credited to this period' is the design sentence that described it.
#
#     'Eight questions surfaced' and 'the prepaid Expansion Pack balance and its
#     expiry' ARE THE TWO ADDED BY THE SIXTH GATE, and they are the reason this
#     guard now reads the ADR for a count rather than only for presence. Step 2's
#     §2.6 blockquote shipped EIGHT numbered items under an "Eight questions"
#     preamble while the same step's edit (1), Step 3's checklist, this plan's own
#     D-section and design §9 all said nine — D9 was missing, and item 6 re-asserted
#     the prepaid pack sitting on the monthly pool row, which is the exact schema D9
#     overturned and which migration 0107 does not build. A worker following that
#     step verbatim would have pushed to main an ADR documenting the defect the
#     decision was taken to fix, under a green DOC VERIFY, because nothing in either
#     list matched either phrase and the ADR presence list below did not ask for the
#     pack table at all. Both phrases are now banned outright and
#     'organisation_flow_pack' is required of the ADR, so the eight-item wording
#     cannot ship green again.
#
#     'the other four writers' IS THE ONE ADDED BY THE SEVENTH GATE, and it is in
#     this list rather than the one above because it lives in the PLAN — inside the
#     propose_capture canonical header that Task 5 Step 9 writes verbatim into
#     supabase/schema/functions/propose_capture.sql, twelve lines after the same
#     header says "this is one of the six paths that re-point licence.assignee_id".
#     Four is the pre-D1 count from before remove_organisation_member became the
#     sixth; excluding propose_capture itself the correct number is five, and the
#     corrected line reads 'the other five re-point writers'. It is the same
#     off-by-one 'Five functions re-point' and 'a sixth writer added later' already
#     ban, in a phrasing neither of them matched — so it would have shipped a stale
#     writer count into a committed SQL file under a green DOC VERIFY.
PLN_SCAN="$(mktemp)"
sed '/^# DOC-VERIFY BLOCK BEGIN$/,/^# DOC-VERIFY BLOCK END$/d' "$PLN" > "$PLN_SCAN"
if ! grep -q 'organisation_flow_pack' "$PLN_SCAN"; then
  echo "PLAN SCAN COPY IS EMPTY OR MIS-STRIPPED: refusing to report it clean"; fail=1
fi
for phrase in \
  'Five functions re-point' \
  'Five functions write' \
  'a sixth writer added later' \
  'six binding founder decisions' \
  'Six further decisions' \
  'assign_licence and propose_capture' \
  'all eleven other rebuilt' \
  '0 of 400 GB' \
  'five locks' \
  'pack_balance_gb numeric(12,2)' \
  'credited to this period' \
  'Eight questions surfaced' \
  'the prepaid Expansion Pack balance and its expiry' \
  'the other four writers'; do
  if grep -Fq "$phrase" "$ADR" "$DES" "$LIB" "$PLN_SCAN"; then
    echo "STALE COUNT STILL PRESENT: $phrase"
    grep -Fn "$phrase" "$ADR" "$DES" "$LIB" "$PLN_SCAN" || true
    fail=1
  fi
done
rm -f "$PLN_SCAN"

# 2. Every replacement is actually there, in the ADR...
for phrase in \
  'school_sponsored' \
  '_flow_debit' \
  'account_notice_delivery' \
  'propose_capture' \
  'reinstate_organisation_member' \
  'remove_organisation_member' \
  'terminal' \
  'pre-sponsorship' \
  'organisation_flow_pack' \
  '### 2.6 Decisions taken on implementation (2026-07-28)' \
  '(#26-decisions-taken-on-implementation-2026-07-28)'; do
  grep -Fq "$phrase" "$ADR" || { echo "MISSING FROM ADR-0055: $phrase"; fail=1; }
done

#    'organisation_flow_pack' is the one added by the sixth gate. It is present only
#    if §2.6 actually carries decision 9 — no other edit in Step 2 names that table
#    — so it is what turns the nine-item requirement into something the guard can
#    check rather than something the checklist merely asserts. It was previously
#    required of the DESIGN but not of the ADR, which is how an eight-item §2.6
#    passed.

#    ...and in the design, which is where the previously-unguarded sections live.
#    Each of these is the narrowest string that can only be present if the
#    corresponding Step 3 checklist item was actually done.
for phrase in \
  'exhausted_at' \
  'pack_balance_gb' \
  'organisation_flow_pack' \
  'seven-day grace window' \
  'publish_stream_blob' \
  'is unchanged' \
  'pre_sponsorship_status' \
  'returns every seat' \
  'original tenure' \
  'suspended' \
  'active organisation membership' \
  'the payments slice' \
  'sixteen'; do
  grep -Fq "$phrase" "$DES" || { echo "MISSING FROM THE DESIGN: $phrase"; fail=1; }
done

#    'organisation_flow_pack' and 'sixteen' are the two added by the fifth gate:
#    the first is present only if section 4.4 records that the prepaid pack moved
#    off the monthly period row, and the second only if section 4.3's completeness
#    sentence was corrected from fifteen functions to the sixteen the grep actually
#    returns. 'pack_balance_gb' stays in the list and is still correct — it is now
#    the GAUGE's remaining-balance field rather than a stored column, and section
#    4.4 names it as such.
#
# DOC-VERIFY BLOCK END

# 3. The Library rebuilt and still holds both documents.
grep -Fq 'organisation-portal-slice-1-plan.md'   "$LIB" || { echo "plan missing from library.json"; fail=1; }
grep -Fq 'organisation-portal-slice-1-design.md' "$LIB" || { echo "design missing from library.json"; fail=1; }
python3 -c "import json;json.load(open('$LIB'))" || { echo "library.json is not valid JSON"; fail=1; }
test -f "$WT/docs/library/index.html" || { echo "index.html was not regenerated"; fail=1; }

# 4. The design and plan carried across in Step 3 have not drifted from the
#    checkout they came from. Two copies of a document on two branches is exactly
#    how a correction gets applied to one and lost from the other.
REPO=/Users/chm/dev/myclick-org-portal
for d in organisation-portal-slice-1-design.md organisation-portal-slice-1-plan.md; do
  diff -q "$REPO/docs/$d" "$WT/docs/$d" >/dev/null \
    || { echo "DIVERGED between the checkout and the docs worktree: $d"; fail=1; }
done

[ "$fail" -eq 0 ] || { echo "DOC VERIFY FAILED"; exit 1; }
echo "DOC VERIFY GREEN"
```
Expected: `DOC VERIFY GREEN` and exit 0. Any `STALE CLAIM STILL PRESENT:`, `STALE COUNT STILL PRESENT:` or `MISSING FROM ADR-0055:` line means an edit was missed; fix it and re-run before committing.

**The plan is scanned too, and that is new.** Until the fifth gate this guard read the ADR, the design and `library.json` and never the plan — so four counts drifted in the plan and shipped under a green `DOC VERIFY`: two function headers listed five callers of the release helper where three other places said six, the `publish_stream_blob` step counted a rebuild set of twelve where Task 7 enumerates nine, the Flow gauge illustrated an empty pool with a four-hundred-gigabyte figure that the plan's own case G.1 asserts is nought, and the lock subsection claimed five structural assertions where a dozen are written. A guard that cannot read the document it lives in catches nothing in that document; the strip-then-scan above is what lets it read that document without matching its own phrase list. Note that the phrases in list 1b are written so they can be searched for in the plan, which is why none of them is quoted verbatim in the prose outside the stripped block.

Then commit and clean up:

```bash
set -euo pipefail
REPO=/Users/chm/dev/myclick-org-portal
WT=/tmp/mc-org-portal-docs

git -C "$WT" add docs/
git -C "$WT" commit -m "docs(org): correct ADR-0055 in all six places, land the amended slice 1 design and plan, add the organisation entities to the data model, rewrite brief sections 5 and 14"
git -C "$WT" push origin HEAD:main

git -C "$REPO" worktree remove "$WT"
git -C "$REPO" worktree prune
git -C "$REPO" fetch origin main
```
Expected: the push reports `<old>..<new>  HEAD -> main`, `git worktree list` no longer contains `/tmp/mc-org-portal-docs`, and this checkout is still on `feat/org-portal` with nothing added to it (`git -C "$REPO" status --short` unchanged, `git -C "$REPO" rev-parse --abbrev-ref HEAD` prints `feat/org-portal`).
