-- 0124_organisation_licence_overlap_photographer_includes_streaming.sql
--
-- A21 (founder decision 2026-08-13). LICENCE OVERLAP GUARD for Organisation seats.
--
-- A photographer seat INCLUDES streaming (ADR-0042: R99 includes R49). Holding a
-- paid Organisation photographer seat AND a paid Organisation streaming seat on
-- the same account is therefore redundant and forbidden. The rule is Organisation
-- seats only — a self-funded / Apple streaming subscription alongside an
-- Organisation photographer seat remains the ADR-0055 §2.4 protected case, and
-- this migration invents no Apple-IAP cancellation.
--
-- THE INDEX IS THE ENFORCEMENT, matching 0119's posture: a rule living only in a
-- function body is one a second write path walks around. 0119 already enforces at
-- most one paid seat per (account, product). This adds at most one paid
-- Organisation seat per account across BOTH products.
--
-- Readable refusals (sponsor_stream_seat and friends) and the auto-drop of
-- streaming when a photographer seat is assigned live in
-- supabase/schema/functions/ (ADR-0050). This file owns the repair + the index.
--
-- REPAIR RULE: when an account holds both, KEEP the photographer seat(s) and
-- RELEASE every Organisation streaming seat. Ordered by (created_at, id). Uses
-- the revoke path (null assignee + _release_sponsored_receive), not a raw UPDATE,
-- so sponsored entitlements are restored rather than stranded. Notice is
-- suppressed during the repair for the same reason A21 suppresses it on the live
-- path: the surviving photographer seat continues to admit receive.
--
-- IDEMPOTENT AND REPLAYABLE. After one run the duplicate query matches nothing.

do $$
declare
    v_row    record;
    v_groups integer;
    v_freed  integer := 0;
begin
    select count(*) into v_groups
      from (
            select l.assignee_id
              from public.licence l
             where l.kind = 'paid'
               and l.assignee_id is not null
               and l.organisation_id is not null
             group by l.assignee_id
            having count(*) filter (where l.product = 'photographer') >= 1
               and count(*) filter (where l.product = 'streaming') >= 1
           ) t;

    if v_groups = 0 then
        raise notice '0124: no account holds both an Organisation photographer seat and an Organisation streaming seat; nothing to release.';
    else
        if to_regprocedure('public._release_sponsored_receive(uuid,uuid)') is null then
            raise exception
                '0124: % account(s) hold both Organisation photographer and streaming seats and must be '
                'repaired, but public._release_sponsored_receive does not exist yet. Apply '
                'supabase/schema/functions before replaying this migration.', v_groups;
        end if;

        -- Same suppression the live A21 helper uses: photographer includes streaming.
        perform set_config('myclick.suppress_sponsorship_notice', '1', true);

        for v_row in
            select l.id, l.assignee_id, l.organisation_id, l.created_at
              from public.licence l
             where l.kind = 'paid'
               and l.product = 'streaming'
               and l.organisation_id is not null
               and l.assignee_id is not null
               and exists (
                    select 1 from public.licence p
                     where p.assignee_id = l.assignee_id
                       and p.kind = 'paid'
                       and p.product = 'photographer'
                       and p.organisation_id is not null
               )
             order by l.assignee_id, l.created_at, l.id
        loop
            perform 1 from public.licence x where x.id = v_row.id for update;

            update public.licence set assignee_id = null where id = v_row.id;
            perform public._release_sponsored_receive(v_row.id, v_row.assignee_id);

            perform public._audit_append(
                null,
                'organisation.streaming_superseded_by_photographer',
                'organisation',
                v_row.organisation_id,
                jsonb_build_object(
                    'licence_id',  v_row.id,
                    'account_id',  v_row.assignee_id,
                    'assigned_at', v_row.created_at,
                    'reason',      'photographer_includes_streaming',
                    'migration',   '0124'
                )
            );

            v_freed := v_freed + 1;
            raise notice '0124 released: licence=% account=% organisation=% assigned_at=%',
                v_row.id, v_row.assignee_id, v_row.organisation_id, v_row.created_at;
        end loop;

        raise notice '0124: % Organisation streaming seat(s) released across % account(s) that also held photographer.',
            v_freed, v_groups;
    end if;
end $$;

create unique index if not exists licence_one_paid_organisation_seat_per_assignee
    on public.licence (assignee_id)
    where kind = 'paid'
      and organisation_id is not null
      and assignee_id is not null;

comment on index public.licence_one_paid_organisation_seat_per_assignee is
    'A21 (founder decision 2026-08-13) — at most one paid Organisation seat per account, across photographer AND streaming. '
    'A photographer seat includes streaming (ADR-0042), so holding both Organisation products is redundant and forbidden. '
    'NOT applicable to personal / Apple seats (organisation_id null): a self-funded Streaming subscription alongside an '
    'Organisation photographer seat is what ADR-0055 §2.4 protects on purpose. On the INDEX and not only in function '
    'bodies, because a rule living in a function body is one a second write path walks around. Complements 0119''s '
    'per-product index; does not replace it.';

do $$
declare
    v_left integer;
begin
    select count(*) into v_left
      from (
            select l.assignee_id
              from public.licence l
             where l.kind = 'paid'
               and l.assignee_id is not null
               and l.organisation_id is not null
             group by l.assignee_id
            having count(*) > 1
           ) t;

    if v_left <> 0 then
        raise exception '0124: % account(s) still hold more than one paid Organisation seat after the repair', v_left;
    end if;

    if not exists (select 1 from pg_indexes
                    where schemaname = 'public'
                      and indexname  = 'licence_one_paid_organisation_seat_per_assignee') then
        raise exception '0124: the one-paid-Organisation-seat-per-account index was not created';
    end if;
end $$;
