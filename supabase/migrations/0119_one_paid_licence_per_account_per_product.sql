-- 0119_one_paid_licence_per_account_per_product.sql
--
-- AT MOST ONE PAID LICENCE PER (ACCOUNT, PRODUCT). Founder decision 2026-08-09; the
-- rule, its three carve-outs and its reasoning are docs/data-model.md §7.8, written
-- before this file so the index is implementing a rule rather than inventing one.
--
-- An account can never be ASSIGNED two photographer seats, nor two streaming seats,
-- from any combination of Organisations.
--
-- THE INDEX IS THE ENFORCEMENT, and the guards added to assign_licence,
-- transfer_licence, sponsor_stream_seat and propose_capture in the same change are
-- the readable refusals in front of it. §7.8 is explicit that both are wanted: a rule
-- living only in a function body is one a second write path walks around, and this
-- branch already has five writers of a non-null licence.assignee_id.
--
-- WHY kind = 'paid' IS NOT OPTIONAL AND IS THE LEG TO DEFEND IN REVIEW. create_account
-- mints every account a free_personal photographer licence with assignee_id set to
-- that same account (create_account.sql: `values ('free_personal', v_account_id,
-- v_account_id, null)`). Verified on staging 2026-08-12: five such rows. Drop the kind
-- leg and every organisation photographer collides with their own signup trial, and
-- the index cannot be created at all.
--
-- IT KEYS ON assignee_id, NOT ON "whoever benefits". _flow_bundled_gb also counts a
-- paid photographer licence a person OWNS while it is unassigned, so an account with
-- an unassigned personal seat plus an organisation seat still reads 400 GB. That is
-- outside what §7.8 constrains ("can never be ASSIGNED two ... seats") and is
-- deliberately left alone here: a personal subscription with seats = 5 mints five
-- unassigned licences owned by one account, so any key that folded owner_id in would
-- refuse ordinary inventory.
--
-- STAGING ALREADY VIOLATES THE INVARIANT, so a bare CREATE UNIQUE INDEX aborts the
-- apply mid-wave with a duplicate-key error naming an index nobody has heard of. One
-- account holds two photographer seats, from two different Organisations, assigned
-- six days apart, reached through ordinary use of the console. Verified read-only on
-- gjwsgizrruxhviuffhqj on 2026-08-12, matching what §7.8 recorded on 2026-08-09:
-- exactly one violating (account, product) group, no created_at tie inside it, and
-- zero paid streaming seats assigned to anybody.
--
-- CARL'S REPAIR RULE, decided rather than inferred: keep the EARLIEST paid seat per
-- (account, product) and release the rest. Ordered by (created_at, id) so a created_at
-- tie still has exactly one winner.
--
-- IT IS THE REVOKE PATH, NOT A RAW UPDATE. revoke_licence itself is unreachable from
-- here: it is is_licence_owner-gated and a migration has no auth.uid(). So this
-- replays its two-line body -- null the assignee, then public._release_sponsored_receive
-- -- which is exactly what remove_organisation_member's removal sweep does
-- (remove_organisation_member.sql:151-152). A raw UPDATE would strand a sponsored
-- parent at status 'active' with no seat funding them, which is the state that helper
-- exists to prevent.
--
-- AND THAT HELPER IS CANONICAL-FILE-ONLY. Migrations apply FIRST and
-- supabase/schema/functions SECOND (.github/workflows/supabase-sql-tests.yml, and the
-- deploy does the same), so on a from-zero replay it does not exist when this file
-- runs. A from-zero replay also has no licence rows, so nothing needs releasing and
-- the call is never reached -- plpgsql resolves a statement on first execution, not at
-- block compile. That is a coincidence, not a guarantee, so the pre-flight below says
-- so out loud instead of relying on it silently.
--
-- IDEMPOTENT AND REPLAYABLE, the property 0111 and 0112 were built for. After one run
-- the duplicate query matches nothing, so a second run releases nothing and the index
-- creation is a no-op. This repo hand-relays SQL to staging, and hand-relayed SQL is
-- precisely the SQL that gets pasted twice.

do $$
declare
    v_row    record;
    v_groups integer;
    v_freed  integer := 0;
begin
    select count(*) into v_groups
      from (select 1
              from public.licence
             where kind = 'paid'
               and assignee_id is not null
             group by assignee_id, product
            having count(*) > 1) t;

    if v_groups = 0 then
        raise notice '0119: no (account, product) holds more than one paid seat; nothing to release.';
    else
        -- PRE-FLIGHT. The one condition this file cannot resolve on its own: it has
        -- seats to release and the release path does not exist yet. Fail loud rather
        -- than inlining a second copy of the entitlement restore, and rather than a
        -- raw UPDATE that leaves a sponsored parent active with nothing funding them.
        if to_regprocedure('public._release_sponsored_receive(uuid,uuid)') is null then
            raise exception
                '0119: % (account, product) group(s) hold more than one paid seat and must be '
                'repaired, but public._release_sponsored_receive does not exist yet. Apply '
                'supabase/schema/functions before replaying this migration.', v_groups;
        end if;

        for v_row in
            select r.id, r.assignee_id, r.product, r.organisation_id, r.owner_id, r.created_at
              from (
                    select l.id, l.assignee_id, l.product, l.organisation_id, l.owner_id, l.created_at,
                           row_number() over (partition by l.assignee_id, l.product
                                              order by l.created_at, l.id) as rn
                      from public.licence l
                     where l.kind = 'paid'
                       and l.assignee_id is not null
                   ) r
             where r.rn > 1
             order by r.assignee_id, r.product, r.created_at, r.id
        loop
            -- _release_sponsored_receive's header states its one rule for a new
            -- caller: take the seat's LICENCE lock before calling it, so the
            -- ORGANISATION -> LICENCE -> STREAM_ENTITLEMENT order is never inverted.
            -- A window function cannot carry FOR UPDATE, so the lock is taken here
            -- rather than in the query that picked the row.
            perform 1 from public.licence l where l.id = v_row.id for update;

            update public.licence set assignee_id = null where id = v_row.id;
            perform public._release_sponsored_receive(v_row.id, v_row.assignee_id);

            perform public._audit_append(
                null,
                'organisation.seat_released_duplicate',
                'organisation',
                v_row.organisation_id,
                jsonb_build_object('licence_id',  v_row.id,
                                   'account_id',  v_row.assignee_id,
                                   'product',     v_row.product,
                                   'assigned_at', v_row.created_at,
                                   'migration',   '0119'));

            v_freed := v_freed + 1;
            raise notice '0119 released: licence=% product=% account=% organisation=% assigned_at=%',
                v_row.id, v_row.product, v_row.assignee_id, v_row.organisation_id, v_row.created_at;
        end loop;

        raise notice '0119: % duplicate paid seat(s) released across % (account, product) group(s).',
            v_freed, v_groups;
    end if;
end $$;

create unique index if not exists licence_one_paid_seat_per_assignee_product
    on public.licence (assignee_id, product)
    where kind = 'paid' and assignee_id is not null;

comment on index public.licence_one_paid_seat_per_assignee_product is
    'docs/data-model.md §7.8 (founder decision 2026-08-09) - at most one PAID licence per (account, product). '
    'An account can never be ASSIGNED two photographer seats, nor two streaming seats, from any combination of '
    'Organisations. NOT one paid licence per account: a self-funded Streaming subscription alongside an '
    'Organisation photographer seat is two paid licences on one account and is what ADR-0055 section 2.4 protects '
    'on purpose. NOT applicable to free_personal, which create_account mints for every account with assignee_id '
    'set to itself - drop the kind leg and every organisation photographer collides with their own signup trial. '
    'Keyed on assignee_id only: a personal subscription mints its unassigned seats under one owner, so folding '
    'owner_id in would refuse ordinary inventory. On the INDEX and not only in assign_licence, because a rule '
    'living in a function body is one a second write path walks around.';

-- The invariant holds after the repair, and the index really was created. Asserted so
-- a regression fails the DEPLOY rather than only a test, which is 0112's idiom.
do $$
declare
    v_left integer;
begin
    select count(*) into v_left
      from (select 1
              from public.licence
             where kind = 'paid'
               and assignee_id is not null
             group by assignee_id, product
            having count(*) > 1) t;

    if v_left <> 0 then
        raise exception '0119: % (account, product) group(s) still hold more than one paid seat after the repair', v_left;
    end if;

    if not exists (select 1 from pg_indexes
                    where schemaname = 'public'
                      and indexname  = 'licence_one_paid_seat_per_assignee_product') then
        raise exception '0119: the one-paid-seat-per-product index was not created';
    end if;
end $$;
