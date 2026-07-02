-- 0061_create_invite_member_gated.sql
--
-- Click Hub C7 — any active member may share an invite; admin gates admission (admit_member),
-- not invite minting. The hub ShareInviteButton already exposes share to every member; the
-- create_invite RPC was still is_admin-gated (0007/0016/0027), so non-admin taps failed with
-- "Couldn't make an invite".
--
-- Gate change: is_admin → is_member (active membership only; pending joiners still blocked).

create or replace function public.create_invite(
    p_click_id                 uuid,
    p_expiry                   timestamptz default (now() + interval '7 days'),
    p_inviter_name_ciphertext  text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_token uuid;
begin
    if not public.is_member(p_click_id) then
        raise exception 'create_invite: caller is not a member of %', p_click_id;
    end if;
    insert into public.invite (click_id, created_by, expiry, inviter_name_ciphertext)
    values (
        p_click_id,
        auth.uid(),
        p_expiry,
        decode(nullif(p_inviter_name_ciphertext, ''), 'base64')
    )
    returning id into v_token;
    return v_token::text;
end;
$$;

comment on function public.create_invite(uuid, timestamptz, text) is
    'data-model.md §7.4 / §9.6 — mints a durable, revocable invite (is_member-gated: any active member may share; admin still gates admission via admit_member); returns the invite id as the shareable token. Stores inviter_name_ciphertext (base64, group-key-sealed) when provided.';
