-- public._enqueue_account_notice
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _enqueue_account_notice(account, kind, channel, organisation, licence, actor)
--   -> rows written
--
-- Records that a notice is OWED to an account. Slice 2's delivery drains it.
-- Body copied from _enqueue_approval_notification_for_account: the same
-- allow-list validation, the same ON CONFLICT re-arm against the live-unique
-- key, the same row_count return.
--
-- RE-ARM, NOT DUPLICATE. A parent whose sponsorship lapses, is re-sponsored and
-- lapses again gets ONE email describing the most recent lapse — so the update
-- refreshes occurred_at, the actor and the seat, and clears any prior error.
-- Because the unique index is partial on ('pending','sending'), sent and failed
-- history is retained and never blocks a genuinely new later notice.
--
-- THIS TABLE never stores an address. The row keys on target_account_id;
-- auth.users remains the only holder of a LIVE address, and resolving it is the
-- deferred claim RPC's job (see 0072 / 0081 for the posture this preserves).
--
-- That is a statement about account_notice_delivery, not about the schema.
-- ADR-0057 records a SNAPSHOT address on organisation_membership. That is a
-- different fact for a different purpose and it is NOT a source for delivery —
-- the address is still resolved from auth.users at claim time, so a queued notice
-- cannot be sent to an address a closed account no longer holds.
--
-- Internal: revoked from every client role, granted to nobody.
-- ---------------------------------------------------------------------------
create or replace function public._enqueue_account_notice(
    p_account_id       uuid,
    p_kind             text,
    p_channel          text default 'email',
    p_organisation_id  uuid default null,
    p_licence_id       uuid default null,
    p_actor_account_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer := 0;
begin
    if p_account_id is null then
        return 0;
    end if;
    if p_kind not in ('sponsorship-withdrawn') then
        raise exception '_enqueue_account_notice: unsupported kind %', p_kind;
    end if;
    if coalesce(p_channel, 'email') not in ('email') then
        raise exception '_enqueue_account_notice: unsupported channel %', p_channel;
    end if;

    insert into public.account_notice_delivery (
        target_account_id,
        channel,
        kind,
        organisation_id,
        licence_id,
        actor_account_id,
        occurred_at
    )
    values (
        p_account_id,
        coalesce(p_channel, 'email'),
        p_kind,
        p_organisation_id,
        p_licence_id,
        p_actor_account_id,
        now()
    )
    on conflict (target_account_id, channel, kind,
                 coalesce(organisation_id, '00000000-0000-0000-0000-000000000000'::uuid))
        where state in ('pending', 'sending')
    do update set
        occurred_at      = excluded.occurred_at,
        licence_id       = excluded.licence_id,
        actor_account_id = excluded.actor_account_id,
        available_at     = now(),
        updated_at       = now(),
        last_error       = null;

    get diagnostics v_count = row_count;
    return v_count;
end;
$$;

comment on function public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid) is
    'ADR-0055 — internal helper: records that a notice is OWED to an account, for slice 2''s email delivery to drain. Re-arms an existing live row rather than duplicating. Keys on target_account_id and NEVER stores an email address.';

revoke execute on function public._enqueue_account_notice(uuid, text, text, uuid, uuid, uuid) from public, anon, authenticated;
