-- public.delete_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0056_delete_person.sql.
-- True-latest definition taken from 0056_delete_person.sql.
--
-- Amended in place (AN18/SB3, fix/an18-tombstone-revocations-on-delete): delete_person no
-- longer DESTROYS the distribution_revocation and stream_blob_subject rows the stream delivery
-- gate (clause 5 of _stream_blob_deliverable_to) reads to WITHHOLD a blob. Destroying them
-- lifted the withhold: a guardian who withdrew a child from a Click (a forward-only revocation
-- that stopped every live photo of that child) and then DELETED the child saw those photos
-- RE-DELIVER to all-scope members — the strongest consent action producing the weakest
-- distribution outcome. The fix TOMBSTONES the withhold instead of deleting it: the revocation
-- and subject rows are RETAINED (their person FKs were severed in migration 0094 so the rows
-- outlive the person) and stamped with person_deleted_at, so clause 5's join still matches on
-- the now-orphaned person_id and every previously-withheld blob stays undeliverable. Biometrics
-- and every other server row are still purged exactly as ADR-0023 requires. This file supersedes
-- the 0056 body; migration 0094 restates it (ADR-0050).

-- 0056_delete_person.sql
--
-- delete_person — the SERVER half of "delete must purge the server" (ADR-0023,
-- issue #504 + the resurrection bug). The owner half of person deletion.
--
-- THE BUG. Deleting a person ON THE DEVICE removed only the local encrypted
-- roster.json row; it sent NO server RPC. The person's server rows — their
-- content-key wraps, embedding ciphertext, opt-ins, guardianships — all stayed.
-- The #473 reinstall-heal (RosterAuthority.rehydrateFromServerIfNeeded) then saw
-- a person the server still owned but the local roster had lost, could not tell a
-- DELIBERATE delete apart from a REINSTALL gap, and REBUILT them on the next
-- launch. A deleted child reappeared. This RPC is the missing server purge: when
-- the owner deletes a person, their server footprint is removed too, so the heal
-- has nothing to resurrect.
--
-- WHAT IT DOES. Purges a person's biometrics and governance rows, TOMBSTONES the
-- distribution withhold, then removes the person row — all-or-nothing in one
-- transaction. Nine tables reference person(id). SEVEN are purged outright
-- (content_key_wrap, embedding, optin, event_exclusion, guardian_proposal,
-- guardianship_request, guardianship). TWO are RETAINED and tombstoned rather than
-- deleted — distribution_revocation and stream_blob_subject — because clause 5 of the
-- delivery gate reads them to WITHHOLD a blob, and destroying them would RE-DELIVER a
-- withheld photo (AN18/SB3; see the amendment note above). Migration 0094 dropped those
-- two person FKs (distribution_revocation was ON DELETE CASCADE, stream_blob_subject was
-- ON DELETE NO ACTION), so the retained rows outlive the person and the final person
-- delete neither cascades them away nor is blocked by them; clause 5's join keeps
-- matching on the orphaned person_id, so the withhold survives. The device additionally
-- holds a durable deletion tombstone that keeps the heal from resurrecting the person
-- until this purge confirms — so a transport failure here is safe (the client retries;
-- the tombstone blocks the heal meanwhile).
--
-- WHY THIS IS SAFE (consent + privacy invariants, ADR-0023).
--   * Guardian-gated. Only a guardian (primary OR co) of the person may purge
--     them (is_guardian). A non-guardian fails loud — no one can delete a child
--     they do not guard. This mirrors update_person / handover_person's gate.
--   * Forward-only, like every removal in this product. Purging the server rows
--     stops FUTURE recognition and removes the stored biometric, but it CANNOT
--     reach copies already distributed into other members' Photos (PROTOCOL §6
--     forward-only revocation). No group-key rotation is performed: this is
--     CONTENT removal (one person's templates + wraps), not MEMBER revocation —
--     the Click's group key and its other members are untouched, so the cheaper
--     "delete the rows" is correct and a rotation would be meaningless here.
--   * Idempotent. An already-gone person (or one this caller never guarded after
--     a concurrent purge) is a no-op success, never an error — no exception-driven
--     control flow on the happy path (data-model.md §7.1).
--   * No persistent biometric is left behind. The embedding ciphertext and the
--     content-key wraps that make it openable are both gone, so the stored
--     biometric is unrecoverable server-side (CLAUDE.md: raw frames of unconsented
--     faces never persist; a deleted person's templates must not linger either).
--   * The withhold only ever tightens, never loosens (AN18/SB3). Delete is the
--     STRONGEST consent action, so it must never produce a WEAKER distribution
--     outcome. The invariant: any blob that was undeliverable to a recipient BEFORE
--     the delete stays undeliverable to that recipient AFTER it. The retained,
--     tombstoned distribution_revocation + stream_blob_subject rows preserve clause 5
--     exactly, so a withdrawn-then-deleted child's photos never re-deliver. The
--     retained rows are server-blind metadata (a person_id UUID, a click_id, a
--     monotone epoch, a blob_id — never a key/face/name); the PII (display_name) lived
--     on the person row, which IS deleted.
--
-- Conventions (data-model.md §7.1, mirroring 0034/0030): additive, idempotent,
-- state-stamped (no exception-driven control flow on the happy path). Genuine
-- authorisation failures fail loud (raise). SECURITY DEFINER with a pinned empty
-- search_path and schema-qualified identifiers (anti-injection). EXECUTE is
-- authenticated-only. An audit_log row records the purge (the _audit_append
-- helper, migration 0011).

-- ===========================================================================
-- delete_person — PURGE a person + all their server rows (guardian-gated)
-- ===========================================================================
--
-- Callable by an authenticated guardian of p_person_id. Deletes, in FK-safe
-- order (children first so no FK is violated even though most are ON DELETE
-- CASCADE — the explicit order makes the purge self-documenting and robust to a
-- future FK losing its cascade), every row that references the person, then the
-- person row itself. Returns void. A no-op (no error) when the person is already
-- gone, so the client never needs exception-driven control flow on retry.
--
-- NOTE on the authz check ordering: we read is_guardian BEFORE the existence
-- short-circuit so a NON-guardian targeting a real person always fails loud
-- (never silently no-ops), while an already-deleted person is an idempotent
-- success for anyone (there is nothing left to protect, and the heal-confirmation
-- path relies on the purge being a safe no-op once the rows are gone).
create or replace function public.delete_person(p_person_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_exists     boolean;
begin
    if v_account_id is null then
        raise exception 'delete_person: no authenticated principal';
    end if;
    if p_person_id is null then
        raise exception 'delete_person: person id must not be null';
    end if;

    -- Idempotent short-circuit: an already-gone person is a no-op success for any
    -- caller. Nothing to purge, nothing to authorise — the rows are gone, and the
    -- device-side heal-confirmation path depends on a repeated purge being safe.
    select exists (select 1 from public.person p where p.id = p_person_id)
      into v_exists;
    if not v_exists then
        return;
    end if;

    -- Guardian gate (the consent line): only a guardian (primary or co) of the
    -- person may purge them. A non-guardian targeting a live person fails loud.
    if not public.is_guardian(p_person_id) then
        raise exception 'delete_person: caller is not a guardian of person %', p_person_id;
    end if;

    -- PURGE the biometrics and governance rows (ADR-0023, unchanged). Children first,
    -- then the person row. These SEVEN tables are deleted outright — the stored
    -- biometric (embedding + the content_key_wrap that opens it) and every pending or
    -- standing governance link. Deleting them explicitly (rather than leaning on the
    -- ON DELETE CASCADE most of them carry) keeps the purge robust if a cascade is later
    -- dropped and makes the audit an accurate inventory of what was removed.
    delete from public.content_key_wrap     where person_id = p_person_id;
    delete from public.embedding            where person_id = p_person_id;
    delete from public.optin                where person_id = p_person_id;
    delete from public.event_exclusion      where person_id = p_person_id;
    delete from public.guardian_proposal    where person_id = p_person_id;
    delete from public.guardianship_request where person_id = p_person_id;
    delete from public.guardianship         where person_id = p_person_id;

    -- TOMBSTONE the distribution withhold (AN18/SB3) — do NOT delete these two tables.
    -- Clause 5 of _stream_blob_deliverable_to reads distribution_revocation (the person's
    -- forward-only revoked_epoch) joined to stream_blob_subject (which blobs depict the
    -- person) to WITHHOLD delivery of a blob whose consent_epoch predates the revocation.
    -- Destroying either row lifts that withhold and RE-DELIVERS a photo a guardian
    -- deliberately withdrew — the bug this fix closes. So the rows are RETAINED and stamped
    -- with person_deleted_at (a self-documenting orphan marker); their person FKs were
    -- severed in migration 0094 so they survive the person delete below. The person_id UUID
    -- stays intact, so clause 5's join keeps matching and every previously-withheld blob
    -- stays undeliverable. gen_random_uuid() person ids never recur, so an orphaned
    -- person_id can never collide with a future person. Idempotent (only stamp unstamped
    -- rows) so a retry is a no-op.
    update public.distribution_revocation
       set person_deleted_at = now()
     where person_id = p_person_id
       and person_deleted_at is null;
    update public.stream_blob_subject
       set person_deleted_at = now()
     where person_id = p_person_id
       and person_deleted_at is null;

    -- Finally the person row itself. With the two person FKs dropped (0094), this delete
    -- neither cascades the retained withhold rows away nor is blocked by them. The person
    -- row (which holds display_name, the only PII) is gone, so the reinstall heal has
    -- nothing to resurrect (ADR-0023) and no PII lingers.
    delete from public.person where id = p_person_id;

    -- Audit the purge (append-only; the only writer is _audit_append). Not
    -- Click-scoped — a person delete spans every Click the person was opted into —
    -- so click_id is null; the actor is the caller (auth.uid(), set inside the
    -- helper) and the target is the deleted person.
    perform public._audit_append(null, 'person.deleted', 'person', p_person_id, '{}'::jsonb);
end;
$$;

comment on function public.delete_person(uuid) is
    'data-model.md §7.3 / ADR-0023 — the owner PURGES a person server-side: their content-key wraps, embedding, opt-ins, event exclusions, pending guardian proposals + requests, guardianships, then the person row (all-or-nothing). The distribution_revocation + stream_blob_subject rows are NOT deleted but TOMBSTONED (retained, person FK severed in 0094, person_deleted_at stamped): clause 5 of the delivery gate reads them to withhold a blob, so destroying them would re-deliver a withdrawn-then-deleted child''s photos (AN18/SB3). Guardian-gated; idempotent (already-gone → no-op); forward-only (no group-key rotation — content removal, not member revocation); the withhold only tightens, never loosens. The SERVER half of "delete must purge the server" (#504), closing the #473 reinstall-heal resurrection. Migration 0056; tombstone amendment 0094.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grant — authenticated only; revoke public + anon
-- ===========================================================================
revoke execute on function public.delete_person(uuid) from public, anon;
grant  execute on function public.delete_person(uuid) to authenticated;
