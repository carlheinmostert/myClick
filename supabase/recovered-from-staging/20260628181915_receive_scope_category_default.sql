-- 0055_receive_scope_category_default.sql — see supabase/migrations/ for the
-- full header. A NEW member's default receive_scope now follows the Click
-- category: peer -> 'all' (symmetric trust cohort), school/family -> 'mine'.
-- Replaces create_click + join_click (membership-minting paths); does NOT change
-- the column DEFAULT and does NOT backfill existing rows (prod-safe).

create or replace function public.create_click(p_name_ciphertext text, p_category public.click_category)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_account_id uuid := auth.uid();
    v_click_id   uuid;
begin
    if v_account_id is null then
        raise exception 'create_click: no authenticated principal';
    end if;
    if p_name_ciphertext is null or length(trim(p_name_ciphertext)) = 0 then
        raise exception 'create_click: name_ciphertext must be non-empty (the name is sealed client-side; no plaintext name is accepted)';
    end if;

    insert into public.click (name, name_ciphertext, category)
    values ('Click', decode(p_name_ciphertext, 'base64'), p_category)
    returning id into v_click_id;

    update public.click
       set name = 'Click ' || substr(replace(v_click_id::text, '-', ''), 1, 4)
     where id = v_click_id;

    -- The creator is an active admin member, CAPTURE-ELIGIBLE under their own Click for ALL
    -- categories (eligibility, NOT the deferred billing licence; see docs/adr/0012).
    -- receive_scope follows the category (migration 0055): peer -> 'all', school/family -> 'mine'.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state, receive_scope)
    values (
        v_account_id, v_click_id, true, true, 'active',
        case when p_category = 'peer' then 'all'::public.receive_scope
             else 'mine'::public.receive_scope end
    );

    insert into public.group_key_version (click_id, version)
    values (v_click_id, 1);

    return v_click_id;
end;
$function$;

create or replace function public.join_click(p_invite_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_account_id    uuid := auth.uid();
    v_invite        public.invite%rowtype;
    v_membership_id uuid;
    v_inserted      boolean;
    v_category      public.click_category;
begin
    if v_account_id is null then
        raise exception 'join_click: no authenticated principal';
    end if;

    select * into v_invite from public.invite where id = p_invite_token::uuid;
    if not found then
        raise exception 'join_click: invalid invite';
    end if;
    if v_invite.revoked_at is not null then
        raise exception 'join_click: invite revoked';
    end if;
    if v_invite.expiry < now() then
        raise exception 'join_click: invite expired';
    end if;
    if v_invite.max_uses is not null and v_invite.used_count >= v_invite.max_uses then
        raise exception 'join_click: invite fully used';
    end if;

    -- Resolve the Click + its category in one read; absent/archived => raise (not silent).
    select c.category into v_category
      from public.click c
     where c.id = v_invite.click_id and c.archived_at is null;
    if not found then
        raise exception 'join_click: click % not found or archived', v_invite.click_id;
    end if;

    -- receive_scope on a FRESH join follows the category (migration 0055): peer -> 'all',
    -- school/family -> 'mine'. A re-joining member KEEPS their prior scope (conflict path
    -- updates only state).
    insert into public.membership (account_id, click_id, can_capture, is_admin, state, receive_scope)
    values (
        v_account_id, v_invite.click_id, false, false, 'pending',
        case when v_category = 'peer' then 'all'::public.receive_scope
             else 'mine'::public.receive_scope end
    )
    on conflict (account_id, click_id) do update
        set state = case
                      when public.membership.state = 'left' then 'pending'
                      else public.membership.state
                    end
    returning id, (xmax = 0) into v_membership_id, v_inserted;

    if v_inserted then
        update public.invite set used_count = used_count + 1 where id = v_invite.id;
    end if;

    return v_membership_id;
end;
$function$;

comment on column public.membership.receive_scope is
    'data-model.md §7.4 / PROTOCOL.md §11 — how much of a Click''s stream this member RECEIVES: off (nothing) | mine (only photos of the member''s own people) | all (every streamed photo). Set by the member via set_receive_scope. The ''all'' firehose is open to SYMMETRIC (family/peer) Clicks; in an ASYMMETRIC school Click only staff (is_admin or can_capture) may take it — an ordinary parent is capped at ''mine''. DEFAULT on a NEW membership follows the Click category (migration 0055): peer -> ''all'' (symmetric trust cohort), school/family -> ''mine''. The column DEFAULT (migration 0052, ''mine'') is the fail-closed backstop. Existing rows are unchanged by 0055.';

revoke execute on function public.create_click(text, public.click_category) from public, anon;
grant  execute on function public.create_click(text, public.click_category)  to authenticated;

revoke execute on function public.join_click(text)                          from public, anon;
grant  execute on function public.join_click(text)                           to authenticated;