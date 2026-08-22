-- public.claim_account_notice_deliveries
--
-- CANONICAL DEFINITION (ADR-0050). This file is the single source of truth for this function:
-- edit it IN PLACE and git will diff it like any other source file, so a dropped line shows up
-- red in review instead of vanishing inside the database at apply time.
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- ---------------------------------------------------------------------------
-- claim_account_notice_deliveries(limit)
--   -> the rows the send-account-notices edge function should act on
--
-- Body copied from claim_approval_notification_deliveries (0063): the same
-- `for update skip locked` claim window, the same pending/stale-sending union,
-- the same attempt_count bump and locked_at stamp, the same bounded limit.
-- Three deliberate differences, each forced by this outbox being ACCOUNT-keyed
-- and EMAIL-channelled rather than device-keyed and push-channelled:
--
--   1. IT RESOLVES AN ADDRESS. account_notice_delivery deliberately stores no
--      email address (0108): auth.users is the only holder (0072 / 0081), so
--      the address is resolved HERE, at claim time, and handed to the sender.
--      Nothing is persisted BY THIS DRAIN, and this table holds no address. That
--      is the same posture 0081 carved, narrowed to what is still true of it:
--      ADR-0057 is a named exception elsewhere in the schema, and this drain
--      deliberately does not read it.
--
--   2. IT NEVER NAMES A PERSON (ADR-0056). actor_account_id is on the row and is
--      deliberately NOT returned. A staff member's display name is E2EE and
--      organisation_membership carries no name column, so the acting
--      administrator's EMAIL ADDRESS would be the only identifier the server
--      could resolve — and that is not something to hand to a parent. The notice
--      names the ORGANISATION, a business name the server legitimately holds
--      (0104). 0108's prose predates this narrowing; 0110 reconciles it.
--
--   3. IT CLAIMS UNDELIVERABLE ROWS TOO, and says why. An unconfirmed address
--      or a closed account must be marked `failed` with a legible reason, never
--      skipped. A filtering join would silently leave those rows pending
--      forever, so the joins are LEFT joins and the refusal is returned as
--      `undeliverable_reason` for the sender to stamp. recipient_email is NULL
--      whenever the row is undeliverable, so an unconfirmed address never even
--      reaches the sender (0081's rule, applied to the same column).
--
-- Grant to service_role only: this is the drain's boundary, not a client surface.
-- ---------------------------------------------------------------------------
create or replace function public.claim_account_notice_deliveries(p_limit integer default 50)
returns table (
    delivery_id          uuid,
    kind                 text,
    channel              text,
    organisation_id      uuid,
    organisation_name    text,
    -- Carried so the sender can refuse to mail a real person on a rig's behalf. It is
    -- read, not decided, here: the refusal itself lives in email-core.mjs beside the
    -- reserved-name one, because that is the single function every send passes through.
    -- NOT NULL-able by construction below: a missing organisation reads as false, which
    -- is the safe reading -- a personal notice with no organisation is not a rig send.
    organisation_is_test_rig boolean,
    recipient_email      text,
    occurred_at          timestamptz,
    undeliverable_reason text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    return query
    with claimed as (
        select d.id
          from public.account_notice_delivery d
         where (
                (d.state = 'pending' and d.available_at <= now())
                -- A sender that died mid-send leaves the row stuck in 'sending'
                -- with nothing to release it. Reclaim after 15 minutes, exactly
                -- as 0063 does, so a crashed worker costs a delay and not a
                -- permanently undelivered notice.
                or (d.state = 'sending' and d.locked_at < now() - interval '15 minutes')
           )
         order by d.created_at
         limit greatest(1, least(coalesce(p_limit, 50), 100))
         for update skip locked
    ),
    updated as (
        update public.account_notice_delivery d
           set state = 'sending',
               locked_at = now(),
               attempt_count = d.attempt_count + 1,
               updated_at = now()
          from claimed
         where d.id = claimed.id
         returning d.id,
                   d.kind,
                   d.channel,
                   d.organisation_id,
                   d.target_account_id,
                   d.occurred_at
    )
    select u.id,
           u.kind,
           u.channel,
           u.organisation_id,
           o.name,
           -- coalesce, not the bare column: o is LEFT joined, so a notice with no
           -- organisation yields NULL, and NULL is not "this is a rig". False is.
           coalesce(o.is_test_rig, false),
           -- auth.users.email is `character varying` and this function declares
           -- `recipient_email text`; plpgsql type-checks RETURN QUERY strictly, so
           -- without the cast every call raises "structure of query does not match
           -- function result type" (the trap 0081 documents). Cast, do not drop it.
           case
               when a.closed_at is null
                and usr.email_confirmed_at is not null
                and o.id is not null
               then usr.email::text
           end,
           u.occurred_at,
           -- Fail-loud, in order of what a human would want to be told first.
           -- The organisation check is last because it is the only one that is
           -- about the message rather than the recipient: the copy names the
           -- organisation in three places, so a missing name is not something to
           -- paper over with a blank.
           case
               when a.id is null then 'recipient account no longer exists'
               when a.closed_at is not null then 'recipient account is closed'
               when usr.id is null then 'recipient has no auth record'
               when usr.email is null then 'recipient has no email address on their auth record'
               when usr.email_confirmed_at is null then 'recipient email address is not confirmed'
               when o.id is null then 'organisation no longer exists; the notice names the organisation and cannot be written without it'
           end
      from updated u
      -- LEFT, not INNER, on all three: an inner join would drop the undeliverable
      -- rows out of the result set, leaving them parked in 'sending' until the
      -- 15-minute reclaim picked them up again, forever. See note 3 above.
      -- account_notice_delivery.target_account_id has an ON DELETE CASCADE FK to
      -- public.account, so a.id null is unreachable today; it is still asserted
      -- rather than assumed.
      left join public.account a    on a.id = u.target_account_id
      left join auth.users usr      on usr.id = u.target_account_id
      left join public.organisation o on o.id = u.organisation_id
     order by u.id;
end;
$$;

comment on function public.claim_account_notice_deliveries(integer) is
    'ADR-0055 — service-role RPC for the send-account-notices edge function. Claims owed account notices (pending, plus sending rows stale past 15 minutes), stamps locked_at, bumps attempt_count, and returns the routing data: the organisation NAME plus the recipient address resolved on demand from auth.users and PERSISTED NOWHERE. Never returns the actor: the notice names the organisation, never a person. Undeliverable rows (closed account, missing or unconfirmed address, missing organisation) are returned WITH a reason rather than filtered out, so the sender marks them failed instead of leaving them stuck.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.claim_account_notice_deliveries(integer) from public, anon, authenticated;
grant execute on function public.claim_account_notice_deliveries(integer) to service_role;
