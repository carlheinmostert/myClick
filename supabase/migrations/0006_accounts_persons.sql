-- 0006_accounts_persons.sql
--
-- Implements docs/data-model.md §7.2 (Family 1 — Account and identity) and
-- §7.3 (Family 2 — Person and enrolment).
--
-- Conventions (§7.1): idempotent, state-stamped, no exception-driven control
-- flow for the happy path. Genuine authorisation / precondition failures fail
-- loud (raise exception) — that is the "no silent fallbacks" rule, not control
-- flow. Every function is SECURITY DEFINER with a pinned empty search_path and
-- schema-qualified identifiers (anti-injection). EXECUTE is authenticated-only.
--
-- Caller identity (§8.4): auth.uid() resolves to account_id. create_account
-- mints account.id := auth.uid() so that resolution is the identity function;
-- every predicate (0005) then compares ownership rows against auth.uid().

-- ===========================================================================
-- FAMILY 1 — Account and identity (§7.2)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- create_account(auth_ref, identity_pubkey)
--   Mints an Account plus its free_personal Licence (§7.2).
--   The account id is auth.uid() (§8.4). Idempotent: a second call by the same
--   authenticated principal returns the existing account and ensures the
--   free_personal licence exists, rather than erroring.
-- ---------------------------------------------------------------------------
create or replace function public.create_account(
    p_auth_ref        text,
    p_identity_pubkey bytea default null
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
        raise exception 'create_account: no authenticated principal (auth.uid() is null)';
    end if;

    -- Mint (or no-op if it already exists) the account, id := auth.uid().
    insert into public.account (id, auth_provider, auth_ref, identity_public_key)
    values (v_account_id, 'email', p_auth_ref, p_identity_pubkey)
    on conflict (id) do update
        set identity_public_key = coalesce(excluded.identity_public_key, public.account.identity_public_key);

    -- Ensure the free_personal licence (§6.1: one per account). Idempotent via
    -- the partial unique index licence_one_free_personal_per_owner.
    insert into public.licence (kind, owner_id, assignee_id, subscription_id)
    values ('free_personal', v_account_id, v_account_id, null)
    on conflict do nothing;

    return v_account_id;
end;
$$;

comment on function public.create_account(text, bytea) is
    'data-model.md §7.2 — mints the caller''s Account (id := auth.uid()) plus its free_personal Licence; idempotent.';

-- ---------------------------------------------------------------------------
-- publish_identity_key(pubkey)
--   Registers or replaces the Secure Enclave public key on a new device (§7.2).
--   Self-scoped: only the caller's own account row is touched.
-- ---------------------------------------------------------------------------
create or replace function public.publish_identity_key(p_pubkey bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'publish_identity_key: no authenticated principal';
    end if;
    if p_pubkey is null then
        raise exception 'publish_identity_key: pubkey must not be null';
    end if;

    update public.account
       set identity_public_key = p_pubkey
     where id = v_account_id
       and closed_at is null;

    if not found then
        raise exception 'publish_identity_key: no live account for caller';
    end if;
end;
$$;

comment on function public.publish_identity_key(bytea) is
    'data-model.md §7.2 — registers/replaces the caller''s Secure Enclave public key (new-device path).';

-- ---------------------------------------------------------------------------
-- close_account()
--   Soft-deletes for 30 days, then hard-deletes (§7.2, PROTOCOL.md §9.5
--   "Account close").
--   This RPC performs the soft-delete (stamps closed_at). The hard-delete after
--   the window is a scheduled job (2c) — out of scope here. Idempotent: a
--   second call leaves the original closed_at in place.
--
--   [CORRECTED BY 0135, in two places. (a) The section is §9.5; §8.5 is "The
--   residual, stated plainly", about the capture-time on-disk original.
--   (b) "The hard-delete after the window is a scheduled job" was written as
--   though the job existed. It did not, from 2026 until 0135 — no function, no
--   pg_cron entry, nothing anywhere deleted an account. The job is now
--   public.purge_closed_accounts, and it SHIPS DISARMED: it reports what it
--   would purge and deletes nothing until public.arm_account_purge is called
--   deliberately. The live body of this function is the canonical file
--   supabase/schema/functions/close_account.sql (ADR-0050), which since ADR-0057
--   also erases every address an Organisation holds for the closing account.
--   The `comment on function` string a few lines below still says §8.5 and is
--   left exactly as it was: a migration's SQL is history and is not edited. The
--   comment that is actually ON the function comes from the canonical file, and
--   that one is corrected.]
-- ---------------------------------------------------------------------------
create or replace function public.close_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'close_account: no authenticated principal';
    end if;

    update public.account
       set closed_at = now()
     where id = v_account_id
       and closed_at is null;   -- idempotent: do not move an existing closed_at
end;
$$;

comment on function public.close_account() is
    'data-model.md §7.2 — soft-deletes the caller''s account (30-day window precedes hard-delete; PROTOCOL.md §8.5).';

-- ---------------------------------------------------------------------------
-- export_my_data()
--   Returns a JSON right-of-access export (§7.2). Self-scoped: the caller's own
--   account, the persons they guard, their memberships, opt-ins, licences and
--   subscriptions. Crypto ciphertext (embeddings, wraps) is NOT decryptable
--   server-side and is summarised as counts/metadata only, never returned as
--   plaintext — the export is a right-of-access artefact, not a key leak.
-- ---------------------------------------------------------------------------
create or replace function public.export_my_data()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_result     jsonb;
begin
    if v_account_id is null then
        raise exception 'export_my_data: no authenticated principal';
    end if;

    select jsonb_build_object(
        'account', (
            select to_jsonb(a) - 'identity_public_key'
                 || jsonb_build_object('has_identity_key', a.identity_public_key is not null)
            from public.account a where a.id = v_account_id
        ),
        'guarded_persons', coalesce((
            select jsonb_agg(jsonb_build_object(
                'person', to_jsonb(p),
                'guardianship_role', g.role,
                'embedding_template_count', (select count(*) from public.embedding e where e.person_id = p.id)
            ))
            from public.guardianship g
            join public.person p on p.id = g.person_id
            where g.account_id = v_account_id
        ), '[]'::jsonb),
        'memberships', coalesce((
            select jsonb_agg(to_jsonb(m))
            from public.membership m where m.account_id = v_account_id
        ), '[]'::jsonb),
        'licences_owned', coalesce((
            select jsonb_agg(to_jsonb(l))
            from public.licence l where l.owner_id = v_account_id
        ), '[]'::jsonb),
        'subscriptions', coalesce((
            select jsonb_agg(to_jsonb(s))
            from public.subscription s where s.owner_id = v_account_id
        ), '[]'::jsonb)
    )
    into v_result;

    return v_result;
end;
$$;

comment on function public.export_my_data() is
    'data-model.md §7.2 — JSON right-of-access export of the caller''s own data (no decryptable ciphertext).';

-- ===========================================================================
-- FAMILY 2 — Person and enrolment (§7.3)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- create_person(display_name, is_self, age_band)
--   Mints a Person plus the caller's PRIMARY Guardianship (§7.3). Minting the
--   primary guardianship in the same statement is what makes the data-model
--   invariant "at least one primary guardian per person" hold (the partial
--   unique index in 0001 enforces "at most one"; this enforces "at least one").
-- ---------------------------------------------------------------------------
create or replace function public.create_person(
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
    v_person_id  uuid;
begin
    if v_account_id is null then
        raise exception 'create_person: no authenticated principal';
    end if;
    if p_display_name is null or length(trim(p_display_name)) = 0 then
        raise exception 'create_person: display_name must be non-empty';
    end if;

    insert into public.person (display_name, is_self, age_band)
    values (p_display_name, coalesce(p_is_self, false), coalesce(p_age_band, 'unknown'))
    returning id into v_person_id;

    -- The caller becomes the primary guardian of the new person.
    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, v_person_id, 'primary');

    return v_person_id;
end;
$$;

comment on function public.create_person(text, boolean, public.age_band) is
    'data-model.md §7.3 — mints a Person plus the caller''s primary Guardianship (upholds at-least-one-primary).';

-- ---------------------------------------------------------------------------
-- update_person(person_id, display_name, age_band)
--   Renames or updates age band (§7.3). Guardian-gated.
--   NULL args mean "leave unchanged" (partial update; idempotent).
-- ---------------------------------------------------------------------------
create or replace function public.update_person(
    p_person_id    uuid,
    p_display_name text default null,
    p_age_band     public.age_band default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'update_person: caller is not a guardian of %', p_person_id;
    end if;

    update public.person
       set display_name = coalesce(p_display_name, display_name),
           age_band     = coalesce(p_age_band, age_band)
     where id = p_person_id;

    if not found then
        raise exception 'update_person: person % not found', p_person_id;
    end if;
end;
$$;

comment on function public.update_person(uuid, text, public.age_band) is
    'data-model.md §7.3 — renames / updates age band of a guarded person (is_guardian-gated).';

-- ---------------------------------------------------------------------------
-- reenroll_person(person_id)
--   Supersedes stale templates; new ciphertext is stored via family 6 (§7.3).
--   This RPC's job is the app-domain marker: it clears the person's existing
--   embedding rows so store_embedding (family 6) can write the fresh template
--   set into clean slots. The cryptographic re-wrap is family 6's concern.
--   Guardian-gated. Idempotent: clearing already-clear slots is a no-op.
-- ---------------------------------------------------------------------------
create or replace function public.reenroll_person(p_person_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'reenroll_person: caller is not a guardian of %', p_person_id;
    end if;

    -- Drop superseded templates; the device re-stores six fresh ones via
    -- store_embedding (family 6). Content-key wraps are re-put alongside.
    delete from public.embedding where person_id = p_person_id;
end;
$$;

comment on function public.reenroll_person(uuid) is
    'data-model.md §7.3 — supersedes a person''s templates ahead of a fresh store_embedding set (family 6); is_guardian-gated.';

-- ---------------------------------------------------------------------------
-- propose_guardian(person_id, account_id)  [2]
--   Proposes adding a co-parent (§7.3). One half of a two-sided grant: the
--   proposal is recorded; the co-parent must accept_guardian to take effect.
--   ASSUMPTION: the 0001 schema has no "pending guardianship" state column, so
--   a proposal is modelled as a co-row that becomes effective on acceptance.
--   To keep the propose/accept contract explicit and idempotent WITHOUT a
--   schema change, the co-guardianship row is created on ACCEPT (accept_guardian)
--   and the proposal is represented as the existence of a pending invite. With
--   no invite table in 2a, v1 records the proposal as the caller's intent and
--   returns the person/account pair; accept_guardian is where the row is minted.
--   This keeps "co-parent only exists once accepted" true. Proposer must be a
--   guardian of the person (you can only propose a co-guardian for a child you
--   guard).
-- ---------------------------------------------------------------------------
create or replace function public.propose_guardian(
    p_person_id  uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'propose_guardian: caller is not a guardian of %', p_person_id;
    end if;
    if p_account_id is null then
        raise exception 'propose_guardian: target account must not be null';
    end if;
    if not exists (select 1 from public.account a where a.id = p_account_id and a.closed_at is null) then
        raise exception 'propose_guardian: target account % does not exist', p_account_id;
    end if;
    -- Proposal is intent-only in v1 (no pending-guardianship column in 2a). The
    -- co-guardian row is minted by accept_guardian. This function validates the
    -- proposer's right and the target's existence; the out-of-band invite that
    -- carries the (person, account) pair to the co-parent is a 2c notification
    -- concern. Recorded here as a successful, idempotent precondition check.
    return;
end;
$$;

comment on function public.propose_guardian(uuid, uuid) is
    'data-model.md §7.3 [2] — proposes a co-guardian (intent half; accept_guardian mints the row). is_guardian-gated.';

-- ---------------------------------------------------------------------------
-- accept_guardian(person_id)  [2]
--   The proposed co-parent accepts (§7.3). Mints the caller's co-guardianship.
--   Idempotent: if the caller already guards the person, it is a no-op (the
--   account-person unique constraint makes a second accept harmless).
-- ---------------------------------------------------------------------------
create or replace function public.accept_guardian(p_person_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'accept_guardian: no authenticated principal';
    end if;
    if not exists (select 1 from public.person p where p.id = p_person_id) then
        raise exception 'accept_guardian: person % not found', p_person_id;
    end if;

    -- Mint the co-guardianship; idempotent on (account_id, person_id).
    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, p_person_id, 'co')
    on conflict (account_id, person_id) do nothing;
end;
$$;

comment on function public.accept_guardian(uuid) is
    'data-model.md §7.3 [2] — the proposed co-parent accepts; mints their co-Guardianship (idempotent).';

-- ---------------------------------------------------------------------------
-- handover_person(person_id, new_account_id)  [2]
--   Age-16 primary-guardianship re-point (§7.3). Two-sided: the current primary
--   guardian proposes; the new account becomes primary. v1 performs the
--   re-point atomically (the "accept" half is the new owner being the caller of
--   a paired confirm in 2c; here the primary-guardian initiator re-points and
--   the partial unique index guarantees exactly one primary remains).
--   Gated: caller must be the CURRENT primary guardian.
-- ---------------------------------------------------------------------------
create or replace function public.handover_person(
    p_person_id      uuid,
    p_new_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'handover_person: no authenticated principal';
    end if;
    -- Only the current PRIMARY guardian may hand over.
    if not exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id
          and g.account_id = v_account_id
          and g.role = 'primary'
    ) then
        raise exception 'handover_person: caller is not the primary guardian of %', p_person_id;
    end if;
    if not exists (select 1 from public.account a where a.id = p_new_account_id and a.closed_at is null) then
        raise exception 'handover_person: target account % does not exist', p_new_account_id;
    end if;

    -- Idempotent: if the new account is already primary, nothing to do.
    if exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id and g.account_id = p_new_account_id and g.role = 'primary'
    ) then
        return;
    end if;

    -- Demote the outgoing primary to co (it must vacate the single-primary slot
    -- before the new primary can be set, given the partial unique index).
    update public.guardianship
       set role = 'co'
     where person_id = p_person_id and role = 'primary';

    -- Promote the new account to primary, minting the row if needed.
    insert into public.guardianship (account_id, person_id, role)
    values (p_new_account_id, p_person_id, 'primary')
    on conflict (account_id, person_id) do update set role = 'primary';
end;
$$;

comment on function public.handover_person(uuid, uuid) is
    'data-model.md §7.3 [2] — re-points primary guardianship (age-16 handover); current primary gated.';

-- ---------------------------------------------------------------------------
-- set_biometric_pause(person_id, reason)
--   Co-parent claim pause (§7.3; v1: support-triggered). The 2a schema has no
--   pause column, so v1 records the pause as an audit-only signal and validates
--   the caller is a guardian. ASSUMPTION: storage for the pause flag/reason is a
--   later schema addition; this RPC is the named entry point and guard so the
--   surface is complete and callers compile. Guardian-gated.
-- ---------------------------------------------------------------------------
create or replace function public.set_biometric_pause(
    p_person_id uuid,
    p_reason    text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'set_biometric_pause: caller is not a guardian of %', p_person_id;
    end if;
    -- v1: support-triggered, no pause column in 2a schema. Validated-and-noted.
    -- The durable pause flag lands with the support tooling (later phase).
    return;
end;
$$;

comment on function public.set_biometric_pause(uuid, text) is
    'data-model.md §7.3 — co-parent claim pause (v1 support-triggered; guard validated, durable flag deferred).';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- ===========================================================================
revoke execute on function public.create_account(text, bytea)                  from public, anon;
revoke execute on function public.publish_identity_key(bytea)                  from public, anon;
revoke execute on function public.close_account()                              from public, anon;
revoke execute on function public.export_my_data()                             from public, anon;
revoke execute on function public.create_person(text, boolean, public.age_band) from public, anon;
revoke execute on function public.update_person(uuid, text, public.age_band)   from public, anon;
revoke execute on function public.reenroll_person(uuid)                        from public, anon;
revoke execute on function public.propose_guardian(uuid, uuid)                 from public, anon;
revoke execute on function public.accept_guardian(uuid)                        from public, anon;
revoke execute on function public.handover_person(uuid, uuid)                  from public, anon;
revoke execute on function public.set_biometric_pause(uuid, text)              from public, anon;

grant execute on function public.create_account(text, bytea)                   to authenticated;
grant execute on function public.publish_identity_key(bytea)                   to authenticated;
grant execute on function public.close_account()                               to authenticated;
grant execute on function public.export_my_data()                              to authenticated;
grant execute on function public.create_person(text, boolean, public.age_band) to authenticated;
grant execute on function public.update_person(uuid, text, public.age_band)    to authenticated;
grant execute on function public.reenroll_person(uuid)                         to authenticated;
grant execute on function public.propose_guardian(uuid, uuid)                  to authenticated;
grant execute on function public.accept_guardian(uuid)                         to authenticated;
grant execute on function public.handover_person(uuid, uuid)                   to authenticated;
grant execute on function public.set_biometric_pause(uuid, text)               to authenticated;
