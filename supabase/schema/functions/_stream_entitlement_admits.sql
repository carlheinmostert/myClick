-- public._stream_entitlement_admits
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0044_stream_publish_and_delivery_gate.sql.
-- True-latest definition taken from 0044_stream_publish_and_delivery_gate.sql.

-- ---------------------------------------------------------------------
-- 2. _stream_entitlement_admits  (internal helper — clause 2 logic)
--    Returns true when the caller may receive:
--      a PAID photographer seat (ADR-0042: R99 includes the R49 streaming
--      product), the SIGNUP TRIAL while its window is open (a free_personal
--      licence younger than _signup_trial_window), an active own/family-shared
--      subscription, or an in-window trial on stream_entitlement.
--    Denies a lapsed account, an EXPIRED trial with no subscription, and an
--    account whose signup window has closed with nothing paid.
--    THERE IS NO LATENT-TRIAL ARM any more — see the long note in the body for
--    what it was, why it went, and what now covers the case it covered.
--    Server-only (no EXECUTE grant) — used by the gate RPCs.
-- ---------------------------------------------------------------------
create or replace function public._stream_entitlement_admits(p_account_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    -- ADR-0042: a PAID photographer seat (R99/month) INCLUDES the streaming
    -- product (R49/month) by definition. Before this, the two were wholly
    -- independent -- this gate read stream_entitlement and never looked at a
    -- licence at all -- so somebody paying R99 could not receive the photos they
    -- published, while the schema separately guarded the other direction so that
    -- "R49 buys R99" could not happen. That asymmetry was a pricing inversion,
    -- not a design.
    --
    -- kind = 'paid' IS LOAD-BEARING. create_account auto-issues every account a
    -- free_personal photographer licence, one per account, so matching on
    -- product alone would grant free streaming to every account that has ever
    -- existed and delete the R49 product outright.
    --
    -- product = 'photographer' is equally load-bearing in the other direction: a
    -- paid STREAMING seat must NOT admit by itself. sponsor_stream_seat writes
    -- the recipient's entitlement when it assigns one, and that entitlement is
    -- the thing that admits -- a second route here would bypass the
    -- pre-sponsorship snapshot D2 restores from.
    exists (
      select 1
        from public.licence l
       where l.assignee_id = p_account_id
         and l.product = 'photographer'
         and l.kind = 'paid'
    )
    -- THE SIGNUP TRIAL, same clock as capture. The free licence issued at signup
    -- is a time-limited photographer licence, and a photographer licence carries
    -- streaming -- so while the window is open the account receives, and when it
    -- closes both halves stop together. _licence_applies_to_click reads the same
    -- window, which is the point: one expiry date in the product, not two that
    -- can disagree.
    or exists (
      select 1
        from public.licence l
       where l.owner_id = p_account_id
         and l.kind = 'free_personal'
         and l.created_at + public._signup_trial_window() > now()
    )
    -- THE LATENT-TRIAL ARMS ARE GONE, deliberately. They used to admit an account
    -- with no stream_entitlement row at all, and an account sitting at
    -- status='none' with trial_started_at null, on the reasoning that such a
    -- person had not started their streaming trial yet -- the row was written
    -- lazily by fetch_stream_blob_ciphertext on FIRST RECEIVE, not by
    -- create_account. That WRITE is gone too: removing these arms without
    -- removing the bootstrap left the loophole open, because an account still
    -- inside its signup window that received one photo was handed a fresh 30-day
    -- streaming trial on the way past, and free receive ran to roughly day 59.
    --
    -- That was a second trial clock, starting at first use rather than at signup,
    -- and under ADR-0042's signup trial it is a loophole: an account whose signup
    -- window closed 40 days ago but which had never received a photo would be
    -- admitted here and start a fresh 30 days.
    --
    -- The free-licence arm above REPLACES them and covers the same case better,
    -- because create_account issues that licence to every account at signup --
    -- so "new account, has not used it yet" is now answered by when they joined
    -- rather than by whether they have got round to it.
    --
    -- CONSEQUENCE FOR D2. _release_sponsored_receive restores a parent to their
    -- pre-sponsorship snapshot, and for a parent who never had anything that
    -- snapshot is ('none', null). That still restores exactly as before; what
    -- changed is what the state MEANS. Inside the signup window they are admitted
    -- by the licence arm; outside it they are not, which is correct -- their
    -- trial is over and nobody is paying.
    or coalesce((
      select
        e.status = 'active'                                    -- own_subscription / family_shared
        or (e.status = 'trial'
              and e.trial_expires_at is not null
              and e.trial_expires_at > now())                  -- in-window trial
      from public.stream_entitlement e
      where e.account_id = p_account_id
    ), false);
$$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._stream_entitlement_admits(uuid) from public, anon, authenticated;
