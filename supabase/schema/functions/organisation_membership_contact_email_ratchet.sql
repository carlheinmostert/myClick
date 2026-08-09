-- public.organisation_membership_contact_email_ratchet
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- organisation_membership_contact_email_ratchet() -> trigger
--
-- WRITE-ONCE, ENFORCED ON THE TABLE rather than inside any one function, so the
-- next function somebody writes inherits the rule without having read anything.
--
-- WHAT IT IS FOR. A recorded address, its provenance and its date are one record
-- with one origin. Editing the address in place leaves a recorded_at describing a
-- value that came from somewhere else; rewriting the provenance in place makes
-- the marker worthless, because 'confirmed' would no longer mean anybody ever
-- proved anything; moving the date under an unchanged address re-ages a stale
-- snapshot into a fresh-looking one, which is the first defect reached from the
-- other direction and defeats the staleness judgement the console asks an admin to
-- make. All three are the same defect, so all three raise. The only permitted move
-- on a recorded address is erasing the whole triple, and only close_account does
-- that.
--
-- The TRIGGER BINDING is a migration object (0112) and CREATE TRIGGER resolves
-- this function at creation time, so 0112 also carries a first copy of this body.
-- This file is the source of truth from then on; replaying it keeps the same OID
-- and the trigger keeps pointing at it.
--
-- UPDATE only. The two CHECKs added in 0112 govern INSERT, and there is no prior
-- state to ratchet against on a row that did not exist.
-- ---------------------------------------------------------------------------
create or replace function public.organisation_membership_contact_email_ratchet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.contact_email             is not distinct from old.contact_email
   and new.contact_email_provenance  is not distinct from old.contact_email_provenance
   and new.contact_email_recorded_at is not distinct from old.contact_email_recorded_at then
        return new;                              -- not our business
    end if;

    -- ERASURE IS NEVER REFUSED. close_account travels this branch and must never
    -- be blocked by a rule about writes. The triple CHECK already guarantees the
    -- other two columns went null with it.
    if new.contact_email is null then
        return new;
    end if;

    -- FIRST RECORD. Nothing to ratchet against.
    if old.contact_email is null then
        return new;
    end if;

    -- WRITE-ONCE. Erase and record again; never edit in place. This is what stops
    -- a future writer quietly replacing a value an admin has already acted on --
    -- including replacing a 'confirmed' address with one merely read off the
    -- account, which is the same defect wearing the provenance column's clothes.
    -- When invite-by-email needs to upgrade a 'snapshot' to 'confirmed' in place,
    -- that is a NAMED exception and belongs in its own ADR, not in a quiet
    -- loosening here.
    --
    -- ALL THREE COLUMNS, NOT TWO. recorded_at is guarded on the same line as the
    -- other two because it is the column the console asks an admin to TRUST: the
    -- shipped copy tells them to check the date before acting on the address. A
    -- guard over the address and the provenance alone let an UPDATE that touched
    -- only recorded_at through -- it cleared the all-three early-out, cleared both
    -- null branches, and then arrived here with nothing to compare. The date could
    -- be moved to any value at all on a row already holding an address, which
    -- silently re-ages a stale snapshot into a fresh-looking one and makes the
    -- staleness judgement the copy asks for worthless. A recorded_at that can move
    -- under a fixed address is exactly the "recorded_at describes a value that came
    -- from somewhere else" defect this trigger exists to prevent, arrived at from
    -- the other direction.
    if old.contact_email             is distinct from new.contact_email
    or old.contact_email_provenance  is distinct from new.contact_email_provenance
    or old.contact_email_recorded_at is distinct from new.contact_email_recorded_at then
        raise exception 'organisation_membership: a recorded address, its provenance and its date are written once; erase them and record again, never edit in place'
            using errcode = 'insufficient_privilege';
    end if;

    return new;
end;
$$;

comment on function public.organisation_membership_contact_email_ratchet() is
    'ADR-0057 — the write-once ratchet on organisation_membership''s recorded address, enforced on the TABLE so no function can forget it. A recorded address, its provenance and its date are written once; erasure always passes; an in-place edit of ANY of the three raises — including a date moved under an unchanged address, which would silently re-age a stale snapshot.';

-- EXECUTE posture. A trigger function is not callable through PostgREST and a
-- direct call raises before the body runs, so this is hygiene against the blanket
-- assertion in 0089_no_public_anon_execute.test.sql rather than a live vector --
-- the same reasoning click_purpose_immutable records. Revoking EXECUTE does not
-- break the trigger: PostgreSQL checks it at CREATE TRIGGER time, not at fire
-- time.
revoke execute on function public.organisation_membership_contact_email_ratchet() from public, anon;
