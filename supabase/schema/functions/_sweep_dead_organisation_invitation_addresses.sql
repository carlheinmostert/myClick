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
-- THIRTY DAYS AFTER DEATH, and death means revoked, expired, or REDEEMED. Not thirty
-- days after MINTING: an invitation with a 14-day expiry that nobody cancels is dead on
-- day 14 and forgotten on day 44, while one an administrator cancels on day 2 is
-- forgotten on day 32. The clock starts when the address stopped being needed, which is
-- the only reading under which the window means anything.
--
-- A REDEEMED INVITATION IS SWEPT HERE TOO, AND IT CLOCKS FROM ITS EXPIRY (founder
-- decision 2026-08-17, reversing A30). A30 had accept_organisation_invitation null the
-- address at redemption instead, on the argument that the membership row now holds the
-- same address with stronger provenance ('confirmed', proven to GoTrue by the person who
-- holds it) and a thirty-day window on the weaker copy would be a retention rule with no
-- argument behind it. The argument was right about the address and wrong about the
-- column: addressee_email being present is the ONLY thing that marks an invitation as
-- ADDRESSED rather than as an unaddressed cohort link, so clearing it turned every
-- redeemed addressed invitation into a cohort link and skipped accept's addressee guard
-- outright the next time somebody presented that link.
--
-- So redemption is a third way to be DEAD, not an exemption from the window - and it
-- needs no new column to count from. expiry is not null on every row (0105), so a
-- redeemed invitation is forgotten thirty days after the date it would have run out on
-- anyway, which is later than its redemption and never earlier. Nothing here has to know
-- whether accept ran, which is the property the old exclusion was reaching for and did
-- not have.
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
-- NO AUDIT ROW. The audit log is retained and no RPC erases a row from it (ADR-0057), so
-- an audit entry for "we forgot this address" would be the one place the address survived
-- the forgetting - and even a row naming only the invitation id would be a permanent
-- record that this Organisation once invited somebody, keyed to a row whose whole point
-- is that it now names nobody.
--
-- A41 DID NOT LOOSEN THIS, AND THE APPARENT TENSION IS WORTH ANSWERING RATHER THAN
-- LEAVING FOR A READER TO FIND. Merging the two audit logs means remove_organisation_member
-- now writes a removed member's recorded address into the same retained table this sweep
-- refuses to write an invitation id to. That is not this rule bending; it is the difference
-- between the two acts.
--
-- A REMOVAL DESTROYS THE ROW ITS SUBJECT COULD BE RESOLVED FROM, so without the address the
-- audit entry names nobody and stops being an audit entry at all (ADR-0059; Carl: "Nobody
-- will accept an audit trail where things are just going up and down, but not for which
-- person"). A FORGETTING DESTROYS NOTHING - the invitation row stays, stamped
-- addressee_email_forgotten_at, and the console reads that stamp - so an audit row here
-- would buy no legibility and cost the whole point of the sweep. The exception stays one
-- writer wide precisely so it can keep being argued this way. The count is returned to the caller and the stamp is on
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
               addressee_email_forgotten_at = now(),
               -- A48 — THE BOUNCE TEXT GOES WITH THE ADDRESS, and it has to, or this wave
               -- would have quietly defeated the retention promise its own column comments
               -- cite. email_bounce_detail is a RECEIVING MAIL SERVER'S free-text verdict,
               -- passed through Resend and stored exactly as worded, and mail servers
               -- routinely quote the mailbox they rejected ("550 5.1.1 <parent@school.za>:
               -- Recipient address rejected"). Nulling addressee_email while leaving that
               -- sentence behind would forget the address from the column an administrator
               -- reads and keep a copy in the one nobody looks at, which is the worst of
               -- both.
               --
               -- email_provider_message_id goes too. It is not itself an address, but it
               -- RESOLVES to one in Resend's dashboard -- that is the whole reason the audit
               -- row carries it as an evidence trail -- so a pointer surviving thirty days
               -- past the thing it points at is a retention leak wearing an indirection.
               -- The AUDIT row keeps its copy deliberately and that is a different promise:
               -- audit_log is retained for traceability and is not erasable through any
               -- RPC, which is exactly why nothing here pretends to reach it.
               --
               -- email_bounced_at, email_bounce_kind and email_delivered_at are KEPT. They
               -- are dates and a three-word vocabulary, they name nobody, and they are what
               -- lets somebody later ask "did this invitation ever arrive" about a row
               -- whose address we have properly forgotten. The bounce PAIR constraint
               -- (0136) is satisfied because neither of the two columns it binds is
               -- touched here.
               email_bounce_detail       = null,
               email_provider_message_id = null
         where i.addressee_email is not null
           -- Belt: the partial index carries the same two predicates, and a row already
           -- swept has a null address anyway.
           and i.addressee_email_forgotten_at is null
           -- NO used_count CLAUSE, deliberately. A redeemed invitation is dead like any
           -- other and is forgotten on the same clock; the header says why clearing it
           -- at accept time was reverted.
           and (
                -- Cancelled thirty days ago.
                (i.revoked_at is not null and i.revoked_at <= now() - interval '30 days')
                -- Or ran out thirty days ago - which is also how a REDEEMED row is
                -- caught, since expiry is the date every row carries. revoked_at is
                -- checked first only for readability; a row can satisfy both and the OR
                -- does not care.
             or (i.expiry <= now() - interval '30 days')
           )
        returning 1
    )
    select count(*)::integer into v_swept from swept;

    return v_swept;
end;
$$;

comment on function public._sweep_dead_organisation_invitation_addresses() is
    'A30 (founder decision 2026-08-15, paying ADR-0058 §4/§5) - nulls organisation_invitation.addressee_email thirty days after the invitation DIED, meaning revoked, expired or REDEEMED; the clock starts at death rather than at minting, so a cancellation on day 2 is forgotten on day 32 and an untouched 14-day invitation on day 44. A REDEEMED invitation is swept here like any other and clocks from its EXPIRY, which is the date every row carries (founder decision 2026-08-17, reversing A30): A30 had accept null the address at redemption instead, but addressee_email being present is the only mark that says an invitation is ADDRESSED, so clearing it turned a redeemed invitation into a cohort link and disarmed accept_organisation_invitation''s addressee guard for every later tap of that link. It stamps addressee_email_forgotten_at as well as nulling the address, and that stamp is load-bearing rather than bookkeeping: list_organisation_member_rows selects invitation rows on addressee_email being present, so a bare null would make a swept row VANISH from the Members table with nothing said, and the stamp is what lets that read distinguish "never had an address" from "had one and we let it go" and keep printing the row with address_status = ''address_forgotten''. Relay machinery, not a client surface: SECURITY DEFINER, no authenticated EXECUTE, scheduled daily at 03:20 UTC by migration 0130. A48 widened WHAT it forgets, on the same clock and in the same statement: email_bounce_detail is a receiving mail server''s free-text verdict and those routinely quote the mailbox they rejected, and email_provider_message_id resolves to the recipient in Resend''s dashboard - so nulling addressee_email alone would forget the address from the column an administrator reads and keep it in two nobody looks at. email_bounced_at, email_bounce_kind and email_delivered_at are kept, because a date and a three-word vocabulary name nobody and are what still answer "did this invitation ever arrive". Writes no audit row - audit_log is not erasable, so a record of the forgetting would outlive it. Returns how many addresses it let go, for a hand-run in psql.';

-- Relay machinery. postgres and service_role retain EXECUTE implicitly as owners;
-- pg_cron runs as the job owner. No client role has any business calling this.
revoke all on function public._sweep_dead_organisation_invitation_addresses()
    from public, anon, authenticated;
