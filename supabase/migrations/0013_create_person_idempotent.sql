-- 0013_create_person_idempotent.sql
--
-- Enrolment-write idempotency: THE PHONE OWNS THE PERSON ID (decided 2026-06-19).
--
-- Problem: the enrolment backend write is a non-atomic sequence of RPCs
-- (create_person -> store_embedding xN -> put_content_key_wraps[vault] ->
-- fetch_my_group_key_wraps -> put_content_key_wraps[group] -> opt_in_person ->
-- approve_optin). A partial failure left an orphan person, and because the old
-- create_person minted a FRESH server id on every call, a retry created a
-- DUPLICATE person (observed on-device).
--
-- Fix (DESIGN point A): the client generates the person UUID (it already has a
-- local EnrolledPerson.id) and passes it in. create_person becomes idempotent on
-- that id, so the whole enrolment write is RESUMABLE and retry-safe — every
-- downstream step is already idempotent on the person id (store_embedding upserts
-- on (person_id, template_index); put_content_key_wraps upserts; opt_in_person is
-- idempotent). create_person was the only non-idempotent step; this closes it.
--
--   id does not exist                       -> create the person + establish the
--                                              caller's primary guardianship; return id.
--   id exists AND caller IS a guardian      -> no-op, return id (idempotent resume).
--   id exists AND caller is NOT a guardian  -> reject (no hijack of someone else's id).
--
-- Roster membership stays gated on the APPROVED opt-in (0009 fetch_roster_ciphertext
-- only returns approved people, and opt-in is the LAST step), so a partial/pending
-- write is invisible to the camera — the blast radius of a half-write is junk rows,
-- never an unsafe recognition. A scheduled cleanup sweep of persons with no approved
-- opt-in (backlog #320) reaps abandoned enrolments; it is NOT built here.
--
-- Conventions (0006 §7.1): idempotent, state-stamped, no exception-driven control
-- flow for the happy path; genuine authorisation failures fail loud. SECURITY
-- DEFINER, pinned empty search_path, schema-qualified identifiers, EXECUTE
-- authenticated-only. Safe to re-run (IF EXISTS guards; CREATE OR REPLACE).

-- The signature changes (a client-supplied id is prepended), so the old overload
-- must be dropped first — CREATE OR REPLACE cannot change the parameter list, and
-- leaving the old (text, boolean, age_band) overload in place would let a stale
-- caller keep minting fresh ids (the very bug we are closing).
drop function if exists public.create_person(text, boolean, public.age_band);

-- ---------------------------------------------------------------------------
-- create_person(id, display_name, is_self, age_band)
--   Idempotent, client-supplied-id Person mint plus the caller's PRIMARY
--   Guardianship (§7.3). Minting the primary guardianship on first create is what
--   upholds the data-model invariant "at least one primary guardian per person"
--   (the partial unique index in 0001 enforces "at most one").
-- ---------------------------------------------------------------------------
create or replace function public.create_person(
    p_id           uuid,
    p_display_name text,
    p_is_self      boolean default false,
    p_age_band     public.age_band default 'unknown'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'create_person: no authenticated principal';
    end if;
    if p_id is null then
        raise exception 'create_person: id must not be null (the client owns the person id)';
    end if;
    if p_display_name is null or length(trim(p_display_name)) = 0 then
        raise exception 'create_person: display_name must be non-empty';
    end if;

    -- Resume path: the id already exists. Only a guardian of it may "create" it
    -- again (an idempotent no-op); anyone else is rejected so a client cannot
    -- hijack another account's person id.
    if exists (select 1 from public.person p where p.id = p_id) then
        if not public.is_guardian(p_id) then
            raise exception 'create_person: id % belongs to another account', p_id;
        end if;
        return p_id;
    end if;

    -- First create: mint the person at the client-supplied id, then mint the
    -- caller's primary guardianship in the same statement (at-least-one-primary).
    insert into public.person (id, display_name, is_self, age_band)
    values (p_id, p_display_name, coalesce(p_is_self, false), coalesce(p_age_band, 'unknown'));

    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, p_id, 'primary');

    return p_id;
end;
$$;

comment on function public.create_person(uuid, text, boolean, public.age_band) is
    'data-model.md §7.3 — idempotent mint of a Person at a CLIENT-SUPPLIED id plus the caller''s primary Guardianship; resumable retry-safe (id exists + caller is guardian -> no-op; id exists + not guardian -> reject).';

-- ---------------------------------------------------------------------------
-- EXECUTE grants — authenticated only; revoke public + anon (match 0006 style).
-- ---------------------------------------------------------------------------
revoke execute on function public.create_person(uuid, text, boolean, public.age_band) from public, anon;
grant  execute on function public.create_person(uuid, text, boolean, public.age_band) to authenticated;
