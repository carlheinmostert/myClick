-- public.store_embedding
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 3 time(s) across 0009_key_distribution.sql, 0014_widen_embedding_template_index_cap.sql, 0015_store_embedding_base64_decode.sql.
-- True-latest definition taken from 0015_store_embedding_base64_decode.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.store_embedding(uuid, smallint, text, text) from public, anon;
grant  execute on function public.store_embedding(uuid, smallint, text, text) to authenticated;
