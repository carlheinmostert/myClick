-- public.export_my_data
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0006_accounts_persons.sql.
-- True-latest definition taken from 0006_accounts_persons.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.export_my_data()                             from public, anon;
grant execute on function public.export_my_data()                              to authenticated;
