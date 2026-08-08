-- public.organisation_membership_contact_email_ratchet
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- organisation_membership_contact_email_ratchet() -> trigger
--
-- WRITE-ONCE, ENFORCED ON THE TABLE rather than inside any one function, so the
-- next function somebody writes inherits the rule without having read anything.
--
-- The TRIGGER BINDING is a migration object (0112) and CREATE TRIGGER resolves
-- this function at creation time, so 0112 also carries a first copy of this body.
-- This file is the source of truth from then on; replaying it keeps the same OID
-- and the trigger keeps pointing at it.
--
-- UPDATE only. The three CHECKs added in 0112 govern INSERT, and there is no
-- prior state to ratchet against on a row that did not exist.
-- ---------------------------------------------------------------------------
create or replace function public.organisation_membership_contact_email_ratchet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.contact_email              is not distinct from old.contact_email
   and new.contact_email_provenance   is not distinct from old.contact_email_provenance
   and new.contact_email_recorded_at  is not distinct from old.contact_email_recorded_at
   and new.contact_email_forgotten_at is not distinct from old.contact_email_forgotten_at then
        return new;                              -- not our business
    end if;

    -- ERASURE IS NEVER REFUSED. close_account, remove_organisation_member and
    -- forget_my_organisation_email all travel this branch and none of them may
    -- ever be blocked by a rule about writes.
    if new.contact_email is null then
        -- ...but an erasure may not quietly withdraw the member's objection. Only
        -- a statement that RECORDS an address may clear the stamp, and only the
        -- member's own RPC does that.
        if old.contact_email_forgotten_at is not null
           and new.contact_email_forgotten_at is null then
            raise exception 'organisation_membership: contact_email_forgotten_at records the member''s own objection; it is cleared only by recording an address, never by an erasure'
                using errcode = 'insufficient_privilege';
        end if;
        return new;
    end if;

    -- A CONFIRMED address is not downgradable by one read off the account. This
    -- closes a real attack: wait for the member's auth address to change, record,
    -- and the Organisation now holds an address the member never gave it, sitting
    -- where a proved one used to be.
    if old.contact_email_provenance = 'confirmed'
       and new.contact_email_provenance = 'snapshot' then
        raise exception 'organisation_membership: a CONFIRMED address is not overwritable by one read off the account'
            using errcode = 'insufficient_privilege';
    end if;

    -- WRITE-ONCE. Erase and record again; never edit in place. An in-place edit
    -- produces a row whose recorded_at says one thing and whose value came from
    -- somewhere else. Forcing the erase makes the intermediate state real, and it
    -- means every non-null value in this column has a single dated origin.
    if old.contact_email is not null
       and old.contact_email is distinct from new.contact_email then
        raise exception 'organisation_membership: a recorded address is written once; erase it and record again, never edit it in place'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

comment on function public.organisation_membership_contact_email_ratchet() is
    'ADR-0057 — the write-once ratchet on organisation_membership''s recorded address, enforced on the TABLE so no function can forget it. Erasure always passes but may not withdraw the member''s objection. A CONFIRMED address is never overwritten by a ''snapshot''. An existing value is never edited in place.';

-- EXECUTE posture. A trigger function is not callable through PostgREST and a
-- direct call raises before the body runs, so this is hygiene against the blanket
-- assertion in 0089_no_public_anon_execute.test.sql rather than a live vector --
-- the same reasoning click_purpose_immutable records. Revoking EXECUTE does not
-- break the trigger: PostgreSQL checks it at CREATE TRIGGER time, not at fire
-- time.
revoke execute on function public.organisation_membership_contact_email_ratchet() from public, anon;
