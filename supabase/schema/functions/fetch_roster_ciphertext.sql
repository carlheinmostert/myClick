-- public.fetch_roster_ciphertext
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0009_key_distribution.sql.
-- True-latest definition taken from 0009_key_distribution.sql.

-- ---------------------------------------------------------------------------
-- fetch_roster_ciphertext(click_id)  [P]
--   Returns roster ciphertext for on-device recognition (§7.7, PROTOCOL.md
--   §7.3). MEMBERSHIP-GATED (§8.3.1): a member may fetch the Click's roster
--   ciphertext — secrecy beyond that is crypto-gated, not access-gated. Returns,
--   per approved-opt-in person, their embedding ciphertexts and the group-key
--   content-key wraps for this Click's versions. All opaque base64 bytea.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_roster_ciphertext(p_click_id uuid)
returns table (
    person_id            uuid,
    template_index       smallint,
    embedding_ciphertext text,   -- base64
    model_version        text,
    group_key_version_id uuid,
    wrapped_content_key  text    -- base64
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_member(p_click_id) then
        raise exception 'fetch_roster_ciphertext: caller is not a member of %', p_click_id;
    end if;

    return query
        select e.person_id,
               e.template_index,
               encode(e.ciphertext, 'base64'),
               e.model_version,
               ckw.group_key_version_id,
               encode(ckw.wrapped_content_key, 'base64')
          from public.optin o
          join public.embedding e on e.person_id = o.person_id
          join public.content_key_wrap ckw
            on ckw.person_id = o.person_id
           and ckw.wrapped_under = 'group_key'
           and ckw.group_key_version_id in (
               select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
           )
         where o.click_id = p_click_id
           and o.state = 'approved'
         order by e.person_id, e.template_index;
end;
$$;

comment on function public.fetch_roster_ciphertext(uuid) is
    'data-model.md §7.7 [P] / §8.3.1 — returns a Click''s roster ciphertext for on-device recognition; is_member-gated, opaque base64.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.fetch_roster_ciphertext(uuid)                                   from public, anon;
grant execute on function public.fetch_roster_ciphertext(uuid)                                    to authenticated;
