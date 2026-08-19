-- public.list_organisation_audit_rows
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_audit_rows(organisation) -> the Audit log room, in ONE read
--
-- A66 — THE LOG NAMES A PERSON, ON EVERY EVENT, AND NEVER WITH A UUID.
--
-- The room used to print a raw account uuid wherever it had to name somebody, and a
-- uuid is not something a human can interpret. In this console there are no display
-- names: the ADDRESS is the person (see the Members table header in web/console/views.js),
-- so naming somebody means resolving their address, and this function is where that
-- happens.
--
-- IT IS RESOLVED HERE AND NOT IN THE CONSOLE, for the same reason
-- list_organisation_member_rows resolves an address rather than handing the browser a
-- join to do: one round trip and one rule. The console used to resolve the actor by
-- joining the audit row to the LIVE Members table it happened to be holding, which made
-- the Audit room silently depend on the Members read having succeeded, and made the
-- answer change whenever the roster changed.
--
-- ---------------------------------------------------------------------------
-- WHY THIS IS A NEW FUNCTION AND NOT A WIDENING OF list_organisation_audit_log
-- ---------------------------------------------------------------------------
-- Exactly the reason list_organisation_member_rows records for itself. Adding a column
-- to a `returns table` changes the return type, CREATE OR REPLACE refuses that, and the
-- only way through is DROP + CREATE — which discards the function's ACL and re-applies
-- Postgres's default of EXECUTE TO PUBLIC. That is the 0018/0032 failure verbatim:
-- create_account sat executable by public and anon for fourteen migrations because a
-- drop-and-create did not restate its grants. scripts/sql_functions.py `lint` REFUSES a
-- DROP in a canonical file for that reason, and names this exact temptation ("the natural
-- response to that error is to paste a DROP in above it to silence it").
--
-- So the signature is not widened. A NEW function has no ACL to lose, needs no migration,
-- and lands through the ordinary canonical apply. list_organisation_audit_log stays
-- exactly as it is, still granted, still the function every supabase/tests/ file reads —
-- the same disposition list_organisation_members was left in.
--
-- ---------------------------------------------------------------------------
-- THE ADDRESS COMES FROM THE ORGANISATION'S OWN RECORD. NEVER FROM auth.users.
-- ---------------------------------------------------------------------------
-- organisation_membership.contact_email is the address THIS Organisation holds for this
-- account, and it is the only address any Organisation-facing read may use.
-- _organisation_contact_email is the one function in this surface allowed to touch
-- auth.users, it is a WRITE-side helper, and its header states the invariant this file
-- keeps: "After this change the Organisation READ surface touches the auth layer
-- NOWHERE." A closed account resolves to no address there, and to no address here.
--
-- ---------------------------------------------------------------------------
-- FOUR ANSWERS, AND THE THREE THAT ARE NOT AN ADDRESS ARE THREE, NOT ONE
-- ---------------------------------------------------------------------------
-- address_status is a CLOSED SERVER-SIDE VOCABULARY, like member_status and
-- address_status on list_organisation_member_rows, and for the same reason: the console
-- renders words from it, so a value invented later must arrive as a word nobody has
-- rendered rather than as a blank cell. The console prints an unrecognised status
-- verbatim.
--
--   on_record            we have an address, and it is returned.
--   account_closed       the account has been closed. close_account DESTROYED the
--                        address on purpose (ADR-0057), so there is nothing to print and
--                        that is a fact worth a school knowing rather than an absence to
--                        paper over.
--   none_recorded        they are still a member of this Organisation and no address was
--                        ever recorded for them. A permanent, ordinary state (ADR-0046
--                        §2.2 — exclude the VALUE, never the MEMBER).
--   no_longer_on_record  there is no membership row and nothing was stored on the audit
--                        row. Removal DELETES the membership (ADR-0059), so this is what
--                        an old event about a departed member says when nobody captured
--                        an address at the time.
--
-- account_closed AND no_longer_on_record MUST NOT COLLAPSE INTO ONE PHRASE (founder
-- decision, 2026-08-19). One of them is something the person chose and the school is
-- entitled to know; the other is something we cannot answer. Printing the same sentence
-- for both would tell a school its records had been lost when in fact somebody left.
--
-- A NULL id gets a NULL status, for the actor and the subject alike, because there is
-- nothing there to describe. A null actor_id is CORRECT and not missing — the operator
-- functions (credit_organisation_flow_pack, settle_organisation_seat_order) are granted
-- to nobody and run with the service role, which has no auth.uid(). What that cell ought
-- to say for a myClick operator is still a console question and still open; this function
-- does not invent an answer.
--
-- ---------------------------------------------------------------------------
-- THE SUBJECT'S LADDER STARTS WITH THE ROW'S OWN COPY, AND THAT ORDER IS THE POINT
-- ---------------------------------------------------------------------------
-- remove_organisation_member is the ONE writer permitted to store a person's address in
-- the audit log (A29 / ADR-0059), and it does it precisely so a removal can still name
-- who it was about after the membership row is deleted. That copy is captured at write
-- time and never updated, so it is consulted FIRST: an audit row records what was true
-- then, and resolving it against current state means it changes its mind. That was named
-- as the original defect in remove_organisation_member's own header, and reversing this
-- order would reintroduce it.
--
-- It also decides the one case where the two rules point different ways. A person removed
-- and then closing their account still has their address on that removal row, because
-- close_account clears the TRANSACTIONAL environment and the audit environment is retained
-- for child-safety traceability (ADR-0057 §8, amended 2026-08-17). The stored copy is not
-- something close_account destroyed, so 'account_closed' is not the true answer for it.
-- Every other event has no stored copy, so a closed account correctly reads as closed.
--
-- THE ::uuid CAST ON detail->>'account_id' IS DELIBERATE AND DELIBERATELY UNGUARDED. Every
-- writer builds that key with jsonb_build_object from a uuid argument, so a value that
-- cannot be cast is a writer bug and not user data. A regex guard would turn it into a
-- silently unresolved row, which is the failure this codebase refuses; this raises.
--
-- STABLE, security definer, empty search_path. Admin-gated INSIDE the query, so a
-- non-admin gets an empty result rather than an error — matching
-- list_organisation_audit_log and list_organisation_member_rows.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_audit_rows(p_organisation_id uuid)
returns table (
    id                     uuid,
    created_at             timestamptz,
    actor_id               uuid,
    actor_address          text,
    actor_address_status   text,
    action                 text,
    detail                 jsonb,
    subject_account_id     uuid,
    subject_address        text,
    subject_address_status text,
    invoice_number         text
)
language sql
stable
security definer
set search_path = ''
as $$
    with entry as (
        select a.id,
               a.created_at,
               a.actor_id,
               a.action,
               a.detail,
               a.invoice_number,
               -- The subject key every organisation-audience writer uses. A row that names
               -- nobody (an invite batch, a Flow top-up, a seat order) simply has no key
               -- here, and a null subject is a row with no subject rather than a subject we
               -- failed to resolve.
               nullif(a.detail->>'account_id', '')::uuid as subject_account_id,
               -- Written by remove_organisation_member and by nothing else. jsonb_build_object
               -- writes a JSON null when the member had no address on record, and ->> turns
               -- that back into SQL NULL, so "the key is present but empty" falls through to
               -- the live ladder exactly like a row that never carried the key at all.
               nullif(a.detail->>'subject_address', '')  as stored_subject_address
          from public.audit_log a
         where a.organisation_id = p_organisation_id
           and a.audience        = 'organisation'
           and public.is_organisation_admin(p_organisation_id)
    )
    select e.id,
           e.created_at,
           e.actor_id,

           -- ACTOR. No stored copy exists for an actor -- A29's exception is one writer and
           -- one field, and widening it to the actor would make this log a second address
           -- book. So the actor is resolved live or not at all.
           case when e.actor_id is null                  then null
                when actor_account.closed_at is not null then null
                else actor_member.contact_email
           end,
           case when e.actor_id is null                     then null
                when actor_account.closed_at is not null    then 'account_closed'
                when actor_member.contact_email is not null then 'on_record'
                when actor_member.account_id is not null    then 'none_recorded'
                else 'no_longer_on_record'
           end::text,

           e.action,
           -- The detail is returned UNCHANGED. It is the record of what was written, and a
           -- read that folded its own derived values into it would stop being that.
           e.detail,

           -- SUBJECT. The row's own captured copy first (see the header), then the live
           -- record, then the two states that are not an address.
           e.subject_account_id,
           case when e.subject_account_id is null           then null
                when e.stored_subject_address is not null   then e.stored_subject_address
                when subject_account.closed_at is not null  then null
                else subject_member.contact_email
           end,
           case when e.subject_account_id is null             then null
                when e.stored_subject_address is not null     then 'on_record'
                when subject_account.closed_at is not null    then 'account_closed'
                when subject_member.contact_email is not null then 'on_record'
                when subject_member.account_id is not null    then 'none_recorded'
                else 'no_longer_on_record'
           end::text,

           e.invoice_number
      from entry e
      -- LEFT on all four, so a row can never be lost to a join. An actor or subject with no
      -- membership in THIS Organisation, and an account row that is somehow absent, are
      -- states the ladder above has words for -- they are not reasons to drop an audit entry.
      left join public.organisation_membership actor_member
             on actor_member.organisation_id = p_organisation_id
            and actor_member.account_id      = e.actor_id
      left join public.account actor_account
             on actor_account.id = e.actor_id
      left join public.organisation_membership subject_member
             on subject_member.organisation_id = p_organisation_id
            and subject_member.account_id      = e.subject_account_id
      left join public.account subject_account
             on subject_account.id = e.subject_account_id
     order by e.created_at desc, e.id desc;
$$;

comment on function public.list_organisation_audit_rows(uuid) is
    'A66 — the Organisation console''s Audit log room in ONE read: every row of list_organisation_audit_log plus the ACTOR and the SUBJECT resolved to the address this Organisation has on record, so no entry ever names a person with a raw uuid. Resolved server-side for the same reason list_organisation_member_rows resolves an address — one round trip and one rule — and read from organisation_membership.contact_email, NEVER from auth.users, which the Organisation read surface touches nowhere. address_status is a CLOSED vocabulary (on_record / account_closed / none_recorded / no_longer_on_record) and the three non-address words are deliberately three: a closed account is something the person chose and close_account destroyed the address on purpose (ADR-0057), a member with nothing recorded is an ordinary permanent state, and a vanished membership with nothing captured is something we cannot answer — one phrase for all three would tell a school its records were lost when somebody had simply left. The subject ladder consults the address remove_organisation_member captured on the row FIRST (A29 / ADR-0059), because an audit row records what was true then and resolving it against current state makes it change its mind. A NEW function rather than a widening of list_organisation_audit_log, which stays granted and untouched: adding a column changes the return type, that needs a DROP and a CREATE, and a canonical file may not carry a DROP because it discards the ACL (the 0018/0032 failure). Admin-gated inside the query; non-admins get an empty result, not an error.';

-- EXECUTE posture. A new function starts at Postgres's default of EXECUTE TO PUBLIC, so the
-- revoke is not decoration -- it is what stops this read being reachable signed-out.
revoke execute on function public.list_organisation_audit_rows(uuid) from public, anon;
grant  execute on function public.list_organisation_audit_rows(uuid)  to authenticated;
