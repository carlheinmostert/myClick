-- 0129_organisation_seat_order.sql
--
-- THE ORDER. An Organisation administrator adds seats, sees the new monthly
-- commitment, places it, and the seats are live before anybody has paid.
--
-- WHY THIS ORDINAL IS GENUINELY NEEDED. 0115 gave the console somewhere to put a
-- REQUEST -- an intention, recorded, charged to nobody, settled out of band by an
-- operator. docs/organisation-licences-page-design.md rejects that framing outright
-- (§1): "nobody buying anything anywhere else recognises the gesture". What replaces
-- it is an ORDER, and an order is a different entity with a different lifecycle and,
-- crucially, MONEY ON IT. 0115's table cannot become this one by widening: its own
-- test (supabase/tests/0115_seat_change_requests.test.sql, section G) FAILS THE BUILD
-- if a column matching price|amount|currency|cost|invoice|charge|payment ever appears
-- on it, and that guard is correct -- it is what stops "Request these changes"
-- quietly becoming "Buy" over a function that mints nothing.
--
-- So the request table is left exactly as it is, guard and all, and the order is a
-- NEW table beside it. Both are real history. A request recorded what a school WANTED
-- while there was no way to give it to them; an order records what a school BOUGHT.
--
-- ---------------------------------------------------------------------------
-- THE TRUST MODEL CHANGES HERE, AND IT IS THE LARGEST THING IN THIS FILE
-- ---------------------------------------------------------------------------
-- Until now the only function that mints an organisation seat is
-- sync_organisation_subscription, and it is granted to NOBODY because -- in its own
-- header's capitals -- it "RECONCILES A SUBSCRIPTION'S STATE AND VERIFIES NO
-- RECEIPT". The posture was: no seat is minted until a payment provider has been
-- checked.
--
-- place_organisation_seat_order mints seats for a signed-in administrator with no
-- receipt anywhere. That is not an oversight and it is not a weakening of
-- sync_organisation_subscription's ACL, which is untouched and still granted to
-- nobody. It is a deliberate move from RECEIPT-VERIFIED to CREDIT-EXTENDED, and the
-- reason is in the design document §5: schools do not pay by card. They pay on
-- invoice, on terms, through a finance office, on a cycle. An administrator who adds
-- a Photographer seat on Friday because a teacher is shooting the gala on Monday
-- cannot wait for Thursday's payment batch. Holding the seat until money clears
-- imports a latency that has nothing to do with us and that the customer experiences
-- as the product being broken.
--
-- What we accept in exchange is ordinary commercial credit risk, and the mitigations
-- are ordinary commercial ones: the order is immutable, it records what it was quoted
-- at, an invoice follows on terms, and an order that pushes the monthly commitment
-- past the soft cap is FLAGGED TO THE OPERATOR while still provisioning -- because a
-- cap that blocked would make "seats go live at once" a lie in exactly the case where
-- the money is largest.
--
-- NON-PAYMENT DOES NOT USE organisation.state = 'suspended', and this file will not
-- grow a path that does. is_organisation_admin requires state = 'active', so
-- suspending a school blanks its entire console -- including the very invoice being
-- chased. Whatever the eventual refusal is, it is not this one.
--
-- ---------------------------------------------------------------------------
-- WHAT IS ON THE ROW, AND WHY EACH OF IT
-- ---------------------------------------------------------------------------
-- BEFORE AND AFTER, BOTH. The seat figures the console sends are ABSOLUTE TARGETS
-- (0115's reasoning, unchanged and correct: a delta recorded against a moving
-- inventory goes stale). But an operator reading this row in six months needs to see
-- what the school actually bought, and "11 photographer seats" alone does not say
-- whether that was three new ones or a reduction. So both ends are recorded, the
-- delta is derivable from them, and neither is a second copy of a truth that can go
-- stale -- they are facts about one instant that nothing ever updates.
--
-- THE QUOTED RATES, NOT ONLY THE QUOTED TOTALS. discount_percent and
-- vat_rate_percent are stored because _vat_rate_percent() is a bare constant with no
-- date argument: the day the statutory rate moves, every function in this schema
-- returns the new one, and an order that stored only its totals could no longer be
-- explained. A stored rate is the only thing that lets somebody re-derive this
-- invoice line by line a year later. The unit prices are stored for the same reason,
-- against the day R99 becomes R109.
--
-- THE FOUR PRINTED LINES, AND THEY ADD UP BY CONSTRAINT. subtotal - discount = net
-- and net + VAT = total are CHECK constraints on this table, not merely properties of
-- the function that writes it. get_organisation_billing's header explains why the
-- rounding is CHAINED rather than parallel -- so that the printed page adds up when a
-- human adds it with a pen -- and a stored copy of those figures that did not add up
-- would be an invoice nobody could defend. The constraint is what makes a future
-- writer unable to get it wrong quietly.
--
-- THE PACK IS ITS OWN THREE LINES AND CARRIES NO DISCOUNT. A Flow Expansion Pack is a
-- ONE-OFF (ADR-0042 §2.6) and must never enter a figure a bursar puts in an annual
-- budget, which is why every recurring column here is prefixed monthly_. And the
-- negotiated discount is SEATS ONLY (founder decision, 2026-08-15, settling the
-- design's §12 question 7): pack pricing is flat and strictly proportional at
-- R0.50/GB with no volume curve, so a pack line is size x rate and nothing else.
-- There is deliberately no pack_discount column -- a column that is always zero is a
-- question, and the answer to it is "no".
--
-- NO OVERDUE COLUMN, AND THAT IS THE POINT. There are THREE states -- placed,
-- invoiced, paid. Overdue is DERIVED at read time from invoiced_at plus
-- payment_terms_days, because a stored overdue flag is a fact about the clock that
-- something would have to keep true, and nothing in this schema runs on a clock. A
-- flag nobody flips is worse than no flag: it reads "not overdue" forever.
--
-- ONE ROW IS NEVER SUPERSEDED. Unlike 0115, an order does not close a prior one --
-- every order is a purchase that happened, and the history is the whole list.

create table if not exists public.organisation_seat_order (
    id                          uuid primary key default gen_random_uuid(),
    organisation_id             uuid not null references public.organisation (id) on delete cascade,
    -- ON DELETE SET NULL, not cascade: an order outlives the administrator who
    -- placed it. A29 deletes the membership row on removal, and a purchase whose
    -- record vanished with the person who made it is not a purchase record.
    placed_by                   uuid references public.account (id) on delete set null,
    -- clock_timestamp(), NOT now(), and it is the only place in this schema that
    -- makes that distinction. now() is the TRANSACTION's start instant, so two rows
    -- written in one transaction carry the identical value and "newest first" then
    -- falls through to an ORDER BY on a random uuid -- which is no order at all. The
    -- console shows the newest order as its placed-order block, so an arbitrary
    -- tie-break is a screen that reports the wrong purchase. clock_timestamp() is
    -- also the more honest reading of the column name: it is the instant this row was
    -- written, not the instant the surrounding transaction began.
    placed_at                   timestamptz not null default clock_timestamp(),

    -- What was ordered. Absolute targets, with the standing counts they were placed
    -- against, so the delta is derivable and neither figure has to be trusted alone.
    photographer_seats_before   integer not null,
    streaming_seats_before      integer not null,
    photographer_seats_after    integer not null,
    streaming_seats_after       integer not null,
    -- An AMOUNT, not a target: a prepaid pack rolls over and cannot be reduced, so
    -- there is nothing a lower target could mean (0115's reasoning, unchanged).
    flow_pack_topup_gb          numeric(12,2) not null default 0,

    -- What it was quoted at. Rates first, so the lines beneath can be re-derived.
    currency                    text not null default 'ZAR',
    vat_treatment               text not null default 'exclusive',
    vat_rate_percent            numeric(5,2) not null,
    discount_percent            numeric(5,2) not null,
    photographer_unit_ex_vat    numeric(12,2) not null,
    streaming_unit_ex_vat       numeric(12,2) not null,
    -- Four decimals, deliberately. The flat Flow rate is R0.50 a GB today and the
    -- column has to be able to hold a rate that is not a whole cent.
    flow_gb_unit_ex_vat         numeric(12,4) not null,

    -- The recurring commitment this order leaves the Organisation on. Every one of
    -- these is prefixed monthly_ so a one-off can never be folded into an annual
    -- budget figure by accident.
    monthly_subtotal_ex_vat     numeric(12,2) not null,
    monthly_discount_ex_vat     numeric(12,2) not null,
    monthly_net_ex_vat          numeric(12,2) not null,
    monthly_vat_amount          numeric(12,2) not null,
    monthly_total_incl_vat      numeric(12,2) not null,

    -- The one-off half. No discount line: the discount is seats only.
    pack_subtotal_ex_vat        numeric(12,2) not null default 0,
    pack_vat_amount             numeric(12,2) not null default 0,
    pack_total_incl_vat         numeric(12,2) not null default 0,

    -- THE SOFT CAP IS AN ALERT, NOT A BRAKE. The order provisions either way; this
    -- records that it crossed, and the amount it was measured against, so a later
    -- change to the cap cannot restate whether a past order tripped it.
    soft_cap_amount_incl_vat    numeric(12,2) not null,
    exceeds_soft_cap            boolean not null default false,

    state                       text not null default 'placed',
    payment_terms_days          integer not null default 30,
    invoice_number              text,
    invoiced_at                 timestamptz,
    paid_at                     timestamptz,
    note                        text,

    constraint organisation_seat_order_seats_check
        check (photographer_seats_before >= 0 and streaming_seats_before >= 0
           and photographer_seats_after  >= 0 and streaming_seats_after  >= 0),
    constraint organisation_seat_order_topup_check
        check (flow_pack_topup_gb >= 0),
    constraint organisation_seat_order_rates_check
        check (vat_rate_percent >= 0 and vat_rate_percent <= 100
           and discount_percent >= 0 and discount_percent <= 100),
    constraint organisation_seat_order_units_check
        check (photographer_unit_ex_vat >= 0 and streaming_unit_ex_vat >= 0
           and flow_gb_unit_ex_vat >= 0),
    constraint organisation_seat_order_terms_check
        check (payment_terms_days > 0),
    -- THE PRINTED LINES ADD UP, BY CONSTRAINT. Not a property of the writer: a
    -- property of the row. An invoice whose columns do not sum is one a school's
    -- finance office is right to reject, and the human is always right in that
    -- argument.
    constraint organisation_seat_order_monthly_adds_up
        check (monthly_subtotal_ex_vat - monthly_discount_ex_vat = monthly_net_ex_vat
           and monthly_net_ex_vat + monthly_vat_amount = monthly_total_incl_vat),
    constraint organisation_seat_order_pack_adds_up
        check (pack_subtotal_ex_vat + pack_vat_amount = pack_total_incl_vat),
    constraint organisation_seat_order_state_check
        check (state in ('placed', 'invoiced', 'paid')),
    -- The three states and their two instants travel together in both directions. A
    -- paid order with no invoice, or an invoiced one with no invoice instant, is a
    -- half-state nobody has copy for -- and "overdue" is derived from invoiced_at, so
    -- an invoiced row without one would be permanently, silently not overdue.
    constraint organisation_seat_order_invoiced_check
        check ((state in ('invoiced', 'paid')) = (invoiced_at is not null)),
    constraint organisation_seat_order_paid_check
        check ((state = 'paid') = (paid_at is not null)),
    constraint organisation_seat_order_currency_check
        check (currency = 'ZAR' and vat_treatment = 'exclusive')
);

alter table public.organisation_seat_order enable row level security;
revoke all on public.organisation_seat_order from anon, authenticated;

-- The console's only query: this Organisation's orders, newest first.
create index if not exists organisation_seat_order_recent_idx
    on public.organisation_seat_order (organisation_id, placed_at desc);

-- The operator's query: what is still owed.
create index if not exists organisation_seat_order_unpaid_idx
    on public.organisation_seat_order (organisation_id, invoiced_at)
    where state <> 'paid';

-- ---------------------------------------------------------------------------
-- IMMUTABLE ONCE PLACED, ENFORCED ON THE TABLE
-- ---------------------------------------------------------------------------
-- Founder decision: an order is immutable once placed. Reducing seats is a separate
-- act under the same floor rules, not an edit of what was already bought.
--
-- Enforced here rather than only in the functions, for the same reason 0112's
-- recorded-address ratchet is: a rule that lives in a function is a rule the NEXT
-- function forgets. The only columns a settlement may move are the three that carry
-- the invoice's progress, and nothing may delete a row at all -- an order that was
-- placed and then made to disappear is the single worst failure available on a table
-- that records what a school agreed to pay.
--
-- THE FUNCTION IS DEFINED HERE AS WELL AS IN ITS CANONICAL FILE, and that is the
-- house pattern rather than a slip -- 0112 does the identical thing for the
-- recorded-address ratchet. The deploy applies every migration first and the
-- canonical functions afterwards, so a CREATE TRIGGER in a migration whose function
-- exists only in supabase/schema/functions/ would fail on a from-zero apply. The
-- canonical file is byte-identical and is where every future edit lands (ADR-0050);
-- this copy exists so the trigger has something to point at on the way past.
create or replace function public.organisation_seat_order_is_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if tg_op = 'DELETE' then
        raise exception 'organisation_seat_order: an order cannot be deleted. It is the record of what an Organisation agreed to pay, and a purchase that was made to disappear is the worst failure this table has available.'
            using errcode = 'restrict_violation';
    end if;

    if new.id                        is distinct from old.id
       or new.organisation_id        is distinct from old.organisation_id
       or new.placed_at              is distinct from old.placed_at
       or new.photographer_seats_before is distinct from old.photographer_seats_before
       or new.streaming_seats_before    is distinct from old.streaming_seats_before
       or new.photographer_seats_after  is distinct from old.photographer_seats_after
       or new.streaming_seats_after     is distinct from old.streaming_seats_after
       or new.flow_pack_topup_gb     is distinct from old.flow_pack_topup_gb
       or new.currency               is distinct from old.currency
       or new.vat_treatment          is distinct from old.vat_treatment
       or new.vat_rate_percent       is distinct from old.vat_rate_percent
       or new.discount_percent       is distinct from old.discount_percent
       or new.photographer_unit_ex_vat is distinct from old.photographer_unit_ex_vat
       or new.streaming_unit_ex_vat    is distinct from old.streaming_unit_ex_vat
       or new.flow_gb_unit_ex_vat      is distinct from old.flow_gb_unit_ex_vat
       or new.monthly_subtotal_ex_vat  is distinct from old.monthly_subtotal_ex_vat
       or new.monthly_discount_ex_vat  is distinct from old.monthly_discount_ex_vat
       or new.monthly_net_ex_vat       is distinct from old.monthly_net_ex_vat
       or new.monthly_vat_amount       is distinct from old.monthly_vat_amount
       or new.monthly_total_incl_vat   is distinct from old.monthly_total_incl_vat
       or new.pack_subtotal_ex_vat     is distinct from old.pack_subtotal_ex_vat
       or new.pack_vat_amount          is distinct from old.pack_vat_amount
       or new.pack_total_incl_vat      is distinct from old.pack_total_incl_vat
       or new.soft_cap_amount_incl_vat is distinct from old.soft_cap_amount_incl_vat
       or new.exceeds_soft_cap         is distinct from old.exceeds_soft_cap
       or new.note                     is distinct from old.note
       or new.payment_terms_days       is distinct from old.payment_terms_days
    then
        raise exception 'organisation_seat_order: an order is immutable once placed. Only its invoice state may move. Reducing seats is a separate act under the same floor rules, not an edit of what was already bought.'
            using errcode = 'restrict_violation';
    end if;

    return new;
end;
$$;

revoke execute on function public.organisation_seat_order_is_immutable() from public, anon, authenticated;

-- The trigger itself, because a trigger is schema and belongs in a migration.
drop trigger if exists organisation_seat_order_is_immutable
    on public.organisation_seat_order;
create trigger organisation_seat_order_is_immutable
    before update or delete on public.organisation_seat_order
    for each row execute function public.organisation_seat_order_is_immutable();

comment on table public.organisation_seat_order is
    'An ORDER placed by an Organisation admin: seats provisioned immediately, invoiced on terms (docs/organisation-licences-page-design.md §5). It REPLACES the "Request these changes" framing 0115 built, and is a NEW table rather than a widening of organisation_seat_change_request because that table''s own test fails the build if a money column ever appears on it -- correctly, since that guard is what stopped a request pretending to be a purchase. THE TRUST MODEL HERE IS CREDIT-EXTENDED, NOT RECEIPT-VERIFIED: nothing checks that a payment happened, because schools pay on invoice through a finance office and holding a seat until the batch clears means a teacher cannot shoot Monday''s gala. sync_organisation_subscription is untouched and still granted to nobody. Records BOTH the before and after seat counts, so the delta is derivable; the quoted RATES as well as the quoted totals, because _vat_rate_percent() is a bare constant and a stored rate is the only way this row still reads correctly after a rate change; and four monthly lines that add up BY CONSTRAINT. The pack is a one-off and carries no discount line -- the negotiated discount is seats only. THREE states (placed, invoiced, paid); overdue is DERIVED from invoiced_at plus payment_terms_days and never stored, because a stored flag about the clock is one nothing in this schema would ever flip. Immutable once placed, enforced by a trigger. Deny-all: RLS on with no policies, anon and authenticated revoked; written only through admin-gated SECURITY DEFINER RPCs and settled only by an operator through a function granted to nobody.';

comment on column public.organisation_seat_order.photographer_seats_after is
    'How many photographer seats the Organisation holds as a result of this order. An ABSOLUTE TARGET, floored at the seats already OUT OF THE POOL -- assigned or held for somebody who has been invited (0117) -- because choosing whose seat to take away is not a stepper''s decision.';
comment on column public.organisation_seat_order.flow_pack_topup_gb is
    'Gigabytes of prepaid Flow Expansion Pack bought ON TOP of the current balance. An AMOUNT, not a target: a pack rolls over and cannot be reduced. Credited to the pack in the same transaction that places the order.';
comment on column public.organisation_seat_order.vat_rate_percent is
    'The VAT rate this order was QUOTED at, as a percent (15, not 0.15). Stored rather than read back from _vat_rate_percent(), which is a bare constant with no date argument: the day the statutory rate moves, every function returns the new one and an order that had not stored its own could no longer be explained line by line.';
comment on column public.organisation_seat_order.discount_percent is
    'The negotiated discount this order was QUOTED at. Stored for the same reason as the VAT rate: a later change to organisation.discount_percent must never restate an order already placed. Same discipline as commission_accrual, which records the rate and the revenue at the moment it was computed.';
comment on column public.organisation_seat_order.exceeds_soft_cap is
    'True when the monthly GROSS commitment this order leaves the Organisation on is over the soft cap. THE CAP IS AN ALERT, NOT A BRAKE: the order provisions either way, because a cap that blocked would make "seats go live at once" false in exactly the case where the money is largest. soft_cap_amount_incl_vat records what it was measured against, so moving the cap cannot restate whether a past order crossed it.';
comment on column public.organisation_seat_order.state is
    'placed (seats are live, no invoice yet), invoiced (an invoice has been raised out of band), or paid. There is deliberately no overdue state: overdue is DERIVED from invoiced_at plus payment_terms_days at read time, because a stored flag about the passage of time is one nothing in this schema would ever flip.';
comment on column public.organisation_seat_order.invoice_number is
    'The operator''s invoice reference, set when the invoice is raised out of band. Null while the order is merely placed -- the console says "invoice to follow" rather than inventing a number.';

-- ---------------------------------------------------------------------------
-- DOCUMENTATION DRIFT ON 0115, REPAIRED WHILE THE SUBJECT IS OPEN
-- ---------------------------------------------------------------------------
-- 0117 widened the seat-change floor from "assigned" to "out of the pool" -- assigned
-- OR held for somebody who has been invited -- and updated the code and its runtime
-- error text. It did not update 0115's column comments, which have said "HANDED OUT"
-- ever since, and migrations are append-only so the wrong sentence cannot be edited
-- where it was written. docs/organisation-licences-page-design.md §11.1 found it.
--
-- A comment is idempotent and this is the file that is already talking about seat
-- floors, so it is corrected here rather than left for somebody to trust. It changes
-- no behaviour: the code has been right since 0117.
comment on column public.organisation_seat_change_request.target_photographer_seats is
    'How many photographer seats the Organisation wants to hold in total. Floored at the seats OUT OF THE POOL -- assigned OR held for somebody who has been invited (0117) -- because a seat reserved for an invitee cannot be retired without quietly cancelling their invitation. This comment read "handed out" from 0115 until 0129; the code widened at 0117 and its error text has been correct throughout.';
comment on column public.organisation_seat_change_request.target_streaming_seats is
    'How many streaming seats the Organisation wants to hold in total. Floored at the seats OUT OF THE POOL, same as the photographer target (0117). Photographer and streaming are counted and floored independently.';
