-- 0036_enrol_person.sql
--
-- ATOMIC SELF-ENROLMENT — one SECURITY DEFINER RPC, one Postgres transaction, all-or-nothing.
--
-- THE BUG THIS CLOSES. Self-enrolment was a non-atomic sequence of separate RPCs
-- (create_person -> store_embedding xN -> put_content_key_wraps[vault] -> opt_in_person ->
-- approve_optin -> put_content_key_wraps[group]). A mid-flow failure (observed: at the opt-in
-- step, when the app was mid-provisioning) left the SERVER with the person + their face but no
-- approved opt-in / no group wrap, while the CLIENT had already written the person OPTIMISTICALLY
-- into the local roster up front — a lying half-state: the People list said "in My Family" but
-- the backend held a half-written, un-opted-in person. Every individual RPC was idempotent (so a
-- retry could in principle finish), but nothing made the WHOLE write atomic, and the optimistic
-- local write meant a failure was invisible to the user.
--
-- THE FIX (two halves, both here-and-on-the-client):
--   1. SERVER (this migration): collapse the whole self-enrolment write into ONE RPC that runs in
--      a SINGLE transaction. A plpgsql function body IS one transaction — any exception (a
--      constraint violation, an RLS/auth failure, a bad embedding) rolls back EVERY insert this
--      function made, so the server is NEVER left half-written. Either the person exists with
--      their guardianship + every embedding + an APPROVED opt-in + the group content-key wrap (and
--      the vault wrap), or NOTHING of them exists.
--   2. CLIENT (ios, EnrolmentBackendWriter): compute ALL crypto in memory first, call this ONE RPC,
--      and write the local roster ONLY on success (local-write-last). A failure now leaves no
--      server state AND no local roster entry — the half-state is structurally impossible.
--
-- WHY A NEW RPC, NOT A REWORK OF THE GRANULAR ONES. The granular RPCs (create_person,
-- store_embedding, opt_in_person, approve_optin, put_content_key_wraps) have OTHER callers — the
-- cross-Click opt-in, the re-enrolment re-sync, the name/age backfill, Mode-B import. They stay
-- exactly as they are. enrol_person is ADDITIVE: it is the SELF-FAMILY enrol path only (the one
-- place where the actor is simultaneously the child's guardian AND the family Click's sole admin,
-- so the opt-in can be auto-approved inline without a third party). A someone-else's-Click opt-in
-- still routes through opt_in_person (pending) + the admin's approval queue — untouched.
--
-- THE AUTH GATE (§8.2 / §8.3.2). The caller must be:
--   * the GUARDIAN of the target person — is_guardian(p_person_id). On a FIRST enrol the person
--     does not exist yet, so this function mints the person + the caller's PRIMARY guardianship in
--     the same transaction (matching create_person 0013/0020/0025), which establishes the guardian
--     relationship before any embedding/opt-in is written. On a RESUME (idempotent retry) the
--     person already exists and the caller must already be a guardian, or they are rejected (no
--     hijacking another account's person id — the create_person 0013 invariant).
--   * an ADMIN of the target Click — is_admin(p_click_id). The inline auto-approve of the opt-in is
--     legitimate ONLY because the caller holds the Click's governance right; for the account's own
--     family Click (minted with the creator as sole admin, 0007) this always holds. A non-admin
--     caller is rejected, so enrol_person can never auto-approve into a Click the caller does not
--     govern.
--
-- IDEMPOTENT + RESUMABLE (the phone owns the person id, 0013). Every write is guarded on
-- p_person_id: the person upserts (insert ... on conflict do nothing after the guardian check),
-- the guardianship upserts on its (account, person) unique, each embedding upserts on
-- (person, template_index), the vault + group content-key wraps upsert on their partial-unique
-- indexes (0002), and the opt-in upserts on (person, click) and is set to 'approved'. So a retry
-- after a transient failure finishes the SAME person — never a duplicate, never a partial — which
-- is exactly the resumability the granular flow had, now wrapped in one atomic commit.
--
-- E2EE / SERVER-BLIND, UNCHANGED. Every sensitive payload crosses as ciphertext or an opaque wrap:
--   * the display name + age band arrive as BASE64 CIPHERTEXT, sealed under the person's content
--     key (0020 / 0025), decoded in-SQL into the *_ciphertext columns; the legacy plaintext
--     columns get the same non-PII placeholders create_person writes ('Person <id-stub>' /
--     'unknown'). The server NEVER sees a readable name or age.
--   * each embedding is base64 ciphertext, decoded in-SQL (store_embedding 0015 pattern).
--   * the content key crosses ONLY as wraps: one vault wrap (owner-private) + one group wrap (under
--     the held Click group-key version). The server stores opaque bytes; it holds no key.
--   This is the SAME ciphertext the granular RPCs accept — enrol_person changes the TRANSACTION
--   boundary, not the crypto.
--
-- THE BASE64 GOTCHAS (as 0009/0015/0020/0025; memories gotcha_postgres_bytea_param_no_base64_decode
-- + gotcha_postgres_base64_newlines_swift_decode):
--   * every ciphertext/wrap PARAM is `text` (base64), decoded in-SQL with decode(..., 'base64') —
--     NEVER a raw bytea param (a bytea param stores the base64 string's bytes literally =
--     double-encode). The batch payloads (embeddings, optional extra params) travel as jsonb so the
--     opaque bytea elements ride base64 inside the structure (the put_content_key_wraps pattern).
--
-- Conventions (0006 §7.1): idempotent, state-stamped, no exception-driven control flow for the
-- happy path; genuine auth failures fail loud. SECURITY DEFINER, pinned empty search_path,
-- schema-qualified identifiers, EXECUTE authenticated-only (revoke public + anon). Additive +
-- idempotent object creation (create or replace), so re-applying is a no-op.

-- ---------------------------------------------------------------------------
-- enrol_person(person_id, display_name_ciphertext, age_band_ciphertext, is_self,
--              click_id, group_key_version_id, embeddings[], vault_wrapped_content_key,
--              group_wrapped_content_key, model_version)
--
--   The single transactional self-family enrol commit. Returns the person id (== p_person_id,
--   since the phone owns the id — nothing to reconcile).
--
--   p_embeddings is a jsonb array; each element:
--     { "template_index": <0..63>, "ciphertext": "<base64 of the sealed template>" }
--
--   On a FIRST enrol it inserts: person + the caller's PRIMARY guardianship + every embedding row +
--   the vault content-key wrap + an APPROVED opt-in + the group content-key wrap. On a RESUME it
--   re-affirms the SAME person idempotently. Any failure rolls the WHOLE thing back.
-- ---------------------------------------------------------------------------
create or replace function public.enrol_person(
    p_person_id                 uuid,
    p_display_name_ciphertext   text,                    -- base64, AES-256-GCM(name) under the content key (0020)
    p_age_band_ciphertext       text,                    -- base64, AES-256-GCM(age-band label) under the SAME key (0025); NULL allowed (unset)
    p_is_self                   boolean,
    p_click_id                  uuid,                    -- the target (own family) Click — the enrol opts the person in here
    p_group_key_version_id      uuid,                    -- the held group-key version the group wrap is sealed under
    p_embeddings                jsonb,                   -- [{ template_index, ciphertext (base64) }, ...]
    p_vault_wrapped_content_key text,                    -- base64, content key wrapped under the owner's vault key
    p_group_wrapped_content_key text,                    -- base64, the SAME content key wrapped under the Click group key
    p_model_version             text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id    uuid := auth.uid();
    v_elem          jsonb;
    v_template_idx  smallint;
    v_embed_count   integer := 0;
begin
    -- ----- Caller identity (§8.4) -----
    if v_account_id is null then
        raise exception 'enrol_person: no authenticated principal';
    end if;
    if p_person_id is null then
        raise exception 'enrol_person: person_id must not be null (the client owns the person id)';
    end if;
    if p_click_id is null then
        raise exception 'enrol_person: click_id must not be null';
    end if;
    if p_group_key_version_id is null then
        raise exception 'enrol_person: group_key_version_id must not be null (the group wrap names a version)';
    end if;

    -- ----- Name must arrive SEALED, never plaintext (0020 invariant) -----
    if p_display_name_ciphertext is null or length(trim(p_display_name_ciphertext)) = 0 then
        raise exception 'enrol_person: display_name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    -- ----- Payload shape -----
    if p_embeddings is null or jsonb_typeof(p_embeddings) <> 'array' then
        raise exception 'enrol_person: embeddings must be a jsonb array';
    end if;
    if jsonb_array_length(p_embeddings) = 0 then
        raise exception 'enrol_person: at least one embedding is required (an enrol with no face is meaningless)';
    end if;
    if p_vault_wrapped_content_key is null or length(trim(p_vault_wrapped_content_key)) = 0 then
        raise exception 'enrol_person: vault_wrapped_content_key must be non-empty';
    end if;
    if p_group_wrapped_content_key is null or length(trim(p_group_wrapped_content_key)) = 0 then
        raise exception 'enrol_person: group_wrapped_content_key must be non-empty';
    end if;

    -- ----- AUTH GATE 1: the target Click's group-key version must belong to that Click -----
    -- A defence-in-depth shape check before any auth: the version the group wrap names MUST be a
    -- version of p_click_id, or the roster would carry a wrap under a foreign Click's key.
    if not exists (
        select 1 from public.group_key_version gkv
        where gkv.id = p_group_key_version_id and gkv.click_id = p_click_id
    ) then
        raise exception 'enrol_person: group_key_version % does not belong to click %',
            p_group_key_version_id, p_click_id;
    end if;

    -- ----- AUTH GATE 2: the caller must ADMIN the target Click -----
    -- The inline auto-approve of the opt-in below is legitimate ONLY for a Click the caller governs
    -- (the self-family case: the caller is the family Click's sole admin). A non-admin caller is
    -- rejected here, BEFORE any write, so enrol_person can never auto-approve into someone else's
    -- Click. (A cross-Click opt-in routes through opt_in_person + the admin's approval queue.)
    if not public.is_admin(p_click_id) then
        raise exception 'enrol_person: caller is not an admin of click % (enrol_person is the self-family path; a cross-Click opt-in goes through opt_in_person + approval)', p_click_id;
    end if;

    -- =====================================================================
    -- 1. PERSON — idempotent mint at the client-supplied id (the phone owns the id, 0013).
    --    First create: mint the person + the caller's PRIMARY guardianship (establishes
    --    is_guardian for the rest of this transaction). Resume: the id exists and the caller
    --    must already be a guardian, else reject (no hijacking another account's id).
    -- =====================================================================
    if exists (select 1 from public.person p where p.id = p_person_id) then
        -- Resume path. Only a guardian may "re-enrol" this id (idempotent); anyone else is rejected.
        if not public.is_guardian(p_person_id) then
            raise exception 'enrol_person: person % belongs to another account', p_person_id;
        end if;
        -- Re-affirm the name/age ciphertext idempotently (a retry after a transient failure may carry
        -- a freshly re-sealed payload; replace in place, never a plaintext). is_self is left as-is on
        -- resume (a person's self-ness does not flip on retry).
        update public.person
           set display_name_ciphertext = decode(p_display_name_ciphertext, 'base64'),
               age_band_ciphertext      = decode(nullif(p_age_band_ciphertext, ''), 'base64')
         where id = p_person_id;
    else
        -- First create: mint the person at the client-supplied id. The legacy display_name + age_band
        -- columns are pinned to NON-PII placeholders ('Person <id-stub>' / 'unknown', matching
        -- create_person 0020/0025); the REAL name + age band live only in the ciphertext columns.
        insert into public.person (id, display_name, display_name_ciphertext, is_self, age_band, age_band_ciphertext)
        values (
            p_person_id,
            'Person ' || substr(replace(p_person_id::text, '-', ''), 1, 4),
            decode(p_display_name_ciphertext, 'base64'),
            coalesce(p_is_self, false),
            'unknown',
            decode(nullif(p_age_band_ciphertext, ''), 'base64'));

        -- The caller's PRIMARY guardianship (upholds "at least one primary guardian per person"; the
        -- 0001 partial unique index enforces "at most one"). Idempotent on (account, person).
        insert into public.guardianship (account_id, person_id, role)
        values (v_account_id, p_person_id, 'primary')
        on conflict (account_id, person_id) do nothing;
    end if;

    -- =====================================================================
    -- 2. EMBEDDINGS — every sealed template, decoded in-SQL (store_embedding 0015 pattern).
    --    Upserts the (person, template_index) slot, so a re-enrol replaces in place. A bad
    --    template_index (outside 0..63) FAILS the whole transaction (the 0014 check constraint),
    --    which is exactly the atomicity guarantee — a single bad embedding rolls everything back.
    -- =====================================================================
    for v_elem in select * from jsonb_array_elements(p_embeddings)
    loop
        v_template_idx := (v_elem ->> 'template_index')::smallint;
        if v_template_idx < 0 or v_template_idx > 63 then
            raise exception 'enrol_person: template_index must be 0..63 (got %)', v_template_idx;
        end if;
        if (v_elem ->> 'ciphertext') is null or length(v_elem ->> 'ciphertext') = 0 then
            raise exception 'enrol_person: embedding ciphertext must not be null/empty (slot %)', v_template_idx;
        end if;

        insert into public.embedding (person_id, template_index, ciphertext, model_version)
        values (p_person_id, v_template_idx, decode(v_elem ->> 'ciphertext', 'base64'), p_model_version)
        on conflict (person_id, template_index) do update
            set ciphertext    = excluded.ciphertext,
                model_version = excluded.model_version;

        v_embed_count := v_embed_count + 1;
    end loop;

    -- =====================================================================
    -- 3. VAULT CONTENT-KEY WRAP — the owner-private self-access wrap (§4.1 step 7). One vault wrap
    --    per person; upsert on the 0002 partial unique index (the inferred (person_id) WHERE
    --    wrapped_under = 'vault_key', not a named constraint).
    -- =====================================================================
    insert into public.content_key_wrap (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
    values (p_person_id, 'vault_key', null, decode(p_vault_wrapped_content_key, 'base64'))
    on conflict (person_id) where (wrapped_under = 'vault_key')
        do update set wrapped_content_key = excluded.wrapped_content_key;

    -- =====================================================================
    -- 4. OPT-IN — minted directly as APPROVED. This is the self-family case: the caller is the
    --    Click's admin (gated above) opting in their OWN dependent, so the guardian half and the
    --    admin half are the same actor and the two-sided grant collapses to one inline commit. A
    --    cross-Click opt-in is NOT this path (it goes through opt_in_person -> the admin's queue).
    --    Upsert on (person, click); a prior rejected/opted_out row is re-approved here (a deliberate
    --    re-enrol), an already-approved one is a no-op. consent_ref stays NULL (0025 closed that door).
    -- =====================================================================
    insert into public.optin (person_id, click_id, state, consent_ref)
    values (p_person_id, p_click_id, 'approved', null)
    on conflict (person_id, click_id) do update
        set state = 'approved';

    -- =====================================================================
    -- 5. GROUP CONTENT-KEY WRAP — the SAME content key wrapped under the held Click group-key
    --    version, so a member (here, self) decrypts the person through the Click group key (§6.3 /
    --    §7.3). One group wrap per (person, version); upsert on the 0002 partial unique index.
    --    Written LAST, but inside the SAME transaction — there is no "roster visible before the
    --    wrap exists" window the granular flow had, because nothing commits until the whole body
    --    returns.
    -- =====================================================================
    insert into public.content_key_wrap (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
    values (p_person_id, 'group_key', p_group_key_version_id, decode(p_group_wrapped_content_key, 'base64'))
    on conflict (person_id, group_key_version_id) where (wrapped_under = 'group_key')
        do update set wrapped_content_key = excluded.wrapped_content_key;

    return p_person_id;
end;
$$;

comment on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text) is
    'data-model.md §7.3/§7.5/§7.7 — ATOMIC self-family enrolment: ONE transaction inserting the person + the caller''s primary guardianship + every embedding + the vault content-key wrap + an APPROVED opt-in + the group content-key wrap. All-or-nothing (any failure rolls the whole thing back), idempotent + resumable on the client-owned person id, auth-gated (caller must be a guardian of the person AND an admin of the target Click — the self-family case). E2EE/server-blind: name + age + templates are sealed ciphertext, the content key crosses only as wraps. The granular create_person/store_embedding/opt_in_person/approve_optin/put_content_key_wraps RPCs stay for their other callers; this is additive.';

-- ---------------------------------------------------------------------------
-- EXECUTE grants — authenticated only; revoke public + anon (match 0006 style).
-- ---------------------------------------------------------------------------
revoke execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text) from public, anon;
grant  execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text) to authenticated;
