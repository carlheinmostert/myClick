-- public.mark_account_notice_delivery
--
-- CANONICAL DEFINITION (ADR-0050). This file is the single source of truth for this function:
-- edit it IN PLACE and git will diff it like any other source file, so a dropped line shows up
-- red in review instead of vanishing inside the database at apply time.
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- ---------------------------------------------------------------------------
-- mark_account_notice_delivery(delivery, state, error)
--   -> the state the row ended up in, or NULL if it was not claimed
--
-- Body copied from mark_approval_notification_delivery (0063): the same three
-- accepted states, the same `where state = 'sending'` guard on every path (a
-- row nobody claimed can never be marked), the same 5-minute-per-attempt backoff
-- capped at an hour, the same auto-conversion to `failed` on the fifth attempt.
--
-- ONE ADDITION, and it is the reason this is not just the approval function
-- with a different table name: THE NEWER-EVENT GUARD.
--
--   _enqueue_account_notice RE-ARMS a live row rather than inserting a second
--   one (0108's partial unique index). So an organisation that withdraws, is
--   re-sponsored, and withdraws again while the first email is in flight
--   refreshes occurred_at ON THE ROW THE SENDER IS HOLDING. Marking that row
--   `sent` would record the second lapse as delivered when only the first was
--   described -- the parent is never told about the second one, and no error is
--   raised anywhere. `occurred_at > locked_at` is exactly "an event landed after
--   this send began", so the row goes back to `pending` and is sent again.
--
--   It is not a failure, so it does not count against the five attempts, does
--   not back off, and does not set last_error. The predicate is written
--   `(occurred_at > locked_at) is true` so a NULL locked_at reads as "no newer
--   event" instead of poisoning the whole CASE (claim always stamps locked_at
--   under 'sending', so that is unreachable -- it is spelled out, not assumed).
--
-- Grant to service_role only: this is the drain's boundary, not a client surface.
-- ---------------------------------------------------------------------------
create or replace function public.mark_account_notice_delivery(
    p_delivery_id uuid,
    p_state       text,
    p_error       text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state text;
begin
    if p_state not in ('sent', 'failed', 'pending') then
        raise exception 'mark_account_notice_delivery: unsupported state %', p_state;
    end if;

    update public.account_notice_delivery
       set state = case
               -- THE NEWER-EVENT GUARD. A re-arm landed mid-send; do not swallow it.
               when p_state = 'sent' and (occurred_at > locked_at) is true then 'pending'
               when p_state = 'pending' and attempt_count >= 5 then 'failed'
               else p_state
           end,
           sent_at = case
               when p_state = 'sent' and (occurred_at > locked_at) is not true then now()
               else sent_at
           end,
           locked_at = null,
           last_error = case when p_state = 'sent' then null else nullif(p_error, '') end,
           available_at = case
               -- Re-armed mid-send: the newer event is owed NOW, not after a backoff.
               when p_state = 'sent' and (occurred_at > locked_at) is true then now()
               when p_state = 'pending' and attempt_count < 5 then
                   now() + (least(60, 5 * greatest(attempt_count, 1)) * interval '1 minute')
               else available_at
           end,
           updated_at = now()
     where id = p_delivery_id
       and state = 'sending'
     returning state into v_state;

    return v_state;
end;
$$;

comment on function public.mark_account_notice_delivery(uuid, text, text) is
    'ADR-0055 — service-role RPC for the send-account-notices edge function to mark a claimed account notice sent, failed, or pending for bounded retry, returning the final outbox state. Pending retries back off by attempt count and fail after five attempts. A ''sent'' mark is REFUSED when occurred_at moved past locked_at: a re-arm landed mid-send, so the row returns to pending and is sent again rather than recording an event nobody was told about.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.mark_account_notice_delivery(uuid, text, text) from public, anon, authenticated;
grant execute on function public.mark_account_notice_delivery(uuid, text, text) to service_role;
