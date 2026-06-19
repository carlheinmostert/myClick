-- 0015_store_embedding_base64_decode.sql
--
-- store_embedding stored the client's base64 STRING verbatim into the bytea column
-- (no decode), so a 2076-byte sealed embedding landed as its 2768-char base64 text --
-- which the content key then could not open (the keys were fine; the ciphertext was
-- double-encoded). put_content_key_wraps already decode()s base64 in-SQL; make
-- store_embedding match: take the ciphertext as base64 TEXT and decode it. The client
-- already sends base64, so no app change is needed.
--
-- Reconciliation note (2026-06-19): applied DIRECTLY to production (wmfunnzchykqkkeuqmev)
-- during on-device Slice-3 testing once the double-encode was localized (decryptRoster
-- per-stage drop counts in a DEBUG banner), and the 10 already-stored rows were repaired
-- in place. This file records that change verbatim; the same SQL is applied to the
-- Supabase staging branch to keep them in sync. This migration MUST run after 0014
-- (which leaves store_embedding with a bytea param at the 0..63 cap); it drops that
-- overload and recreates store_embedding with a base64 TEXT param. Safe to re-run
-- (drop ... if exists; create or replace). See gotcha_postgres_bytea_param_no_base64_decode.
drop function if exists public.store_embedding(uuid, smallint, bytea, text);

create or replace function public.store_embedding(
    p_person_id      uuid,
    p_template_index smallint,
    p_ciphertext     text,     -- base64 (decoded in-SQL, matching put_content_key_wraps)
    p_model_version  text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id uuid;
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'store_embedding: caller is not a guardian of %', p_person_id;
    end if;
    if p_ciphertext is null or length(p_ciphertext) = 0 then
        raise exception 'store_embedding: ciphertext must not be null/empty';
    end if;
    if p_template_index < 0 or p_template_index > 63 then
        raise exception 'store_embedding: template_index must be 0..63';
    end if;

    insert into public.embedding (person_id, template_index, ciphertext, model_version)
    values (p_person_id, p_template_index, decode(p_ciphertext, 'base64'), p_model_version)
    on conflict (person_id, template_index) do update
        set ciphertext    = excluded.ciphertext,
            model_version = excluded.model_version
    returning id into v_id;

    return v_id;
end;
$$;

comment on function public.store_embedding(uuid, smallint, text, text) is
    'data-model.md §7.7 [P] -- stores one encrypted face template; ciphertext is base64 TEXT decoded in-SQL (matches put_content_key_wraps); is_guardian-gated; upserts the slot.';

revoke execute on function public.store_embedding(uuid, smallint, text, text) from public, anon;
grant  execute on function public.store_embedding(uuid, smallint, text, text) to authenticated;
