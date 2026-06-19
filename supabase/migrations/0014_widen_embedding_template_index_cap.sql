-- 0014_widen_embedding_template_index_cap.sql
--
-- The per-person template cap was 6 (template_index 0..5), from when enrolment was
-- assumed to be exactly 6 base poses. The shipped enrolment is base (6) PLUS additive
-- eyewear-variant 6-pose sets, so a person legitimately has 10+ templates. Widen the cap
-- to 64 slots (base + up to ~9 variant sets). Each slot stays an opaque ciphertext;
-- variant semantics remain client-side. Existing rows (0..5) stay valid.
--
-- Reconciliation note (2026-06-19): this migration was applied DIRECTLY to the
-- production project (wmfunnzchykqkkeuqmev) during on-device Slice-2 testing, when an
-- enrolment legitimately produced >6 templates and store_embedding's 0..5 cap rejected
-- them. This file records that change in the repo verbatim; the same SQL is being applied
-- to the Supabase staging branch to keep the two in sync. Safe to re-run (drop ... if
-- exists; create or replace).
alter table public.embedding drop constraint if exists embedding_template_index_range;
alter table public.embedding add constraint embedding_template_index_range check (template_index between 0 and 63);

create or replace function public.store_embedding(
    p_person_id      uuid,
    p_template_index smallint,
    p_ciphertext     bytea,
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
    if p_ciphertext is null then
        raise exception 'store_embedding: ciphertext must not be null';
    end if;
    if p_template_index < 0 or p_template_index > 63 then
        raise exception 'store_embedding: template_index must be 0..63';
    end if;

    insert into public.embedding (person_id, template_index, ciphertext, model_version)
    values (p_person_id, p_template_index, p_ciphertext, p_model_version)
    on conflict (person_id, template_index) do update
        set ciphertext    = excluded.ciphertext,
            model_version = excluded.model_version
    returning id into v_id;

    return v_id;
end;
$$;

comment on table public.embedding is 'data-model.md §4.2 — one encrypted face template (base 6 poses + additive eyewear-variant sets, up to 64); opaque ciphertext.';
