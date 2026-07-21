-- public.enrol_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0036_enrol_person.sql, 0079_structured_person_name.sql.
-- True-latest definition taken from 0079_structured_person_name.sql.

create or replace function public.enrol_person(
    p_person_id                 uuid,
    p_display_name_ciphertext   text,                    -- base64, AES-256-GCM(display name) under the content key (0020)
    p_age_band_ciphertext       text,                    -- base64, AES-256-GCM(age-band label) under the SAME key (0025); NULL allowed (unset)
    p_is_self                   boolean,
    p_click_id                  uuid,                    -- the target (own family) Click — the enrol opts the person in here
    p_group_key_version_id      uuid,                    -- the held group-key version the group wrap is sealed under
    p_embeddings                jsonb,                   -- [{ template_index, ciphertext (base64) }, ...]
    p_vault_wrapped_content_key text,                    -- base64, content key wrapped under the owner's vault key
    p_group_wrapped_content_key text,                    -- base64, the SAME content key wrapped under the Click group key
    p_model_version             text,
    p_first_name_ciphertext     text default null,       -- base64, AES-256-GCM(first name) under the SAME content key (0079)
    p_surname_ciphertext        text default null        -- base64, AES-256-GCM(surname) under the SAME content key (0079); NULL ⇒ no surname (optional)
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
    if not exists (
        select 1 from public.group_key_version gkv
        where gkv.id = p_group_key_version_id and gkv.click_id = p_click_id
    ) then
        raise exception 'enrol_person: group_key_version % does not belong to click %',
            p_group_key_version_id, p_click_id;
    end if;

    -- ----- AUTH GATE 2: the caller must ADMIN the target Click -----
    if not public.is_admin(p_click_id) then
        raise exception 'enrol_person: caller is not an admin of click % (enrol_person is the self-family path; a cross-Click opt-in goes through opt_in_person + approval)', p_click_id;
    end if;

    -- =====================================================================
    -- 1. PERSON — idempotent mint at the client-supplied id (the phone owns the id, 0013).
    -- =====================================================================
    if exists (select 1 from public.person p where p.id = p_person_id) then
        -- Resume path. Only a guardian may "re-enrol" this id (idempotent); anyone else is rejected.
        if not public.is_guardian(p_person_id) then
            raise exception 'enrol_person: person % belongs to another account', p_person_id;
        end if;
        -- Re-affirm the name/age ciphertext idempotently (a retry after a transient failure may carry a
        -- freshly re-sealed payload; replace in place, never a plaintext). is_self is left as-is on resume.
        -- The STRUCTURED pair (0079) is COALESCED, not replaced: a re-enrol / re-import that carries no
        -- structured name (an older client, or a biometrics-only re-sync) must never wipe the surname the
        -- family already captured. Absent means "unchanged", never "delete".
        update public.person
           set display_name_ciphertext = decode(p_display_name_ciphertext, 'base64'),
               age_band_ciphertext      = decode(nullif(p_age_band_ciphertext, ''), 'base64'),
               first_name_ciphertext    = coalesce(
                   decode(nullif(p_first_name_ciphertext, ''), 'base64'),
                   first_name_ciphertext),
               surname_ciphertext       = coalesce(
                   decode(nullif(p_surname_ciphertext, ''), 'base64'),
                   surname_ciphertext)
         where id = p_person_id;
    else
        -- First create: mint the person at the client-supplied id. The legacy display_name + age_band
        -- columns are pinned to NON-PII placeholders; the REAL name + age band + structured name live only
        -- in the ciphertext columns. THIS IS THE FAMILY CAPTURE: the structured name is born here and every
        -- Click the child later joins inherits THIS row.
        insert into public.person (
            id, display_name, display_name_ciphertext, is_self, age_band, age_band_ciphertext,
            first_name_ciphertext, surname_ciphertext)
        values (
            p_person_id,
            'Person ' || substr(replace(p_person_id::text, '-', ''), 1, 4),
            decode(p_display_name_ciphertext, 'base64'),
            coalesce(p_is_self, false),
            'unknown',
            decode(nullif(p_age_band_ciphertext, ''), 'base64'),
            decode(nullif(p_first_name_ciphertext, ''), 'base64'),
            decode(nullif(p_surname_ciphertext, ''), 'base64'));

        -- The caller's PRIMARY guardianship. Idempotent on (account, person).
        insert into public.guardianship (account_id, person_id, role)
        values (v_account_id, p_person_id, 'primary')
        on conflict (account_id, person_id) do nothing;
    end if;

    -- =====================================================================
    -- 2. EMBEDDINGS — every sealed template, decoded in-SQL (store_embedding 0015 pattern).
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
    -- 3. VAULT CONTENT-KEY WRAP — the owner-private self-access wrap (§4.1 step 7).
    -- =====================================================================
    insert into public.content_key_wrap (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
    values (p_person_id, 'vault_key', null, decode(p_vault_wrapped_content_key, 'base64'))
    on conflict (person_id) where (wrapped_under = 'vault_key')
        do update set wrapped_content_key = excluded.wrapped_content_key;

    -- =====================================================================
    -- 4. OPT-IN — minted directly as APPROVED (the self-family case).
    -- =====================================================================
    insert into public.optin (person_id, click_id, state, consent_ref)
    values (p_person_id, p_click_id, 'approved', null)
    on conflict (person_id, click_id) do update
        set state = 'approved';

    -- =====================================================================
    -- 5. GROUP CONTENT-KEY WRAP — the SAME content key under the held Click group-key version.
    --    This is the wrap that makes INHERITANCE work: a member of any Click holding a `.group` wrap of
    --    this person's content key recovers the key and opens the SAME structured name captured here.
    -- =====================================================================
    insert into public.content_key_wrap (person_id, wrapped_under, group_key_version_id, wrapped_content_key)
    values (p_person_id, 'group_key', p_group_key_version_id, decode(p_group_wrapped_content_key, 'base64'))
    on conflict (person_id, group_key_version_id) where (wrapped_under = 'group_key')
        do update set wrapped_content_key = excluded.wrapped_content_key;

    return p_person_id;
end;
$$;

comment on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text, text, text) is
    'data-model.md §7.3/§7.5/§7.7 — ATOMIC self-family enrolment: ONE transaction inserting the person + the caller''s primary guardianship + every embedding + the vault content-key wrap + an APPROVED opt-in + the group content-key wrap. All-or-nothing, idempotent + resumable on the client-owned person id, auth-gated (guardian of the person AND admin of the target Click). THIS IS THE FAMILY CAPTURE POINT for the structured name (0079): the first name + surname arrive as BASE64 CIPHERTEXT sealed under the SAME content key, at the same instant, as the templates + display name + age band, so the audience is identical; every Click the child later joins INHERITS this one person row and never re-captures. The structured params are trailing + defaulted (a pre-0079 10-arg caller is unaffected), and on a RESUME they are COALESCED so a biometrics-only re-sync can never wipe a captured surname. E2EE/server-blind throughout.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ---------------------------------------------------------------------------
-- EXECUTE grants — authenticated only; revoke public + anon (match 0006 style).
-- ---------------------------------------------------------------------------
revoke execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text) from public, anon;
grant  execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text) to authenticated;
revoke execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text, text, text) from public, anon;
grant  execute on function public.enrol_person(uuid, text, text, boolean, uuid, uuid, jsonb, text, text, text, text, text)  to authenticated;
