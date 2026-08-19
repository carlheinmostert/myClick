-- 0134_click_server_visible_name.sql
--
-- A CLICK MAY CARRY A SERVER-VISIBLE NAME. Founder decision, 2026-08-18, recorded as ADR-0063
-- Decision 1 (accepted): the mission is protecting children's FACES from public access, not the name
-- of the container that organises them; and accepting portal-created Clicks already removed the name
-- from the end-to-end promise, because a console holds no group key and never will (ADR-0055 §2.1).
--
-- The spec landed first (ADR-0063 §3.5/§3.6 and PROTOCOL.md §5.1/§5.3/§5.6 are on main). This
-- migration implements the storage half of what those say, and nothing beyond it.
--
-- ===========================================================================
-- QUESTION 1 — DOES name_ciphertext STAY? YES, AND THE READABLE NAME IS A NEW FIELD BESIDE IT.
-- ===========================================================================
-- ADR-0063 §3.6, and the reasons hold up against the code:
--
--   1. REPLACEMENT IS NOT AVAILABLE FOR THE EXISTING POPULATION. The server cannot read
--      name_ciphertext, so removing it does not migrate a name — it deletes one, irrecoverably, for
--      every Click in existence.
--   2. REPLACEMENT WOULD GO WIDER THAN THE DECISION. Every family and peer Click is named on a
--      phone, and a phone seals what it writes. The decision is about Clicks named from a surface
--      that supplies a readable name; the storage must not quietly widen it to all Clicks.
--   3. IT IS ALSO LOAD-BEARING BEYOND DISPLAY. fetch_rotation_reseal_inputs (0031) returns
--      name_ciphertext so the rotating admin re-seals it under the new group key, and
--      rotate_group_key writes it back. A plaintext column is inert under rotation.
--
-- WHICH IS AUTHORITATIVE — PRECEDENCE, NOT SYNCHRONISATION. Where a readable name exists, it IS the
-- Click's name, on every surface. Where none exists, the sealed name is the Click's name, exactly as
-- today. That is the whole rule, and it is what stops the two disagreeing: a Click has exactly one
-- live name at all times, and which kind it is, is a visible property of the row
-- (name_server_visible_is_set) rather than a race between two writers. The alternative — keeping the
-- two in step on every write — was considered and rejected in ADR-0063 §3.6 point 4: a console can
-- only ever write the readable half, so a synchronisation rule would be one the console structurally
-- cannot obey.
--
-- The phone follows the same rule rather than a second one; ClickNameCache.resolveNames prefers the
-- readable name ahead of decrypting. That is not a later sprint — ADR-0063 §3.6 names it as landing
-- with this change, and it does.
--
-- ===========================================================================
-- FORWARD-ONLY, AND WHY THERE IS NO BACKFILL IN THIS FILE
-- ===========================================================================
-- Every Click that exists on the day this lands has name_server_visible = NULL, and there is NO
-- statement here that changes that. It is not a phased rollout; it is a fact about the cryptography
-- (ADR-0063 §3.5). The server has never held any Click's group key, so there is no migration, no
-- backfill and no support action that can turn an existing sealed name into a readable one.
--
-- AND THERE IS ONE PLAINTEXT SOURCE THAT LOOKS LIKE IT WOULD DO, WHICH MUST NOT BE USED.
-- click.name still holds the REAL name for every Click created before 0023 and never renamed since.
-- Migration 0024 deliberately left it there — it is the only copy the server can hand a member's
-- phone to re-seal — and closed the two non-member reads that were returning it. Those names were
-- typed by people who were told the server could not read them, and they belong to families and peer
-- groups who were never part of this decision. So:
--
--   * NO backfill from click.name into name_server_visible. Not now, not later, not "for
--     consistency". The question a future migration would have to answer first is who consented.
--   * NOTHING THAT READS name_server_visible MAY FALL BACK TO click.name. A fallback would surface
--     exactly that legacy plaintext under a field whose whole premise is that it is readable.
--     list_my_clicks.name_plaintext_for_backfill is NOT such a reader and is left byte-identical to
--     0024's version: it is the MEMBER-ONLY re-seal handle 0024 built, it is reached only through a
--     member-scoped RPC, and it has nothing to do with the new field.
--
-- ===========================================================================
-- MAKING "NO SERVER-VISIBLE NAME" LEGIBLE RATHER THAN BROKEN-LOOKING
-- ===========================================================================
-- NULL means "this Click has no server-visible name". The empty string, were it ever present, would
-- mean "this Click's server-visible name is the empty string". Those are different facts and a reader
-- must never have to guess which one it is holding — an administrator opening a console to a screen
-- of blanks is the expected first experience (ADR-0063 §3.5), and it has to be distinguishable from
-- a bug.
--
--   * Reads NEVER coalesce. list_my_clicks returns name_server_visible verbatim, NULL included, and
--     alongside it an explicit boolean name_server_visible_is_set = (name_server_visible is not null).
--   * The WRITE path refuses a blank name outright rather than silently storing '' or silently
--     trimming it to NULL. Clearing is a separate, explicit argument.
--   * NO CHECK CONSTRAINT forbids '' at the table. Deliberate: a constraint would make the two states
--     indistinguishable by making one impossible, and would then make the regression test that pins
--     the read contract unwritable. The property worth defending is that no reader ever collapses
--     NULL into '', and that is pinned by a test which puts '' in the column directly —
--     supabase/tests/0134_click_server_visible_name.test.sql, case D.
--
-- ===========================================================================
-- WHAT create_click's GUARD WAS PROTECTING — AND WHY IT IS NOT BEING RELAXED
-- ===========================================================================
-- The guard, unchanged since 0023 and unchanged by this migration:
--
--     if p_name_ciphertext is null or length(trim(p_name_ciphertext)) = 0 then raise
--
-- It was protecting two things: that a Click arrives with a name at all, and that the name a PHONE
-- supplies is sealed. Both still hold. ADR-0063 §3.6 is explicit that this refusal "is not an
-- obstacle to route around — it is the guard that keeps every phone-created Click sealed, and it
-- should keep refusing", and that a console needs its own entry point accepting a readable name and
-- no ciphertext. That entry point is part of the portal feature and is NOT built here.
--
-- What create_click gains is only the ability to carry a readable name ALONGSIDE the sealed one, so
-- an admin naming a Click on the phone can publish that name in the same call instead of minting and
-- then editing. A Click created without a sealed name is still refused, exactly as before.
--
-- DOES ANY OF THIS REINTRODUCE EITHER LEAK 0024 CLOSED? NO. Checked read by read.
--
--   Both leaks were the same shape: a NON-MEMBER-reachable read returning click.name, which for a
--   legacy row is the real name. peek_invite handed it to a stranger holding an invite link;
--   list_my_people_click_exposure handed it to a guardian who had opted a child into a Click they do
--   not belong to. 0024 fixed both by emitting a DERIVED id-stub, 'Click ' || first-4-of-id.
--
--   1. THE READABLE NAME GETS ITS OWN COLUMN and is never written into click.name. create_click goes
--      on writing the non-PII id-stub there, untouched. Every claim 0024's comment makes about
--      click.name stays true, so the reasoning a future author finds there does not become a trap.
--   2. peek_invite AND list_my_people_click_exposure ARE NOT TOUCHED BY THIS BRANCH — not their
--      bodies, not their return types, not their comments. The diff is the proof. Whether a stranger
--      holding an invite link should see a published Click name is a real product question, it is one
--      of the portal questions still open, and it is not answered here by accident.
--   3. NO BACKFILL, so the new column cannot contain a name typed under the old promise. That is what
--      makes (2) safe to revisit later rather than permanently poisoned.
--
--   The one read that gains the new column, list_my_clicks, is MEMBER-SCOPED (m.account_id =
--   auth.uid()) — the same scoping that made 0024's own name_plaintext_for_backfill safe.
--
-- ===========================================================================
-- WHAT IS NOT IN THIS MIGRATION
-- ===========================================================================
-- The portal Click-management feature. No Organisation owns a Click here, no console RPC exists, no
-- console entry point for creating a Click from a readable name exists, and no console ACL exists.
-- Five intent questions on that feature are unanswered (ADR-0063 Decisions 2-6). This is the naming
-- capability only, gated on the ACL a Click already has: public.is_admin, the same predicate
-- update_click, set_streaming_enabled and set_admin already use. When the portal lands it needs its
-- own gate, because an Organisation administrator is frequently not a member of the Click at all and
-- is_admin will refuse them — deliberately, until that question is answered.
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified, EXECUTE
-- authenticated-only. Additive + idempotent. Function BODIES live in supabase/schema/functions/
-- (ADR-0050); this migration owns the column and the drops that a signature/return-type change needs,
-- because CREATE OR REPLACE can perform neither.

-- ===========================================================================
-- 1. STORAGE — the server-visible name, its own column, null for everything that exists
-- ===========================================================================
alter table public.click
    add column if not exists name_server_visible text;

comment on column public.click.name_server_visible is
    'data-model.md §3.1 / §7.4, ADR-0063 §3.6 — the Click''s name IN READABLE FORM, held deliberately (founder decision 2026-08-18). PRECEDENCE: where this is set it IS the Click''s name on every surface; where it is NULL the sealed name_ciphertext is. NULL ⇒ this Click has NO server-visible name — every Click minted before migration 0134, and every Click whose admin has not published one; the empty string would mean the name IS the empty string, and no read may collapse the two (list_my_clicks returns this column verbatim plus name_server_visible_is_set). Set ONLY by an explicit is_admin-gated write (create_click / update_click). There is NO backfill and there can never be one: the server holds no group key, so it cannot read an existing Click''s name, and click.name — which still holds real plaintext for pre-0023 Clicks — is NOT a permitted source, because those names were typed under the promise that the server could not read them. NEVER written into click.name. Clearing it is forward-only: the server stops holding it, it does not un-see it.';

-- The two existing name columns' comments are now incomplete in one respect each. Correct them rather
-- than leaving a reader to discover it (a stale comment on this table is how 0023 shipped the claim
-- 0024 had to retract).
comment on column public.click.name_ciphertext is
    'data-model.md §3.1 / §7.4 — the Click''s name, AES-256-GCM sealed under the CLICK''S GROUP KEY (E2EE at rest; the server cannot read it). It is the Click''s name whenever click.name_server_visible is NULL, which is every Click that has not published a readable name (migration 0134 / ADR-0063 §3.6''s precedence rule); where a readable name exists, that one is the name and this stays sealed and untouched. NULL ⇒ a legacy Click not yet re-encrypted by a member''s client (0023''s client-driven migration window) — create_click still REFUSES to mint a Click without a sealed name, so no new row arrives here NULL. Re-sealed under the new key on every group-key rotation (0031).';

comment on column public.click.name is
    'RETIRED as a PII store (migration 0023), but NOT uniformly a placeholder. Rows minted by create_click after 0023 hold a non-PII ''Click <id-stub>'' placeholder; LEGACY rows still hold the REAL plaintext name until a member''s client backfills it (migration 0024 returns that legacy plaintext to a MEMBER only, via list_my_clicks.name_plaintext_for_backfill, to be re-sealed under the group key). NO non-member read returns this column — peek_invite and list_my_people_click_exposure emit a derived id-stub, never c.name. The server-visible name added by migration 0134 has its OWN column (name_server_visible), is NEVER written here, and is NEVER resolved from here: this column may still hold a name typed under the promise that the server could not read it, so it is not a source any readable-name surface may fall back to (ADR-0063 §3.5). The real name lives encrypted in name_ciphertext. Dropped in a later migration once every live Click is re-encrypted.';

-- ===========================================================================
-- 2. NO BACKFILL. Stated as a statement-shaped absence, so nobody adds one "for consistency".
-- ===========================================================================
-- There is deliberately no `update public.click set name_server_visible = ...` in this file, and in
-- particular none sourcing click.name. See the header.

-- ===========================================================================
-- 3. SIGNATURE AND RETURN-TYPE CHANGES — the drops CREATE OR REPLACE cannot do
-- ===========================================================================
-- Bodies live in supabase/schema/functions/ (ADR-0050) and are applied AFTER migrations on every
-- deploy, so each function below is recreated moments later from its canonical file. Only the drop
-- belongs here. Every drop is `if exists`, so re-applying this migration over a database that already
-- carries the new definitions finds nothing of the old shape to drop.

-- 3a. create_click — gains p_name_server_visible. Postgres identifies a function by its argument
--     types, so adding a parameter creates an OVERLOAD rather than replacing anything, and leaving
--     the 3-arg version live would make the PostgREST call ambiguous. Drop it (the 0023/0078
--     precedent). NOTE what is NOT changing: the new definition still refuses to mint a Click
--     without a sealed name.
drop function if exists public.create_click(text, public.click_category, public.click_purpose_kind[]);

-- 3b. update_click — gains p_name_server_visible and p_clear_name_server_visible. Same reasoning.
--     The pre-0023 (uuid, text, click_category) shape was already dropped by 0023; the shape 0023
--     created has identical argument types, so this one statement covers it.
drop function if exists public.update_click(uuid, text, public.click_category);

-- 3c. list_my_clicks — gains two output columns, which is a RETURN TYPE change. CREATE OR REPLACE
--     refuses it, so the function is dropped here and recreated from its canonical file.
drop function if exists public.list_my_clicks();
