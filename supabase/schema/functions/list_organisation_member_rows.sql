-- public.list_organisation_member_rows
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_member_rows(organisation) -> the Members table, in one read
--
-- SEATS AND PEOPLE ARE ONE TABLE NOW. There is no seat-versus-person split at the
-- UI level any more: a member is identified by their ADDRESS, and a seat stops
-- being a row and becomes a COLUMN on the row that holds it. This function is what
-- makes that possible in one round trip — active members and live or dead addressed
-- invitations, as one ordered list, each carrying its licence and (for a
-- photographer) its own Flow position.
--
-- A29 (2026-08-14) — THERE ARE NO REMOVED ROWS TO LIST. Removal deletes the
-- membership row (ADR-0059), so a removed person leaves this table entirely rather
-- than sitting on it forever behind a Reinstate button. The 'removed' arm of the
-- status CASE is vestigial, kept because the enum still carries the value; migration
-- 0128 deleted the last rows that could reach it.
--
-- WHY IT IS A NEW FUNCTION AND NOT A WIDENING OF list_organisation_members. Changing
-- a return type needs a drop and a create, and 0112's header spends a page on why
-- that is the riskiest act available here: 0018's grant loss left create_account
-- anon-executable for fourteen migrations, because a DROP discards the ACL and the
-- CREATE restores Postgres' default of EXECUTE TO PUBLIC. A NEW function has no ACL
-- to lose. list_organisation_members stays exactly as it is, still granted, for
-- operators and for the 0112 tests.
--
-- Admin-gated INSIDE the query, in every source: a non-admin gets an empty result
-- rather than an error, matching list_organisation_members.
--
-- ===========================================================================
-- member_status IS A CLOSED SERVER-SIDE VOCABULARY, and that is deliberate.
-- ===========================================================================
-- Nothing about the joining ladder is stored: 0114 adds an addressee column and no
-- status column, because every state except the addressee is derivable from columns
-- that already exist, and a denormalised status is a second copy of a fact. The
-- console renders the word it is given; it never infers one. Same pattern, and same
-- reason, as 0112's contact_email_status — escapeHtml(null) renders a silently blank
-- cell, which is a no-silent-fallback violation.
--
--   awaiting_photographer_seat
--   awaiting_streaming_seat
--                        (A28) live, and NOTHING HAS BEEN EMAILED: the invitation was
--                        minted promising that licence and no seat of it could be
--                        reserved. email_state = 'awaiting_seat' and the promised
--                        product is on the row (0127). The word NAMES THE PRODUCT
--                        rather than saying "waiting for a seat", because the admin's
--                        next act is to give them one and the row is the only place
--                        that remembers which one was meant. Sorted FIRST: it is the
--                        only standing on this table where nobody has been told
--                        anything at all
--   awaiting_seat        (A28) the same state with a product this vocabulary has no
--                        word for yet. Unreachable while licence_product has two
--                        values, and here because a third would otherwise render as a
--                        blank cell, which is the no-silent-fallback failure this
--                        whole closed vocabulary exists to prevent
--   awaiting_email_verification
--                        addressee_email is not null, not revoked, not expired,
--                        used_count = 0, and the email is on its way  (A20 — was
--                        'invited'; the email starts the journey, so the standing
--                        names what we are waiting for)
--   invitation_expired   ... expiry < now()
--   invitation_cancelled ... revoked_at is not null
--   active               organisation_membership.state = 'active'
--   removed              organisation_membership.state = 'removed'. VESTIGIAL since
--                        A29 — removal deletes the row, so nothing produces this any
--                        more. It stays in the vocabulary because the enum still
--                        carries the value and a status CASE must be total, and
--                        because dropping a word from a CLOSED vocabulary is a
--                        breaking change to every reader of it.
--
-- THE A28 WORDS ARE STILL DERIVED, NOT STORED, which is what keeps this paragraph
-- true. What 0127 stores is the PROMISE — which licence this invitation was minted
-- for — and the promise is a fact about the invitation, not a stage in the ladder. The
-- standing is computed from it here, in one place, exactly as every other word is.
--
-- ===========================================================================
-- address_status IS A CLOSED VOCABULARY TOO, and A30 adds a word to it.
-- ===========================================================================
-- Members carry on_record / none_recorded / account_closed (0112). Invitation rows
-- carried exactly one word, 'addressed', because an invitation row without an address
-- was not returned at all. A30 gives them a second:
--
--   addressed          the invitation still holds the address it was sent to
--   address_forgotten  (A30) it HAD one and we let it go — thirty days after the
--                      invitation was revoked or expired
--                      (_sweep_dead_organisation_invitation_addresses), paying the
--                      retention debt ADR-0058 §4 recorded. `address` is NULL on this
--                      row, and this word is the only thing standing between that null
--                      and an empty cell
--
-- THE WORD AND THE PREDICATE ARE ONE CHANGE, not two. The arm below used to select on
-- `addressee_email is not null`, so nulling the column did not blank the cell — it
-- removed the ROW, silently, from the table an administrator reads to answer "did we
-- ever invite this person". Widening the predicate without adding the word would have
-- traded a vanished row for a blank one, which is the same failure wearing different
-- clothes. See the arm's own comment, and the header of the sweep.
--
-- ===========================================================================
-- delivery_status IS THE THIRD CLOSED VOCABULARY, and A48 is why there is one.
-- ===========================================================================
-- not_sent / in_flight / accepted / delivered / not_delivered / unknown, on invitation
-- rows only, NULL on a member row. It exists because this function had NO BRANCH ON
-- email_state at all: a failed invitation fell through to 'awaiting_email_verification'
-- and rendered identically to a healthy one, so an administrator who mistyped an address
-- saw "Invited" forever while the reason sat unread in email_last_error, reachable by no
-- RPC and named nowhere in the console. A-T34 proved the reserved-domain guard refuses an
-- undeliverable address before a request is shaped; this is the other half -- what becomes
-- of the rows that get PAST that guard and fail afterwards.
--
-- The full derivation, the reason 'accepted' and 'delivered' are two words rather than
-- one, and the reason the bounce is tested before email_state, are all on the CASE
-- itself, where a reader changing it will actually be standing.
--
-- A REDEEMED ADDRESSED INVITATION IS NOT RETURNED AT ALL. used_count > 0 means the
-- person is now a member, and they are already on this list as a member row. Showing
-- both would be one human rendered twice. It is also swept at accept time — accept
-- copies the address onto the membership row with stronger provenance — so a redeemed
-- invitation is both nulled AND excluded, and the used_count clause is what makes the
-- second of those independent of the first.
--
-- THAT DEDUPE IS KEYED ON THE TOKEN REDEEMED, SO ONE CASE ESCAPES IT, and this
-- paragraph used to claim it could not. If the person an addressed invitation was
-- written for joins on the COHORT LINK instead, the cohort link's used_count is the
-- one that moves. The addressed invitation keeps used_count = 0, stays unrevoked and
-- unexpired, and is therefore still returned by the arm below AND still live to
-- _organisation_invitation_is_live -- so the human really is rendered twice, and any
-- seat held for them stays out of the pool until the invitation expires. Nothing
-- sweeps it: 0117 releases by predicate and no cron or trigger fires at expiry.
--
-- IT IS NOT REPAIRED HERE, deliberately. A cohort-link join records
-- contact_email_provenance = 'snapshot' -- an address read off the account and never
-- proven to this Organisation -- so cancelling or releasing on the strength of it
-- would let somebody kill a stranger's invitation by pointing their own account at
-- that address and walking in on the open link. The console detects the pair from
-- the two rows it is already given and says so on the invitation's row, leaving the
-- admin to press Cancel. See the header on strandedInvitationNote in
-- web/console/views.js.
--
-- "ADDRESS CONFIRMED" AND "AWAITING FIRST SIGN-IN" ARE NOT STATES HERE, and this is
-- the one place the ladder is deliberately narrower than it was drawn.
--   * The proof of the address and the bind are ONE atomic RPC, so a
--     confirmed-but-not-joined row would be reachable only by a crash between two
--     calls and would last milliseconds. The durable record that the address was
--     PROVEN is address_provenance = 'confirmed' on the live membership row — the
--     column ADR-0057 §3 shipped for exactly this.
--   * "Awaiting first sign-in" is a FLAG ON ACTIVE, not a stage before it. The
--     honest proxy is has_identity_key: whether any device has ever provisioned
--     crypto for the account. A marketing officer who only ever uses the console
--     will be permanently false, so a status WORD saying "awaiting first sign-in"
--     would be a permanent lie about her. Both facts are returned and the console
--     renders the status word plus a sub-line, which preserves the reading without
--     inventing a state the data cannot sustain.
--
-- ===========================================================================
-- THE LICENCE COLUMN, AND WHY extra_licence_count EXISTS
-- ===========================================================================
-- One seat is reported per member, chosen photographer-before-streaming and then by
-- (created_at, id). A21 (2026-08-13) forbids holding two paid Organisation seats at
-- once (photographer includes streaming), enforced by 0124's index — so
-- extra_licence_count is defence-in-depth for pre-repair residue and for any path
-- that somehow still wrote a second seat, rather than a normal state. A hidden seat
-- is a billed seat nobody can find.
--
-- ===========================================================================
-- THE FLOW COLUMNS ARE PER PHOTOGRAPHER (ADR-0055 §2.3, amended 2026-08-09,
-- corrected 2026-08-12)
-- ===========================================================================
-- Each photographer's own ALLOWANCE FOR THE MONTH, then their draw on the
-- organisation's SHARED prepaid pack past it. That allowance is usually 200 GB and is
-- not always: a photographer licence funds 200 GB per calendar month IN TOTAL however
-- many accounts hold it, so a second holder of a seat already spent this month is
-- granted nothing by it, and once their own signup trial has lapsed too the row
-- records ZERO. This header said "each photographer's own 200 GB" while that was a
-- property of the person; it is a property of the seat. The pack is a single global
-- balance decomposed into DISJOINT
-- PREFIX SHARES ordered by first overflow — whoever overflows first draws first — so
-- the shares partition it and it can never be handed out twice. The arithmetic is
-- the same one _organisation_flow_reconcile_exhaustion writes with, restated here as
-- a read so the screen and the pause cannot disagree; flow_state and
-- flow_exhausted_at come off the row the reconcile stamped rather than being
-- recomputed, which is what keeps the grace clock stable while a pack credit moves
-- the percentages.
--
-- flow_pack_drawn_gb is least(overflow, share): what this photographer has ACTUALLY
-- eaten of the shared pack, not what they could still reach.
--
-- ALL SIX FLOW COLUMNS ARE NULL FOR A NON-PHOTOGRAPHER, deliberately. A member with
-- no photographer seat has no bundle, and a zero would read as "used nothing" rather
-- than "does not apply" — the console draws no bar at all for a null.
--
-- flow_state: ok < 80%, warning >= 80%, critical >= 90%, grace once exhausted_at is
-- stamped, paused once the grace window has run out. grace and paused are keyed on
-- exhausted_at rather than on the percentage, because the percentage moves when a
-- pack is credited and the grace clock must not restart when it does.
--
-- THE ZERO DENOMINATOR IS LOAD-BEARING, NOT BELT AND BRACES (corrected 2026-08-12).
-- This comment used to end "guarded even though an organisation-attributed row always
-- carries a 200 GB bundle", and that sentence denied the exact state the branch below
-- exists to render. Measured on a from-zero database: one seat, holder one publishes
-- 250 GB and is granted the seat's whole 200 GB, the seat is revoked and assigned to
-- holder two whose signup trial has lapsed, holder two publishes one byte. Their row is
-- ORGANISATION-ATTRIBUTED and carries bundled_gb = 0.00, so with no pack behind it
-- `bundle + share` is 0.00 and the guarded branch is REACHED. A guard described as
-- unreachable is a guard somebody deletes.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_member_rows(p_organisation_id uuid)
returns table (
    row_kind              text,
    account_id            uuid,
    invitation_id         uuid,
    address               text,
    address_provenance    public.organisation_contact_provenance,
    address_recorded_at   timestamptz,
    address_status        text,
    role                  public.organisation_role,
    member_status         text,
    delivery_status       text,
    delivery_detail       text,
    joined_at             timestamptz,
    removed_at            timestamptz,
    invited_at            timestamptz,
    invitation_expiry     timestamptz,
    has_identity_key      boolean,
    licence_id            uuid,
    licence_product       public.licence_product,
    extra_licence_count   integer,
    flow_bundled_gb       numeric,
    flow_consumed_gb      numeric,
    flow_pack_drawn_gb    numeric,
    flow_state            text,
    flow_exhausted_at     timestamptz,
    flow_grace_expires_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    with gate as (
        select public.is_organisation_admin(p_organisation_id) as ok
    ),
    pack as (
        -- One number for the whole organisation, read once rather than per row.
        select public._organisation_flow_pack_available(
                   p_organisation_id, date_trunc('month', now())::date) as avail
    ),
    seats as (
        -- Every organisation seat that is actually held, ranked so the reported one
        -- is deterministic: photographer beats streaming, then oldest.
        select l.assignee_id                                    as account_id,
               l.id                                             as licence_id,
               l.product,
               row_number() over (partition by l.assignee_id
                                  order by case when l.product = 'photographer' then 0 else 1 end,
                                           l.created_at, l.id)  as rn,
               count(*)    over (partition by l.assignee_id)    as held
          from public.licence l
         where l.organisation_id = p_organisation_id
           and l.assignee_id is not null
    ),
    held as (
        -- Seats RESERVED for somebody who has been invited and has not arrived
        -- (0117). Gated on liveness through the one shared predicate, so a seat
        -- whose invitation was cancelled or has expired shows on NO row: that seat
        -- went back to the pool the instant the invitation died, and printing a
        -- product beside "Cancelled" would promise a seat the person no longer has.
        -- licence_one_seat_per_invitation makes this at most one row per invitation,
        -- so the join below cannot multiply the members table.
        select l.held_for_invitation_id as invitation_id,
               l.id                     as licence_id,
               l.product
          from public.licence l
         where l.organisation_id = p_organisation_id
           and l.held_for_invitation_id is not null
           and public._organisation_invitation_is_live(l.held_for_invitation_id)
    ),
    flow_raw as (
        select f.account_id,
               f.consumed_gb,
               f.bundled_gb,
               f.overflow_started_at,
               f.exhausted_at,
               greatest(f.consumed_gb - f.bundled_gb, 0) as overflow,
               coalesce(sum(greatest(f.consumed_gb - f.bundled_gb, 0))
                          over (order by f.overflow_started_at asc nulls last, f.account_id
                                rows between unbounded preceding and 1 preceding), 0)
                                                        as funded_before
          from public.flow_usage_period f
         where f.organisation_id = p_organisation_id
           and f.period_start    = date_trunc('month', now())::date
    ),
    flow as (
        select fr.account_id,
               fr.consumed_gb,
               fr.bundled_gb,
               fr.exhausted_at,
               fr.overflow,
               greatest(p.avail - fr.funded_before, 0)                      as share,
               fr.bundled_gb + greatest(p.avail - fr.funded_before, 0)      as allowance
          from flow_raw fr
         cross join pack p
    ),
    members as (
        select 'member'::text                                    as row_kind,
               m.account_id,
               null::uuid                                        as invitation_id,
               case when a.closed_at is null then m.contact_email             end as address,
               case when a.closed_at is null then m.contact_email_provenance  end as address_provenance,
               case when a.closed_at is null then m.contact_email_recorded_at end as address_recorded_at,
               case
                   when a.closed_at is not null     then 'account_closed'
                   when m.contact_email is not null then 'on_record'
                   else 'none_recorded'
               end                                               as address_status,
               m.role,
               -- A29: no writer produces 'removed' any more (removal deletes the
               -- row). The CASE stays total against the enum rather than assuming
               -- 'active', because a status word inferred from an assumption is how a
               -- closed vocabulary starts lying.
               case when m.state = 'removed' then 'removed' else 'active' end as member_status,
               -- A48. NULL on a member row, and that is the column not applying rather
               -- than a state going unnamed. An invitation email is a thing that happens
               -- to an INVITATION; this person is already here, and whatever became of
               -- the mail that brought them stopped mattering the moment they arrived.
               -- Same shape as the six Flow columns, which are null for anyone holding no
               -- photographer seat. The console asks for it only on an invitation row.
               null::text                                        as delivery_status,
               null::text                                        as delivery_detail,
               m.joined_at,
               m.removed_at,
               null::timestamptz                                 as invited_at,
               null::timestamptz                                 as invitation_expiry,
               (a.identity_public_key is not null)               as has_identity_key,
               s.licence_id,
               s.product                                         as licence_product,
               -- greatest(..., 0) is load-bearing: a member holding NO seat has
               -- s.held null, and a bare "- 1" would report -1 extra licences.
               greatest(coalesce(s.held, 0)::integer - 1, 0)     as extra_licence_count,
               -- A photographer who has published nothing this month has no period
               -- row, so the bundle is resolved live rather than defaulted to a
               -- literal: "200" written here would be a second copy of a number
               -- _flow_bundled_gb owns, and would lie about anybody whose seat has
               -- already funded a colleague this month (2026-08-12: a licence funds
               -- 200 GB per calendar month in total, so the live answer for a
               -- second holder of a spent seat is ZERO, and that zero is exactly what
               -- the console must be able to print).
               --
               -- THE PERIOD IS THE CURRENT MONTH, which is the only period these Flow
               -- columns describe: f is joined on date_trunc('month', now()) too. It is
               -- passed rather than assumed inside the helper so nothing that reconciles
               -- a CLOSED period silently reads this month's remainder.
               case when s.product = 'photographer'
                    then coalesce(f.bundled_gb,
                                  public._flow_bundled_gb(m.account_id,
                                                          date_trunc('month', now())::date)) end as flow_bundled_gb,
               case when s.product = 'photographer' then coalesce(f.consumed_gb, 0) end  as flow_consumed_gb,
               case when s.product = 'photographer'
                    then least(coalesce(f.overflow, 0), coalesce(f.share, 0)) end        as flow_pack_drawn_gb,
               -- IS DISTINCT FROM, not <>. `s` is a LEFT JOIN, so a member holding
               -- no seat has a null product -- and `null <> 'photographer'` is NULL,
               -- which a CASE WHEN treats as not-taken. The branch fell through to
               -- the exhaustion tests below, which read the flow row joined on
               -- account alone with no seat predicate, so a photographer whose
               -- exhausted_at was stamped this month and whose seat was then revoked
               -- came back 'grace' or 'paused' while holding no photographer seat.
               -- revoke_licence nulls assignee_id and never touches
               -- flow_usage_period, so the stamp outlives the seat by design.
               --
               -- Nothing prints it today: the console draws no bar at all once
               -- flow_bundled_gb is null and never reaches the state word. Every
               -- other Flow column on this row is written in the POSITIVE form,
               -- `s.product = 'photographer'`, which yields NULL correctly; this was
               -- the only negation and the only one that was wrong.
               case when s.product is distinct from 'photographer' then null
                    when f.exhausted_at is not null
                         and f.exhausted_at + public._organisation_flow_grace_window() <= now() then 'paused'
                    when f.exhausted_at is not null                                     then 'grace'
                    when coalesce(f.allowance, 0) <= 0
                         then (case when coalesce(f.consumed_gb, 0) <= 0 then 'ok' else 'critical' end)
                    when coalesce(f.consumed_gb, 0) * 100 / f.allowance >= 90            then 'critical'
                    when coalesce(f.consumed_gb, 0) * 100 / f.allowance >= 80            then 'warning'
                    else 'ok'
               end                                               as flow_state,
               case when s.product = 'photographer' then f.exhausted_at end as flow_exhausted_at,
               case when s.product = 'photographer' and f.exhausted_at is not null
                    then f.exhausted_at + public._organisation_flow_grace_window() end   as flow_grace_expires_at
          from public.organisation_membership m
          -- LEFT, so the roster cannot lose a row to a join even though the foreign
          -- key makes that unreachable.
          left join public.account a on a.id = m.account_id
          left join seats s on s.account_id = m.account_id and s.rn = 1
          left join flow  f on f.account_id = m.account_id
         cross join gate g
         where m.organisation_id = p_organisation_id
           and g.ok
    ),
    invitations as (
        select 'invitation'::text                                as row_kind,
               null::uuid                                        as account_id,
               i.id                                              as invitation_id,
               i.addressee_email                                 as address,
               null::public.organisation_contact_provenance      as address_provenance,
               null::timestamptz                                 as address_recorded_at,
               -- A30 — THE RETENTION SWEEP GETS A WORD, and this is the whole of what
               -- stops it being a silent deletion. See the header block above the
               -- vocabulary: a swept row has a NULL address, and the arm below still
               -- returns it, so without a word here the cell would render empty and
               -- the row would read as a rendering fault.
               case when i.addressee_email_forgotten_at is not null
                    then 'address_forgotten'
                    else 'addressed' end::text                   as address_status,
               i.role,
               case
                   when i.revoked_at is not null then 'invitation_cancelled'
                   when i.expiry < now()         then 'invitation_expired'
                   -- A28. Held back for want of a seat: nothing has been emailed, and
                   -- the word names the product so the row remembers what was meant.
                   when i.email_state = 'awaiting_seat'
                        and i.awaiting_licence_product = 'photographer'
                                                 then 'awaiting_photographer_seat'
                   when i.email_state = 'awaiting_seat'
                        and i.awaiting_licence_product = 'streaming'
                                                 then 'awaiting_streaming_seat'
                   when i.email_state = 'awaiting_seat'
                                                 then 'awaiting_seat'
                   else 'awaiting_email_verification'
               end                                               as member_status,
               -- A48 — WHAT BECAME OF THE EMAIL, which this function had no branch on at
               -- all until now. Every arm of the status CASE above lands a live addressed
               -- invitation on 'awaiting_email_verification' whether the mail was
               -- delivered, refused before it was shaped, abandoned after five failed
               -- attempts, or bounced off the recipient's server an hour later. All four
               -- rendered identically, so an administrator who mistyped an address read
               -- "Invited" forever and the reason -- sitting in email_last_error the whole
               -- time -- was reachable by no RPC and named nowhere in the console.
               --
               -- A CLOSED VOCABULARY, like member_status and address_status above it, and
               -- derived rather than stored for the same reason: every word below is a
               -- reading of columns that already exist.
               --
               --   not_sent    nothing has been emailed. email_state is 'awaiting_seat'
               --               (A28, held for want of a licence seat) or NULL (a cohort
               --               link, or a pre-A20 row that never joined the mail rail)
               --   in_flight   queued or mid-attempt: 'pending' or 'sending'
               --   accepted    Resend took it and nothing has come back either way. NOT
               --               "delivered" -- see below
               --   delivered   the receiving mail server accepted it, per the
               --               email.delivered webhook. The only word here that is
               --               EVIDENCE of anything reaching anybody
               --   not_delivered  the fault. Either the send never got out
               --               (email_state = 'failed') or it went and bounced
               --   unknown     email_state holds a word this CASE has never heard of.
               --               Unreachable today, and here because the alternative to a
               --               word is a blank cell, which is the silent fallback this
               --               whole closed-vocabulary habit exists to prevent
               --
               -- 'accepted' AND 'delivered' ARE TWO WORDS ON PURPOSE, and collapsing them
               -- would quietly destroy the thing A58 needs. email_sent_at records that
               -- Resend's API returned 200; it is not proof that a mail server anywhere
               -- took the message. A58's billing rule is fail-closed on delivery -- billing
               -- may not start unless a warning was PROVABLY delivered -- and only the
               -- delivered webhook can carry that. The console renders both as a healthy
               -- "Invited", so the split costs the administrator nothing and leaves the
               -- evidence standing.
               --
               -- THE BOUNCE IS TESTED BEFORE email_state, because a bounced row IS 'sent'
               -- and always will be: the send happened, and record_organisation_
               -- invitation_delivery_event deliberately leaves email_state alone. Ordering
               -- these the other way round would let every bounce render as "accepted",
               -- which is the exact bug this arm is here to fix, wearing a newer coat.
               case
                   when i.email_bounced_at is not null            then 'not_delivered'
                   when i.email_state = 'failed'                  then 'not_delivered'
                   when i.email_state is null
                        or i.email_state = 'awaiting_seat'        then 'not_sent'
                   when i.email_state in ('pending', 'sending')   then 'in_flight'
                   when i.email_state = 'sent'
                        and i.email_delivered_at is not null      then 'delivered'
                   when i.email_state = 'sent'                    then 'accepted'
                   else 'unknown'
               end                                               as delivery_status,
               -- THE REASON, IN THE SENDER'S OR THE RECEIVER'S OWN WORDS. A fault word
               -- with no reason is only half the complaint: "not delivered" tells an
               -- administrator to act and not what to fix. The bounce detail is the
               -- receiving server's verdict as Resend worded it; email_last_error is our
               -- own note of a send that never got out. A row carrying neither returns
               -- NULL, and the console supplies the sentence -- a reason we do not have is
               -- not a reason to invent.
               case
                   when i.email_bounced_at is not null
                        then i.email_bounce_detail
                   when i.email_state = 'failed'
                        then i.email_last_error
               end                                               as delivery_detail,
               null::timestamptz                                 as joined_at,
               null::timestamptz                                 as removed_at,
               i.created_at                                      as invited_at,
               i.expiry                                          as invitation_expiry,
               null::boolean                                     as has_identity_key,
               -- THE HELD SEAT, ON THE ROW OF THE PERSON IT IS HELD FOR (0117).
               -- These two were hard-coded null here, which is what made the
               -- invited row's licence control say "None - set one once they join".
               -- A seat can now be allocated before somebody arrives, so the row
               -- names the seat and its product, and the console renders it as held
               -- with a note that it goes live when they get here.
               h.licence_id,
               h.product                                         as licence_product,
               -- Still 0: one invitation may hold at most one seat
               -- (licence_one_seat_per_invitation), so there is never an extra.
               0                                                 as extra_licence_count,
               null::numeric                                     as flow_bundled_gb,
               null::numeric                                     as flow_consumed_gb,
               null::numeric                                     as flow_pack_drawn_gb,
               null::text                                        as flow_state,
               null::timestamptz                                 as flow_exhausted_at,
               null::timestamptz                                 as flow_grace_expires_at
          from public.organisation_invitation i
          left join held h on h.invitation_id = i.id
         cross join gate g
         where i.organisation_id  = p_organisation_id
           -- A30 — THIS PREDICATE IS THE TRAP THE SWEEP WALKED INTO, and the second
           -- disjunct is the repair. It used to read `addressee_email is not null`
           -- alone, which meant nulling the column did not blank a cell — it made the
           -- ROW DISAPPEAR from this table, silently, thirty days after a
           -- cancellation. addressee_email_forgotten_at is what separates the two
           -- states a bare null collapses: a COHORT LINK never had an address and is
           -- correctly absent, while a SWEPT invitation had one and we let it go, and
           -- an administrator asking "did we ever invite this person" is owed that row
           -- and the word above.
           and (i.addressee_email is not null
                or i.addressee_email_forgotten_at is not null)
           -- A redeemed invitation is a member now, and is on this list as one. This
           -- clause is the only thing keeping its INVITATION row out, and since the
           -- 2026-08-17 reversal of A30 that is load-bearing rather than a belt: a
           -- redeemed row now KEEPS its addressee_email until the sweep forgets it
           -- thirty days after expiry, so it satisfies the disjunct above and would
           -- otherwise be listed twice - once as a member, once as an invitation
           -- nobody has accepted.
           and i.used_count = 0
           and g.ok
    ),
    all_rows as (
        select * from members
        union all
        select * from invitations
    )
    select r.row_kind, r.account_id, r.invitation_id, r.address, r.address_provenance,
           r.address_recorded_at, r.address_status, r.role, r.member_status,
           r.delivery_status, r.delivery_detail, r.joined_at,
           r.removed_at, r.invited_at, r.invitation_expiry, r.has_identity_key,
           r.licence_id, r.licence_product, r.extra_licence_count, r.flow_bundled_gb,
           r.flow_consumed_gb, r.flow_pack_drawn_gb, r.flow_state, r.flow_exhausted_at,
           r.flow_grace_expires_at
      from all_rows r
     -- PINNED ORDER: the people who need an action first, then the roster in tenure
     -- order. Tests assert it, so it is a contract rather than a default.
     --
     -- A28 PUTS THE HELD ROWS AHEAD OF EVERYTHING, and the relative order of every
     -- word that existed before is unchanged. They are first because they are the only
     -- rows on this table where nothing at all has happened yet: no email has gone, so
     -- the person does not know they were invited, and only the administrator can move
     -- it. An expired invitation at least reached somebody.
     order by case r.member_status
                  when 'awaiting_photographer_seat'  then 0
                  when 'awaiting_streaming_seat'     then 0
                  when 'awaiting_seat'               then 0
                  when 'awaiting_email_verification' then 1
                  when 'invitation_expired'          then 2
                  when 'invitation_cancelled'        then 3
                  when 'active'                      then 4
                  else 5
              end,
              coalesce(r.joined_at, r.invited_at);
$$;

comment on function public.list_organisation_member_rows(uuid) is
    'The Organisation console''s Members table in ONE read: active members and addressed invitations as one ordered list, each carrying the seat it holds as a COLUMN rather than a separate row, and, for a photographer, their OWN Flow position (ADR-0055 §2.3 as amended 2026-08-09, corrected 2026-08-12) — THE ALLOWANCE THEIR PERIOD RECORDED, their draw on the Organisation''s shared prepaid pack past it by disjoint prefix share, and their own warning / grace / paused state. That allowance is usually 200 GB and is not always: a photographer licence funds 200 GB per calendar month IN TOTAL however many accounts hold it, so a second holder of a seat already spent this month whose signup trial has also lapsed is organisation-attributed with a bundle of ZERO, which is why the zero denominator on the state percentage is a reachable state and not a defensive flourish. member_status is a CLOSED server-side vocabulary (awaiting_photographer_seat, awaiting_streaming_seat, awaiting_seat, awaiting_email_verification, invitation_expired, invitation_cancelled, active, removed) derived from existing columns; A20 renamed the live-invitation word from invited so the standing names the email journey, A28 added the three awaiting-a-seat words for an invitation minted promising a licence that could not be seated - nothing has been emailed to those people, so they sort FIRST, and the word names the product because giving them one is the administrator''s next act - and A29 made ''removed'' vestigial: removal deletes the membership row, so a removed person leaves this table rather than sitting on it behind a Reinstate button, and the word survives only because the enum does. A redeemed invitation is not returned, because that person is now a member row. address_status is a closed vocabulary as well (on_record / none_recorded / account_closed for members, addressed for invitations), and A30 adds ''address_forgotten'': the retention sweep nulls addressee_email thirty days after an invitation was revoked or expired, and this arm selects invitation rows on the address being present - so the word and the widened predicate that keeps a swept row on the table are ONE change, because nulling the column alone would have made the row VANISH silently and widening alone would have rendered a blank cell. A48 adds a THIRD closed vocabulary, delivery_status (not_sent / in_flight / accepted / delivered / not_delivered / unknown, and NULL on a member row because the column does not apply there), with delivery_detail carrying the reason beside it: this function had no branch on email_state at all, so a failed invitation fell through to ''awaiting_email_verification'' and rendered exactly like a healthy one while the reason sat in email_last_error, reachable by no RPC. ''accepted'' and ''delivered'' are deliberately two words - the first means Resend''s API took the request and the second means a mail server did, and only the second is evidence A58''s fail-closed billing rule can stand on. Admin-gated inside the query; non-admins get an empty result, not an error. A NEW function rather than a widening of list_organisation_members, which would have needed a drop-and-create and the ACL loss that carries - a cost A48 did pay here, because two columns on a RETURNS TABLE cannot be added any other way; migration 0136 drops and this file re-grants, with a test asserting the result from pg_proc.';

revoke execute on function public.list_organisation_member_rows(uuid) from public, anon;
grant  execute on function public.list_organisation_member_rows(uuid)  to authenticated;
