-- 0117_organisation_reservable_seat.sql
--
-- A SEAT CAN NOW BE HELD FOR SOMEBODY WHO HAS NOT ARRIVED YET.
--
-- Founder decision, 2026-08-09, reversing ADR-0058 section 5's deferral in his own
-- words: "The license should be assignable to a user in any state." An admin
-- inviting forty staff allocates every seat in one sitting and never comes back.
--
-- ONE COLUMN. The seat names the INVITATION it is held for, not an account.
--
-- AND THE REASON IS NOT THE ONE THE BRIEF GAVE, SO IT IS WORTH STATING CORRECTLY.
-- The deferral was recorded as "an invited person has no account row yet, because
-- create_account is iOS-only and nothing under web/ calls it, so there is nothing to
-- point the seat at". That premise does not hold:
-- invite_organisation_members_by_email REFUSES to mint an invitation for an address
-- with no confirmed open account -- outcome 'no_account_yet' -- precisely because
-- the console has no signup rail. So every addressed invitation names somebody who
-- already HAS an account, and assignee_id could physically have been pointed at it.
--
-- The real obstacles are two, and both are about MEANING rather than availability:
--   1. There is no organisation_membership row for an invited person, and 0114
--      deliberately added no 'invited' value to organisation_member_state (an
--      invitation names an ADDRESS, not an account). assign_licence's D8 guard and
--      sponsor_stream_seat's both require an ACTIVE membership, so assignee_id is
--      unreachable for them by design, not by accident.
--   2. assignee_id means "this person HOLDS this seat" everywhere it is read --
--      _flow_bundled_gb grants 200 GB off it, _licence_applies_to_click grants
--      capture off it, _stream_entitlement_admits and _flow_pool_for_publisher both
--      key on it. Pointing it at somebody who has not arrived would hand them the
--      bundle and the entitlement early, which is exactly what a HELD seat must not
--      do.
-- A separate column keeps "allocated to" and "held by" as two different facts, and
-- the invitation is also the thing that CANCELS and EXPIRES, which is what gives the
-- release below a predicate to derive from. An account has no such lifecycle.
--
-- A RESERVED SEAT IS RELEASED BY PREDICATE, NOT BY A SWEEP, AND THAT IS THE DESIGN.
-- Nothing in this schema fires at an invitation's expiry -- no cron, no trigger, no
-- stamp; ADR-0058 section 4 records the absence as owed debt. A reservation released
-- by stamping the licence row would therefore strand every expired reservation until
-- somebody built that sweep. Deriving liveness instead makes cancel and expiry both
-- free: revoke_organisation_invitation needs no change whatever, and an expiry
-- releases the seat at the instant it passes. It is also 0114's own rule -- a stored
-- status is a second copy of a fact.
--
-- ON DELETE RESTRICT, NOT CASCADE, AND FOR 0106'S REASON VERBATIM. A cascade here is
-- a seat-freeing path no function in supabase/schema/functions can see. Nothing
-- deletes an organisation_invitation today, so RESTRICT is a tripwire rather than a
-- live constraint -- but note the coupling it creates, stated rather than
-- discovered: organisation_invitation.created_by cascades from public.account and
-- organisation_invitation.organisation_id cascades from public.organisation, so a
-- hard delete of either would now be refused while any of those invitations still
-- holds a seat. No account hard delete has ever been built (close_account soft-closes
-- only), and licence.organisation_id is itself 'on delete restrict', so an
-- organisation holding seats already cannot be deleted. Nothing is blocked today.
--
-- AT MOST ONE, NOT EXACTLY ONE. A spare seat names neither an account nor an
-- invitation, so the constraint is num_nonnulls(...) <= 1. Writing "exactly one"
-- would forbid a spare seat, which is most of the inventory.
--
-- AND NOTE WHAT THIS CONSTRAINT IS NOT. There was no assignee-side guard here
-- before: licence_exactly_one_owner (0106) constrains the OWNER pair, owner_id xor
-- organisation_id, and licence.organisation_id's immutability is a convention stated
-- in sponsor_stream_seat's header rather than anything the schema enforces. So this
-- is a NEW constraint mirroring that one's shape, not the extension of an existing
-- one.
--
-- THE ORGANISATION-ONLY CHECK IS NOT DECORATION. _flow_bundled_gb's second arm counts
-- a PERSONAL paid seat whose assignee is null (owner_id = account and assignee_id is
-- null). Without this constraint, a reservation on a personal seat would be counted
-- as a live 200 GB bundle for its owner. With it, a reservation can only ever sit on
-- an organisation seat, where owner_id is null and neither arm matches -- which is
-- why _flow_bundled_gb needs no edit at all and a reserved photographer seat
-- contributes no bundled GB until it binds (ADR-0055 section 2.3 as amended: the
-- bundle follows the photographer, and a reserved seat has no photographer yet). If
-- this check is ever dropped, that function is the thing that breaks.
--
-- TABLE ONLY. The helpers (_organisation_invitation_is_live, _seat_is_spare,
-- _take_spare_seat) and every function change live in supabase/schema/functions
-- (ADR-0050). This file calls no function of any kind, so a from-zero replay cannot
-- trip over a canonical helper that does not exist yet -- the same discipline 0114
-- states for itself.
--
-- NO BACKFILL, AND NONE IS POSSIBLE TO GET WRONG. Every existing row gets NULL,
-- which is the untouched state, and _seat_is_spare(assignee_id, null) returns
-- exactly what `assignee_id is null` returned before. This migration is
-- behaviour-neutral on its own.

alter table public.licence
    add column if not exists held_for_invitation_id uuid
        references public.organisation_invitation (id) on delete restrict;

do $$
begin
  -- An account or an invitation, never both. See the header: this mirrors
  -- licence_exactly_one_owner's shape on the OWNER side; there was no assignee-side
  -- constraint before this one.
  if not exists (select 1 from pg_constraint
                  where conname  = 'licence_assignee_or_reservation'
                    and conrelid = 'public.licence'::regclass) then
    alter table public.licence
      add constraint licence_assignee_or_reservation check (
        num_nonnulls(assignee_id, held_for_invitation_id) <= 1
      );
  end if;

  -- A reservation only ever sits on an ORGANISATION seat. See the header: this is
  -- what keeps _flow_bundled_gb correct without editing it.
  if not exists (select 1 from pg_constraint
                  where conname  = 'licence_reservation_is_organisation_seat'
                    and conrelid = 'public.licence'::regclass) then
    alter table public.licence
      add constraint licence_reservation_is_organisation_seat check (
        held_for_invitation_id is null or organisation_id is not null
      );
  end if;
end $$;

-- One invitation holds at most one seat, matching the console's one-product-per-
-- person control. IMMUTABLE-safe: no now() in the predicate, unlike the index 0114
-- deliberately could not create.
create unique index if not exists licence_one_seat_per_invitation
    on public.licence (held_for_invitation_id)
    where held_for_invitation_id is not null;

create index if not exists licence_held_for_invitation_idx
    on public.licence (held_for_invitation_id);

comment on column public.licence.held_for_invitation_id is
    'Founder decision 2026-08-09 (reversing ADR-0058 section 5) - the addressed invitation this seat is HELD for, when it has been allocated to somebody who has not joined yet. A held seat consumes from the pool IMMEDIATELY, so it counts as out of the pool everywhere seats are counted: the dashboard, the per-type availability, the stepper floor, the D4 downgrade pre-flight and the surplus reclaim. It is released by PREDICATE and never by a sweep - the moment its invitation is cancelled, expires, or is redeemed, the seat is spare again, because nothing in this schema fires at an expiry. At most one of assignee_id and this column may be set; a spare seat sets neither. Only ever set on an organisation seat, which is what keeps _flow_bundled_gb from counting a reservation as a live 200 GB bundle. On redemption accept_organisation_invitation moves the seat to assignee_id and nulls this in one transaction.';
