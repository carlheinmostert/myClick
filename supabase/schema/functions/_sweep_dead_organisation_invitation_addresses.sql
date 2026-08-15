-- public._sweep_dead_organisation_invitation_addresses
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _sweep_dead_organisation_invitation_addresses() -> how many addresses it let go
--
-- A30 (founder decision 2026-08-15). ADR-0058 §4 recorded this as owed on the day the
-- addressed invitation shipped - "Retention of addressee_email is unbounded, and is
-- OWED. Nothing deletes invitations and no sweep nulls the column" - and §5 listed it
-- under what was deliberately not built. This is that debt paid.
--
-- THIRTY DAYS AFTER DEATH, and death means revoked or expired. Not thirty days after
-- MINTING: an invitation with a 14-day expiry that nobody cancels is dead on day 14 and
-- forgotten on day 44, while one an administrator cancels on day 2 is forgotten on day
-- 32. The clock starts when the address stopped being needed, which is the only reading
-- under which the window means anything.
--
-- A REDEEMED INVITATION IS NOT SWEPT HERE, and not because it is exempt - because it
-- has already been swept, at accept time, by accept_organisation_invitation. Accepting
-- copies the address onto the membership row with STRONGER provenance ('confirmed',
-- proven to GoTrue by the person who holds it), which makes the invitation's copy
-- redundant immediately rather than in a month. Waiting thirty days to forget a second
-- copy of a fact we now hold better would be a retention window with no argument behind
-- it. The predicate below still excludes them explicitly rather than relying on that,
-- because a sweep that quietly depends on another function having run is a sweep that
-- breaks the day somebody changes accept.
--
-- IT IS RELAY MACHINERY, NOT A CLIENT SURFACE. SECURITY DEFINER, no authenticated
-- EXECUTE, scheduled by pg_cron from migration 0130. Same posture as
-- _ttl_shred_expired_blobs (0050), which is the precedent this follows; this one is
-- simpler in every way that matters - a plain UPDATE, no external call, no secret, no
-- crypto, and nothing to be idempotent about because the predicate excludes rows it has
-- already touched.
--
-- ===========================================================================
-- WHY IT WRITES addressee_email_forgotten_at AND NOT JUST A NULL
-- ===========================================================================
-- list_organisation_member_rows selects invitation rows on `addressee_email is not
-- null`, and renders the address straight off that column. A bare null would therefore
-- not blank the cell - it would make the ROW DISAPPEAR from the Members table, silently,
-- thirty days after a cancellation, from a table an administrator reads to answer "did
-- we ever invite this person". This codebase refuses that class of failure everywhere
-- else it appears: 0112's contact_email_status and 0114's member_status both exist
-- because escapeHtml(null) renders an empty cell.
--
-- The stamp is what makes the two indistinguishable states distinguishable:
--
--     null address, null stamp  ->  never had one. A cohort link, or a pre-A20 row.
--                                   Correctly absent from the Members table.
--     null address, stamp set   ->  HAD one, and we let it go. Still listed, with
--                                   address_status = 'address_forgotten', which the
--                                   console prints in words.
--
-- So the row does not vanish and no cell renders blank. The sweep is a retention
-- promise kept out loud, not a deletion nobody is told about.
--
-- NO AUDIT ROW. public.audit_log is not erasable through any RPC (ADR-0057), so an
-- audit entry for "we forgot this address" would be the one place the address survived
-- the forgetting - and even a row naming only the invitation id would be a permanent
-- record that this Organisation once invited somebody, keyed to a row whose whole point
-- is that it now names nobody. The count is returned to the caller and the stamp is on
-- the row; that is the whole of what is worth keeping.
--
-- THE RETURN IS A COUNT, NOT void, so a hand-run in psql says what it did. pg_cron
-- discards it.
-- ---------------------------------------------------------------------------
create or replace function public._sweep_dead_organisation_invitation_addresses()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_swept integer;
begin
    with swept as (
        update public.organisation_invitation i
           set addressee_email              = null,
               addressee_email_forgotten_at = now()
         where i.addressee_email is not null
           -- Belt: the partial index carries the same two predicates, and a row already
           -- swept has a null address anyway.
           and i.addressee_email_forgotten_at is null
           -- Redemption is swept at accept time. Named rather than inferred: see the
           -- header.
           and i.used_count = 0
           and (
                -- Cancelled thirty days ago.
                (i.revoked_at is not null and i.revoked_at <= now() - interval '30 days')
                -- Or ran out thirty days ago. revoked_at is checked first only for
                -- readability; a row can satisfy both and the OR does not care.
             or (i.expiry <= now() - interval '30 days')
           )
        returning 1
    )
    select count(*)::integer into v_swept from swept;

    return v_swept;
end;
$$;

comment on function public._sweep_dead_organisation_invitation_addresses() is
    'A30 (founder decision 2026-08-15, paying ADR-0058 §4/§5) - nulls organisation_invitation.addressee_email thirty days after the invitation DIED, meaning revoked or expired; the clock starts at death rather than at minting, so a cancellation on day 2 is forgotten on day 32 and an untouched 14-day invitation on day 44. A REDEEMED invitation is excluded because it was already swept at accept time - accepting copies the address onto the membership row with stronger provenance, making the invitation''s copy redundant immediately. It stamps addressee_email_forgotten_at as well as nulling the address, and that stamp is load-bearing rather than bookkeeping: list_organisation_member_rows selects invitation rows on addressee_email being present, so a bare null would make a swept row VANISH from the Members table with nothing said, and the stamp is what lets that read distinguish "never had an address" from "had one and we let it go" and keep printing the row with address_status = ''address_forgotten''. Relay machinery, not a client surface: SECURITY DEFINER, no authenticated EXECUTE, scheduled daily at 03:20 UTC by migration 0130. Writes no audit row - audit_log is not erasable, so a record of the forgetting would outlive it. Returns how many addresses it let go, for a hand-run in psql.';

-- Relay machinery. postgres and service_role retain EXECUTE implicitly as owners;
-- pg_cron runs as the job owner. No client role has any business calling this.
revoke all on function public._sweep_dead_organisation_invitation_addresses()
    from public, anon, authenticated;
