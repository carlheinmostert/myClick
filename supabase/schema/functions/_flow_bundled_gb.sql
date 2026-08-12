-- public._flow_bundled_gb
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_bundled_gb(account) -> gigabytes
--
-- THE DENOMINATOR, AND IT BELONGS TO A PERSON. 200 GB per applicable photographer
-- licence held by this account (ADR-0042 §2.2). It replaces
-- _organisation_flow_bundled_gb, whose answer — assigned seats x 200 as ONE
-- organisation allowance — is precisely the quantity ADR-0055 §2.3's 2026-08-09
-- amendment abolishes. An organisation seat changes WHO PAYS for the licence, not
-- WHOSE ALLOWANCE IT IS, so the count is taken from the account's side of the
-- relationship rather than the organisation's.
--
-- IT IS A PRECEDENCE LADDER, NOT A SUM, AND IT MIRRORS _licence_applies_to_click
-- EXACTLY. A PAID photographer licence — assigned to the account, or owned by it —
-- counts 200 GB each; if the account holds none, a free_personal signup-trial
-- photographer licence counts 200 GB while its window is open, and nothing once it
-- has closed. Those are the same two arms, in the same order, that the capture gate
-- already uses, so "which photographer licence applies to this account" has one
-- definition rather than two that can drift.
--
-- THE LADDER IS LOAD-BEARING AND A PLAIN SUM WOULD BE WRONG BY A FACTOR OF TWO.
-- create_account mints a free_personal photographer licence for EVERY account, once,
-- at signup. So every organisation photographer holds two photographer licences —
-- the organisation seat assigned to them and their own signup trial — and a version
-- of this function that simply counted rows returned 400 GB for all of them. That is
-- not a corner case: it is every school photographer in the product, each given
-- double the allowance ADR-0042 §2.2 grants, with the organisation's prepaid pack
-- consequently almost never drawn. A trial and a paid seat are an ON-RAMP AND ITS
-- DESTINATION, not two allowances — ADR-0042 §2.2 is explicit that when the trial
-- window closes "the free licence grants nothing and the account pays" — so the paid
-- arm supersedes the trial rather than adding to it.
--
-- TWO ASSIGNED PAID SEATS ARE NO LONGER POSSIBLE (founder decision 2026-08-09;
-- docs/data-model.md §7.8). This paragraph used to say two paid seats count twice
-- deliberately, on the reading that somebody seated by two organisations genuinely
-- has two bundles. That reading is what §7.8 reverses, and it names the measured
-- harm: `paid_seats × 200` silently doubled a person's allowance to 400 GB, and
-- staging already carried one such account. 0119's partial unique index on
-- (assignee_id, product) where kind = 'paid' means the ASSIGNED arm of the count
-- below can now contribute at most one seat.
--
-- THE OWNER ARM IS STILL A SUM, AND THAT IS UNCHANGED BY §7.8, which constrains what
-- an account can be ASSIGNED. An account that OWNS paid photographer licences while
-- they are still unassigned — a personal subscription's inventory before its seats
-- are handed out — counts each of them. That is pre-existing behaviour, not something
-- the invariant introduced or blesses, and the index deliberately does not fold
-- owner_id into its key: a subscription with five seats mints five rows under one
-- owner, so a key that did would refuse ordinary inventory.
--
-- Internal: no client EXECUTE. The console reaches this figure through
-- list_organisation_member_rows, which is admin-gated.
-- ---------------------------------------------------------------------------
create or replace function public._flow_bundled_gb(p_account uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select case
        when v.paid_seats > 0 then v.paid_seats * 200::numeric
        when exists (
            select 1 from public.licence l
             where l.kind     = 'free_personal'
               and l.product  = 'photographer'
               and l.owner_id = p_account
               and l.created_at + public._signup_trial_window() > now()
        ) then 200::numeric
        else 0::numeric
    end
    from (
        select count(*) as paid_seats
          from public.licence l
         where l.kind    = 'paid'
           and l.product = 'photographer'
           and (l.assignee_id = p_account
                or (l.owner_id = p_account and l.assignee_id is null))
    ) v;
$$;

comment on function public._flow_bundled_gb(uuid) is
    'ADR-0042 §2.2 / ADR-0055 §2.3 (amended 2026-08-09) — one account''s Flow bundle: 200 GB per PAID photographer seat they hold, or 200 GB for a free_personal signup trial while its window is open, or nothing. A PRECEDENCE LADDER mirroring _licence_applies_to_click, not a sum: every account is minted a free_personal photographer licence at signup, so a plain row count gave every organisation photographer 400 GB. The denominator the warnings, the grace window and the publishing pause are computed against, and it belongs to the PERSON: no colleague can spend it. Replaces _organisation_flow_bundled_gb, which returned one allowance for a whole organisation. Internal: granted to nobody.';

revoke all on function public._flow_bundled_gb(uuid) from public, anon, authenticated;
