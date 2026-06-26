-- 0037_enrolment_crop_sidecar.sql
-- #473: server-store enrolment crop sidecars E2EE so an owner's enrolment imagery
-- survives uninstall+reinstall and device migration. PROTOCOL.md §4.8, data-model.md §4/§7.
-- The crop is AES-GCM-sealed under its own per-file key; that per-file key is wrapped under
-- the PERSON'S CONTENT KEY (vault-recoverable, §6.3) — not the device store key — so recovery
-- rides the existing vault escrow. The server holds only opaque ciphertext + the wrapped per-file
-- key; it never holds the content key, so it cannot decrypt the crop. One row per capture
-- (client-owned capture_id), 1:1 with the capture; person delete cascades. Additive + idempotent.
-- Mirrors store_embedding (0015) / fetch_my_person_vault_wrap (0029).

create table if not exists public.enrolment_crop_sidecar (
    capture_id       uuid primary key,
    person_id        uuid not null references public.person(id) on delete cascade,
    crop_ciphertext  bytea not null,
    wrapped_file_key bytea not null,
    model_version    text,
    created_at       timestamptz not null default now()
);

create index if not exists enrolment_crop_sidecar_person_idx
    on public.enrolment_crop_sidecar (person_id);

alter table public.enrolment_crop_sidecar enable row level security;
-- No direct table access; all reads/writes go through the SECURITY DEFINER RPCs below
-- (RLS enabled with no permissive policy => deny-all direct access).

create or replace function public.store_enrolment_crop_sidecar(
    p_capture_id       uuid,
    p_person_id        uuid,
    p_crop_ciphertext  text,
    p_wrapped_file_key text,
    p_model_version    text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id uuid;
    v_existing uuid;
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'store_enrolment_crop_sidecar: caller is not a guardian of %', p_person_id;
    end if;
    if p_crop_ciphertext is null or length(p_crop_ciphertext) = 0 then
        raise exception 'store_enrolment_crop_sidecar: crop_ciphertext must not be null/empty';
    end if;
    if p_wrapped_file_key is null or length(p_wrapped_file_key) = 0 then
        raise exception 'store_enrolment_crop_sidecar: wrapped_file_key must not be null/empty';
    end if;
    select person_id into v_existing from public.enrolment_crop_sidecar where capture_id = p_capture_id;
    if v_existing is not null and v_existing <> p_person_id then
        raise exception 'store_enrolment_crop_sidecar: capture % already belongs to a different person', p_capture_id;
    end if;

    insert into public.enrolment_crop_sidecar (capture_id, person_id, crop_ciphertext, wrapped_file_key, model_version)
    values (p_capture_id, p_person_id, decode(p_crop_ciphertext, 'base64'), decode(p_wrapped_file_key, 'base64'), p_model_version)
    on conflict (capture_id) do update
        set crop_ciphertext  = excluded.crop_ciphertext,
            wrapped_file_key = excluded.wrapped_file_key,
            model_version    = excluded.model_version
    returning capture_id into v_id;
    return v_id;
end;
$$;

comment on function public.store_enrolment_crop_sidecar(uuid, uuid, text, text, text) is
    'data-model.md §7 [P] -- stores one owned enrolment crop sidecar (opaque ciphertext + per-file key wrapped under the person content key); base64 decoded in-SQL; is_guardian-gated; idempotent upsert on capture_id (#473).';

create or replace function public.fetch_my_enrolment_crop_sidecars()
returns table (
    capture_id       uuid,
    person_id        uuid,
    crop_ciphertext  text,
    wrapped_file_key text,
    model_version    text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    select s.capture_id, s.person_id,
           encode(s.crop_ciphertext, 'base64'),
           encode(s.wrapped_file_key, 'base64'),
           s.model_version
      from public.enrolment_crop_sidecar s
     where public.is_guardian(s.person_id);
end;
$$;

comment on function public.fetch_my_enrolment_crop_sidecars() is
    'data-model.md §7 [P] -- returns all of the caller''s owned enrolment crop sidecars (opaque base64) for cold-start cache rebuild; is_guardian-gated per row (#473).';

create or replace function public.shred_enrolment_crop_sidecar(p_capture_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_person uuid;
begin
    select person_id into v_person from public.enrolment_crop_sidecar where capture_id = p_capture_id;
    if v_person is null then
        return false;
    end if;
    if not public.is_guardian(v_person) then
        raise exception 'shred_enrolment_crop_sidecar: caller is not a guardian of %', v_person;
    end if;
    delete from public.enrolment_crop_sidecar where capture_id = p_capture_id;
    return true;
end;
$$;

comment on function public.shred_enrolment_crop_sidecar(uuid) is
    'data-model.md §7 [P] -- crypto-shred companion: deletes one owned capture''s server crop blob; is_guardian-gated; idempotent (#473).';

revoke execute on function public.store_enrolment_crop_sidecar(uuid, uuid, text, text, text) from public, anon;
grant  execute on function public.store_enrolment_crop_sidecar(uuid, uuid, text, text, text) to authenticated;
revoke execute on function public.fetch_my_enrolment_crop_sidecars() from public, anon;
grant  execute on function public.fetch_my_enrolment_crop_sidecars() to authenticated;
revoke execute on function public.shred_enrolment_crop_sidecar(uuid) from public, anon;
grant  execute on function public.shred_enrolment_crop_sidecar(uuid) to authenticated;
