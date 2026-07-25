-- 0094_tombstone_distribution_revocations_on_delete_person.sql
--
-- AN18/SB3 — TOMBSTONE the distribution withhold on person delete so a withdrawn-then-
-- deleted child's photos never re-deliver.
--
-- THE BUG. delete_person (migration 0056; canonical body in
-- supabase/schema/functions/delete_person.sql) DESTROYED the distribution_revocation and
-- stream_blob_subject rows that clause 5 of the stream delivery gate
-- (_stream_blob_deliverable_to) reads to WITHHOLD a blob. A guardian could withdraw a child
-- from a Click — a forward-only revocation (revoked_epoch advances past the blob's
-- consent_epoch) that stops every live photo of that child from delivering — and THEN delete
-- the child. The delete wiped the revocation marker AND the blob->person subject rows, so
-- clause 5's join found nothing, the gate fell through to clause 3, and every previously
-- WITHHELD photo RE-DELIVERED to all-scope members. The STRONGEST consent action (full delete)
-- produced the WEAKEST distribution outcome.
--
-- THE FIX (decided by Carl, 2026-07-22). Tombstone the withhold; never lift it. delete_person
-- now RETAINS the distribution_revocation + stream_blob_subject rows (stamped with
-- person_deleted_at) instead of deleting them, so clause 5 keeps matching on the orphaned
-- person_id and the withheld blobs stay undeliverable. Everything else about ADR-0023 delete
-- (biometrics purge, guardianship removal, person-row removal so the reinstall heal cannot
-- resurrect, forward-only, guardian-gated, idempotent) is unchanged.
--
-- Why the FKs must be dropped. Both tables reference public.person(id):
-- distribution_revocation was ON DELETE CASCADE (so the person delete would cascade the
-- revocation away) and stream_blob_subject was ON DELETE NO ACTION (so the person delete
-- would be BLOCKED while a subject row referenced the person, which is why 0056 deleted those
-- rows explicitly). To RETAIN both across the person delete the rows must tolerate an orphaned
-- person_id, which a person FK forbids — so this migration severs both FKs. person_id stays
-- NOT NULL; these tables are deny-all RLS written only by SECURITY DEFINER RPCs
-- (publish_stream_blob, withdraw_distribution) that validate the person within a guarded flow,
-- and person ids are gen_random_uuid() so an orphaned id can never collide with a future
-- person. The retained rows remain server-blind metadata (person_id UUID, click_id, monotone
-- epoch, blob_id — never a key/face/name); the only PII (person.display_name) is deleted with
-- the person row.
--
-- The canonical function body lives in supabase/schema/functions/delete_person.sql (ADR-0050);
-- this migration owns the DDL (FK drops + columns) and RESTATES the function body so a fresh
-- `supabase db reset` from the migration chain reproduces the fixed behaviour. Additive +
-- idempotent throughout.

-- ===========================================================================
-- 1. Retain-tombstone columns. A nullable timestamp stamped when the referenced
--    person was deleted; NULL for a live person's rows. Metadata-only (server-blind).
-- ===========================================================================
alter table public.distribution_revocation
  add column if not exists person_deleted_at timestamptz;
alter table public.stream_blob_subject
  add column if not exists person_deleted_at timestamptz;

comment on column public.distribution_revocation.person_deleted_at is
  'AN18/SB3 — non-null when the referenced person was deleted (delete_person). The row is RETAINED as a withhold tombstone (person FK severed in 0094): clause 5 of the delivery gate still reads its person_id + revoked_epoch to keep a previously-withheld blob undeliverable. NULL for a live person. Metadata-only, server-blind.';
comment on column public.stream_blob_subject.person_deleted_at is
  'AN18/SB3 — non-null when the referenced person was deleted (delete_person). The blob->person subject row is RETAINED (person FK severed in 0094) so clause 5 of the delivery gate can still match the withheld subject and hold the blob back. NULL for a live person. Metadata-only, server-blind.';

-- ===========================================================================
-- 2. Sever the person FKs so the tombstoned rows outlive the person delete.
--    Idempotent: drop by name via pg_constraint lookup (no-op if already gone).
-- ===========================================================================
do $$
declare
  r record;
begin
  for r in
    select con.conname, con.conrelid::regclass::text as tbl
    from pg_constraint con
    where con.contype = 'f'
      and con.conrelid in (
        'public.distribution_revocation'::regclass,
        'public.stream_blob_subject'::regclass
      )
      and con.confrelid = 'public.person'::regclass
  loop
    execute format('alter table %s drop constraint %I', r.tbl, r.conname);
  end loop;
end$$;

-- ===========================================================================
-- 3. Restate delete_person with the tombstone semantics (canonical: ADR-0050).
-- ===========================================================================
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

    -- Idempotent short-circuit: an already-gone person is a no-op success for any caller.
    select exists (select 1 from public.person p where p.id = p_person_id)
      into v_exists;
    if not v_exists then
        return;
    end if;

    -- Guardian gate (the consent line): only a guardian (primary or co) may purge.
    if not public.is_guardian(p_person_id) then
        raise exception 'delete_person: caller is not a guardian of person %', p_person_id;
    end if;

    -- PURGE biometrics + governance rows (ADR-0023, unchanged).
    delete from public.content_key_wrap     where person_id = p_person_id;
    delete from public.embedding            where person_id = p_person_id;
    delete from public.optin                where person_id = p_person_id;
    delete from public.event_exclusion      where person_id = p_person_id;
    delete from public.guardian_proposal    where person_id = p_person_id;
    delete from public.guardianship_request where person_id = p_person_id;
    delete from public.guardianship         where person_id = p_person_id;

    -- TOMBSTONE the distribution withhold (AN18/SB3): RETAIN, do not delete. Clause 5 of
    -- _stream_blob_deliverable_to reads these to withhold a blob; destroying them would
    -- re-deliver a withdrawn-then-deleted child's photos. The person FKs were severed above
    -- so the rows survive the person delete; person_id stays intact so clause 5's join keeps
    -- matching. Idempotent (only stamp unstamped rows).
    update public.distribution_revocation
       set person_deleted_at = now()
     where person_id = p_person_id
       and person_deleted_at is null;
    update public.stream_blob_subject
       set person_deleted_at = now()
     where person_id = p_person_id
       and person_deleted_at is null;

    -- Finally the person row (holds display_name, the only PII). With the two person FKs
    -- dropped, this neither cascades the retained withhold rows away nor is blocked by them,
    -- and the reinstall heal has nothing to resurrect (ADR-0023).
    delete from public.person where id = p_person_id;

    perform public._audit_append(null, 'person.deleted', 'person', p_person_id, '{}'::jsonb);
end;
$$;

comment on function public.delete_person(uuid) is
    'data-model.md §7.3 / ADR-0023 — the owner PURGES a person server-side: their content-key wraps, embedding, opt-ins, event exclusions, pending guardian proposals + requests, guardianships, then the person row (all-or-nothing). The distribution_revocation + stream_blob_subject rows are NOT deleted but TOMBSTONED (retained, person FK severed in 0094, person_deleted_at stamped): clause 5 of the delivery gate reads them to withhold a blob, so destroying them would re-deliver a withdrawn-then-deleted child''s photos (AN18/SB3). Guardian-gated; idempotent (already-gone → no-op); forward-only (no group-key rotation — content removal, not member revocation); the withhold only tightens, never loosens. The SERVER half of "delete must purge the server" (#504), closing the #473 reinstall-heal resurrection. Migration 0056; tombstone amendment 0094.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.delete_person(uuid) from public, anon;
grant  execute on function public.delete_person(uuid) to authenticated;
