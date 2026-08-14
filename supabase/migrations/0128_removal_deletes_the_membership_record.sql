-- 0128_removal_deletes_the_membership_record.sql
--
-- A29 (2026-08-14). Removing somebody from an Organisation now DELETES their
-- membership row instead of stamping state = 'removed' and leaving it standing
-- forever. Founder decision; recorded in ADR-0059, which supersedes the
-- 2026-07-27 terminal-removal decision.
--
-- The behaviour change itself lives in the canonical function files (ADR-0050) and
-- is applied on top of this chain: remove_organisation_member deletes the row and
-- cancels any live invitation to the address on record, and
-- reinstate_organisation_member becomes an always-raise stub. Nothing in this file
-- redefines a function.
--
-- WHAT ONLY A MIGRATION CAN DO, AND WHY IT IS MANDATORY. The rows that are already
-- flagged 'removed' would otherwise become permanently unreachable people. The
-- console no longer renders a removed row and no longer has a Reinstate button, and
-- invite_organisation_members_by_email still refuses their address with
-- `previously_removed` — copy pointing at a row nobody can see and a control that no
-- longer exists. So the flagged rows have to go, and a canonical function file
-- cannot delete data.
--
-- MEASURED ON STAGING BEFORE WRITING THIS: exactly ONE such row, holding NO
-- organisation seat, with no live invitation to its address. The purge is small; the
-- guards below are for every other database this chain replays against.
--
-- ADDITIVE AND IDEMPOTENT, in the 0123 style. A second apply matches nothing,
-- because the rows it acts on no longer exist.

-- ---------------------------------------------------------------------------
-- 1. A stranded seat is a fail-loud, not a silent delete.
--
--    Deleting a membership row does not touch public.licence. A 'removed' row still
--    holding an organisation seat would therefore leave that seat assigned to an
--    account with no membership at all -- billed, invisible on the Members table,
--    and outside every guard that reads membership. remove_organisation_member's D1
--    sweep is what makes this unreachable going forward, and staging has none; if
--    one exists anywhere else, a human decides what happens to it rather than this
--    file guessing.
-- ---------------------------------------------------------------------------
do $$
declare
    v_stranded int;
begin
    select count(*) into v_stranded
      from public.organisation_membership m
      join public.licence l
        on l.organisation_id = m.organisation_id
       and l.assignee_id     = m.account_id
     where m.state = 'removed';

    if v_stranded > 0 then
        raise exception
          '0128: % removed membership row(s) still hold an organisation seat. Purging them would strand a billed seat on an account with no membership. Release those seats (set_organisation_member_licence / revoke_licence) and re-run.',
          v_stranded;
    end if;
end $$;

-- ---------------------------------------------------------------------------
-- 2. Cancel every live invitation addressed to a purged member's recorded address.
--
--    This is the same rule remove_organisation_member now applies at removal time
--    (founder decision A29), applied once to the backlog. Without it, deleting a
--    'removed' row hands that person a self-service way back in: the deleted row can
--    no longer refuse their accept the way a 'removed' one did, so an unredeemed
--    invitation to their own address readmits them with no admin act.
--
--    Written out here rather than delegated to revoke_organisation_invitation
--    because that function is admin-gated on auth.uid(), and a migration has no
--    authenticated principal. The predicate is the same one
--    _organisation_invitation_is_live carries, spelled out for the same reason: a
--    migration must not depend on a canonical function file that is applied AFTER
--    it.
--
--    Idempotent: revoked_at is only written where it is null, so a second apply
--    matches nothing and no original stamp is overwritten.
--
--    Staging matched zero rows. This is prevention, not cleanup.
-- ---------------------------------------------------------------------------
update public.organisation_invitation i
   set revoked_at = now()
 where i.revoked_at is null
   and i.expiry    >= now()
   and i.used_count = 0
   and i.addressee_email is not null
   and exists (
       select 1
         from public.organisation_membership m
        where m.organisation_id = i.organisation_id
          and m.state           = 'removed'
          and m.contact_email   = i.addressee_email
   );

-- ---------------------------------------------------------------------------
-- 3. THE PURGE.
-- ---------------------------------------------------------------------------
delete from public.organisation_membership
 where state = 'removed';

-- ---------------------------------------------------------------------------
-- 4. state, removed_at and the 'removed' enum value are VESTIGIAL from here.
--
--    They are deliberately NOT dropped. public.organisation_member_state is named in
--    a dozen predicates and in several function signatures' local declarations, and
--    dropping a value from an enum means recreating the type and everything that
--    depends on it. That is real risk for a tidy-up with no user-visible payoff. So
--    the columns stay, nothing writes them any more, and this is where a reader
--    finds out.
--
--    Every remaining reader is total against the enum rather than assuming 'active'
--    -- list_organisation_member_rows' status CASE, the state filters in
--    assign_licence / sponsor_stream_seat / set_organisation_member_licence /
--    set_organisation_role, and accept_organisation_invitation's refusal. A guard
--    that only matters for residue is exactly the guard that gets deleted and then
--    needed, so they stay.
-- ---------------------------------------------------------------------------
comment on column public.organisation_membership.state is
    'VESTIGIAL since A29 (2026-08-14, ADR-0059). Removal DELETES the membership row, so nothing writes ''removed'' any more and every live row is ''active''. Kept because dropping a value from public.organisation_member_state means recreating a type used in a dozen predicates. Readers stay total against the enum rather than assuming ''active''.';

comment on column public.organisation_membership.removed_at is
    'VESTIGIAL since A29 (2026-08-14, ADR-0059). Nothing writes it: removal deletes the row rather than stamping it. Kept alongside state for the same reason.';

comment on table public.organisation_membership is
    'ADR-0055 — who belongs to an organisation and in what role. Carries no cryptographic meaning; holding a seat is a separate fact (public.licence). A29 (ADR-0059): removal DELETES the row, so this table holds only current members. What survives a removal is the Organisation audit row, which carries the subject''s recorded address captured at write time — the membership row it used to be resolved from is gone.';

-- ---------------------------------------------------------------------------
-- 5. The audit log's own comment named what its detail may hold, and A29 widened
--    that by exactly one thing. 0123 said "ids/counts/products, not invitee
--    emails". The second half still stands -- an invitation batch records counts,
--    never who was in it -- but the first half is now incomplete about a column
--    that can hold a natural person's contact address, and a stale claim on a PII
--    column is the one comment worth keeping current.
-- ---------------------------------------------------------------------------
comment on table public.organisation_audit_log is
    'A24 — Organisation Seat-Admin monetary-impact audit. Append-only via _organisation_audit_append; deny-all RLS; no client table grant. Ship-forward only. detail holds ids/counts/products and NEVER invitee emails (ADR-0057) — with ONE exception named by A29 (ADR-0059): a row that has a SUBJECT may carry that subject''s recorded address, captured at write time and never updated, because removal now deletes the membership row the console used to resolve it from. Today only organisation.member_removed does. A RETENTION PERIOD FOR THOSE ROWS IS OWED AND NOT SET (ADR-0059 §5); "kept forever" was a defensible thing to say about counts and ids and is not one to say about an address. invoice_number is null until billing.';
