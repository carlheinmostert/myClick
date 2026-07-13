-- 0052_streaming_click_settings.sql — admin setters + read extensions for streaming Click-settings.
-- Additive + idempotent. Columns/base RPCs already exist on staging (audit branch); this adds the
-- two setters, flips receive_scope default to 'mine', and extends the three reads to return new cols.

alter table public.membership
    alter column receive_scope set default 'mine';

comment on column public.membership.receive_scope is
    'data-model.md §7.4 / PROTOCOL.md §11 — how much of a Click''s stream this member RECEIVES: off (nothing) | mine (only photos of the member''s own people) | all (every streamed photo; school-category Clicks only). Set by the member via set_receive_scope. DEFAULT is ''mine'' (migration 0052) so a new member receives their own people''s photos by default; existing rows are unchanged.';

create or replace function public.set_streaming_enabled(
    p_click_id uuid,
    p_enabled  boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_category public.click_category;
begin
    if p_click_id is null or p_enabled is null then
        raise exception 'set_streaming_enabled: click_id and enabled are both required'
            using errcode = '23502';
    end if;

    select category into v_category
      from public.click
     where id = p_click_id;
    if not found then
        raise exception 'set_streaming_enabled: click % not found', p_click_id;
    end if;

    if not public.is_admin(p_click_id) then
        raise exception 'set_streaming_enabled: caller is not an admin of %', p_click_id
            using errcode = '42501';
    end if;

    if v_category = 'family' then
        raise exception 'set_streaming_enabled: family Clicks do not stream (a family photo goes to Apple Photos only)';
    end if;

    update public.click
       set streaming_enabled = p_enabled
     where id = p_click_id;
    if not found then
        raise exception 'set_streaming_enabled: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.set_streaming_enabled(uuid, boolean) is
    'data-model.md §7.4 / PROTOCOL.md §11 — turns a Click''s photo streaming on/off (is_admin-gated). Rejects a FAMILY-category Click fail-loud: a family photo goes to Apple Photos only and never streams. Null args raise 23502; non-admin raises 42501.';

create or replace function public.set_stream_ttl_days(
    p_click_id uuid,
    p_days     int
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if p_click_id is null or p_days is null then
        raise exception 'set_stream_ttl_days: click_id and days are both required'
            using errcode = '23502';
    end if;

    if not public.is_admin(p_click_id) then
        raise exception 'set_stream_ttl_days: caller is not an admin of %', p_click_id
            using errcode = '42501';
    end if;

    if p_days < 7 or p_days > 90 then
        raise exception 'set_stream_ttl_days: days must be between 7 and 90 (got %)', p_days
            using errcode = '23514';
    end if;

    update public.click
       set stream_ttl_days = p_days
     where id = p_click_id;
    if not found then
        raise exception 'set_stream_ttl_days: click % not found', p_click_id;
    end if;
end;
$$;

comment on function public.set_stream_ttl_days(uuid, int) is
    'data-model.md §7.4 / PROTOCOL.md §11 — sets a Click''s stream TTL in days (is_admin-gated). Re-validates the 7..90 bound fail-loud (the column CHECK is the backstop): out of range raises 23514, null args 23502, non-admin 42501.';

drop function if exists public.list_my_clicks();

create or replace function public.list_my_clicks()
returns table (
    click_id                    uuid,
    name_ciphertext             text,
    name_needs_backfill         boolean,
    name_plaintext_for_backfill text,
    category                    public.click_category,
    can_capture                 boolean,
    is_admin                    boolean,
    state                       public.membership_state,
    member_count                integer,
    streaming_enabled           boolean,
    stream_ttl_days             integer
)
language sql
stable
security definer
set search_path = ''
as $$
    select c.id                                  as click_id,
           encode(c.name_ciphertext, 'base64')   as name_ciphertext,
           (c.name_ciphertext is null)           as name_needs_backfill,
           case when c.name_ciphertext is null then c.name else null end
                                                 as name_plaintext_for_backfill,
           c.category                            as category,
           m.can_capture                         as can_capture,
           m.is_admin                            as is_admin,
           m.state                               as state,
           (select count(*)::integer
              from public.membership m2
             where m2.click_id = c.id
               and m2.state = 'active')           as member_count,
           c.streaming_enabled                   as streaming_enabled,
           c.stream_ttl_days                     as stream_ttl_days
      from public.membership m
      join public.click c on c.id = m.click_id
     where m.account_id = auth.uid()
       and m.state in ('active', 'pending')
       and c.archived_at is null
     order by c.created_at;
$$;

comment on function public.list_my_clicks() is
    'data-model.md §7.4 / PROTOCOL.md §11 — the caller''s Clicks for the browse list (member-scoped). Migration 0052 also returns streaming_enabled + stream_ttl_days from the same click row.';

drop function if exists public.list_click_members(uuid);

create or replace function public.list_click_members(p_click_id uuid)
returns table (
    account_id              uuid,
    is_admin                boolean,
    can_capture             boolean,
    member_name_ciphertext  text,
    member_name_version     integer,
    receive_scope           public.receive_scope
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.is_admin,
           m.can_capture,
           encode(m.member_name_ciphertext, 'base64') as member_name_ciphertext,
           m.member_name_version,
           m.receive_scope
    from public.membership m
    where m.click_id = p_click_id
      and m.state = 'active'
      and public.is_member(p_click_id)
    order by m.created_at;
$$;

comment on function public.list_click_members(uuid) is
    'data-model.md §7.4 / §9.6 / PROTOCOL.md §11 — lists a Click''s ACTIVE members; is_member-gated. Migration 0052 also returns receive_scope (off | mine | all).';

drop function if exists public.list_click_recognised_people(uuid);

create or replace function public.list_click_recognised_people(p_click_id uuid)
returns table (
    person_id               uuid,
    display_name_ciphertext text,
    name_needs_backfill     boolean,
    group_key_version_id    uuid,
    wrapped_content_key     text,
    opted_in_at             timestamptz,
    distribute              boolean
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_member(p_click_id) then
        raise exception 'list_click_recognised_people: caller is not a member of %', p_click_id;
    end if;

    return query
        select distinct on (o.person_id)
               o.person_id                                   as person_id,
               encode(p.display_name_ciphertext, 'base64')   as display_name_ciphertext,
               (p.display_name_ciphertext is null)           as name_needs_backfill,
               ckw.group_key_version_id                      as group_key_version_id,
               encode(ckw.wrapped_content_key, 'base64')     as wrapped_content_key,
               o.opted_in_at                                 as opted_in_at,
               o.distribute                                  as distribute
          from public.optin o
          join public.person p
            on p.id = o.person_id
          left join public.content_key_wrap ckw
            on ckw.person_id = o.person_id
           and ckw.wrapped_under = 'group_key'
           and ckw.group_key_version_id in (
               select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
           )
         where o.click_id = p_click_id
           and o.state = 'approved'
         order by o.person_id, ckw.group_key_version_id desc nulls last;
end;
$$;

comment on function public.list_click_recognised_people(uuid) is
    'data-model.md §7.5/§7.9 / PROTOCOL.md §11 — lists a Click''s APPROVED recognised PEOPLE; is_member-gated. Migration 0052 also returns distribute (guardian-set).';

revoke execute on function public.set_streaming_enabled(uuid, boolean)        from public, anon;
grant  execute on function public.set_streaming_enabled(uuid, boolean)         to authenticated;
revoke execute on function public.set_stream_ttl_days(uuid, int)              from public, anon;
grant  execute on function public.set_stream_ttl_days(uuid, int)               to authenticated;
revoke execute on function public.list_my_clicks()                            from public, anon;
grant  execute on function public.list_my_clicks()                             to authenticated;
revoke execute on function public.list_click_members(uuid)                    from public, anon;
grant  execute on function public.list_click_members(uuid)                     to authenticated;
revoke execute on function public.list_click_recognised_people(uuid)          from public, anon;
grant  execute on function public.list_click_recognised_people(uuid)           to authenticated;;