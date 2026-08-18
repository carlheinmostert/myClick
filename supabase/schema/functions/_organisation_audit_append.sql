-- public._organisation_audit_append
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_audit_append(...) — RETIRED. IT RAISES.
--
-- A41 (founder decision, 2026-08-15). Carl: "there's only one audit log. I never approved
-- a separate audit log for an organization."
--
-- public.organisation_audit_log was merged into public.audit_log and dropped by migration
-- 0133. Every writer that used to call this now makes ONE call to _audit_append with
-- p_audience => 'organisation' and p_organisation_id set, which lands the same facts,
-- readable by the same Seat-Admins through the same list_organisation_audit_log.
--
-- ---------------------------------------------------------------------------
-- WHY A STUB RATHER THAN NO FUNCTION AT ALL
-- ---------------------------------------------------------------------------
-- Dropping the name outright would be the tidier diff and the worse outcome. The canonical
-- files are applied by name from config.toml, and a function that merely stops being
-- applied does not disappear from a database that already has it — it keeps its old body,
-- pointing at a table that no longer exists, and the next caller to reach it gets a bare
-- `relation "public.organisation_audit_log" does not exist` with nothing to say who was
-- wrong. This raises with a sentence that names the replacement.
--
-- It is also the guard against the split coming back. A file that says, in the place a
-- developer looks, that there is one log and this is not the way into it, is worth more
-- than a name that quietly went missing.
--
-- ---------------------------------------------------------------------------
-- WHAT A29's ADDRESS EXCEPTION MEANS NOW, BECAUSE IT DID NOT SURVIVE UNCHANGED
-- ---------------------------------------------------------------------------
-- A29 let ONE writer — remove_organisation_member — store the subject's recorded address
-- on its audit row, and it named public.audit_log as out of scope for that exception, on
-- the reasoning that audit_log "is not erasable through any RPC, so an address written
-- there outlives every erasure ADR-0057 promises."
--
-- There is now only audit_log, so that carve-out cannot stand as written. The address is
-- kept and the reasoning is REPLACED rather than quietly dropped: erasure clears the
-- TRANSACTIONAL environment, and the audit environment is retained for child-safety
-- traceability. Carl settled that carve-out, and it is what makes an indefinitely retained
-- address defensible where "we forgot to think about it" would not be.
--
-- The set of writers stays exactly one, for exactly A29's reason: the narrower it is, the
-- more defensible the retention, and widening it to every action would make this log a
-- second address book.
--
-- A RETENTION PERIOD IS STILL OWED AND STILL NOT SET (ADR-0059 §5), and it is now the only
-- thing standing between that address and indefinite retention rather than one of two. It
-- is backlogged as A42 with a column of its own, deliberately un-invented here. The public
-- copy says so plainly rather than implying a deletion that does not happen.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_audit_append(
    p_organisation_id uuid,
    p_action          text,
    p_detail          jsonb default '{}'::jsonb,
    p_invoice_number  text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    -- RAISE's format string understands only %, not %L -- writing %L here would print a
    -- stray letter L after each value and hand the reader a call they cannot paste.
    raise exception
        '_organisation_audit_append is retired (A41): there is one audit log. Call _audit_append(p_click_id => null, p_action => ''%'', p_audience => ''organisation'', p_organisation_id => ''%'') instead.',
        p_action, p_organisation_id;
end;
$$;

comment on function public._organisation_audit_append(uuid, text, jsonb, text) is
    'RETIRED (A41, 2026-08-15) — raises. organisation_audit_log was merged into audit_log and dropped by 0133; there is one audit log. Writers call _audit_append with p_audience => ''organisation''. Kept as a raising stub rather than dropped so a caller surviving in an already-migrated database fails with a sentence naming the replacement instead of a bare missing-relation error, and so the file itself stands against the split being reintroduced.';

revoke execute on function public._organisation_audit_append(uuid, text, jsonb, text)
    from public, anon, authenticated;
