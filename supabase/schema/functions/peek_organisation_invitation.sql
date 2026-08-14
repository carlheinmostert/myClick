-- public.peek_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- peek_organisation_invitation(token) -> zero or one row
--
-- Preview before joining. NO membership gate — the invitee is not a member yet,
-- so no gate could apply: a live token IS the authorisation.
--
-- FAILURE IS AN EMPTY RESULT, NEVER AN EXCEPTION. Invalid, unknown, malformed,
-- expired, revoked and used-up all return zero rows, exactly as peek_invite does.
-- A preview must not let a caller distinguish "wrong token" from "expired token".
--
-- WHY plpgsql RATHER THAN language sql. An organisation token arrives from a web
-- URL, so it can be arbitrary text. peek_invite casts straight to uuid and a
-- malformed token therefore raises 22P02 invalid_text_representation — a real
-- error where the contract promises silence. The shape guard below is checked
-- BEFORE the cast, which a WHERE-clause regex could not guarantee.
--
-- THE NAME IS THE REAL NAME. peek_invite returns a derived 'Click <id-stub>'
-- placeholder only because click.name became ciphertext (0023) and a non-member
-- holds no group key (0024). An organisation name is plaintext business
-- information and is the entire point of previewing an invitation. Do not copy
-- the placeholder here.
-- ---------------------------------------------------------------------------
create or replace function public.peek_organisation_invitation(p_invitation_token text)
returns table (
    organisation_id   uuid,
    organisation_name text,
    offered_role      public.organisation_role,
    member_count      integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        return;   -- not a well-formed token: empty result, never an exception
    end if;

    return query
    select o.id,
           o.name,
           i.role,
           (select count(*)::integer
              from public.organisation_membership m
             where m.organisation_id = o.id and m.state = 'active')
      from public.organisation_invitation i
      join public.organisation o on o.id = i.organisation_id
     -- The liveness predicate. accept_organisation_invitation re-checks this
     -- identical set and raises on each clause; keep the two in step.
     where i.id = p_invitation_token::uuid
       and i.revoked_at is null
       and i.expiry >= now()
       and (i.max_uses is null or i.used_count < i.max_uses)
       and o.state = 'active';
end;
$$;

comment on function public.peek_organisation_invitation(text) is
    'ADR-0055 — previews an organisation invitation before joining. No membership gate: a live token is the authorisation. Returns the REAL organisation name (an organisation is outside the encryption boundary; the Click id-stub placeholder is a group-key workaround and is not copied). Invalid, malformed, expired, revoked or used-up all yield ZERO ROWS, never an exception.';

-- A20: the org-invite landing page must name the Organisation before sign-in.
-- Possession of the token is the authorisation (same as accept); organisation
-- names are plaintext outside the encryption boundary (ADR-0055). Anon gets the
-- peek; accept remains authenticated-only.
revoke execute on function public.peek_organisation_invitation(text) from public;
grant execute on function public.peek_organisation_invitation(text) to anon, authenticated;
