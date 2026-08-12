-- public._flow_pool_for_publisher
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_pool_for_publisher(account) -> organisation id, or NULL
--
-- WHOSE PREPAID PACK FUNDS THIS PUBLISHER'S OVERFLOW? An organisation-owned
-- PHOTOGRAPHER seat assigned to them means the organisation's pack does; anything
-- else (no seat, a personal seat, a streaming-only seat) means nothing does.
-- A streaming seat is a RECEIVE licence and never attaches an organisation.
--
-- BODY AND SIGNATURE UNCHANGED BY ADR-0055 §2.3's 2026-08-09 AMENDMENT — only what
-- the answer is USED FOR changed, and the comment is what tracks it. It used to
-- redirect the entire write onto an organisation-pooled row. It now does two
-- narrower things: it is stamped onto flow_usage_period.organisation_id as the
-- durable record of who funds the overflow, and it names the pack the reconcile
-- draws down. THE PUBLISHER'S OWN 200 GB IS ALWAYS THEIR OWN and no colleague can
-- spend it; the organisation pools only the pack.
--
-- THE OLDEST-SEAT TIE-BREAK IS NOW UNREACHABLE, AND IS KEPT ANYWAY. `order by
-- l.created_at limit 1` used to settle the case where somebody held photographer
-- seats from more than one organisation — deterministic, and booked in ADR-0055 as an
-- accepted ambiguity. Since the 2026-08-09 founder decision (docs/data-model.md §7.8)
-- an account can hold at most one ASSIGNED PAID photographer seat, enforced by 0119's
-- partial unique index — and every row this query can select is such a seat, because
-- an organisation seat is minted kind = 'paid' and licence_exactly_one_owner means a
-- free_personal licence carries no organisation_id and so fails the predicate above.
-- So the ordering now decides nothing. It stays because a `limit 1` with no `order by` returns
-- whatever the plan happens to hand back, which would become a live defect the moment
-- the invariant were narrowed or dropped.
--
-- WHAT THIS FUNCTION IS AND IS NOT USED FOR SINCE 2026-08-09. _flow_debit calls it to
-- stamp a NEW period row and nothing else: on a period that already exists the
-- attribution is read back off the row, never recomputed from here (ADR-0055 §2.3 as
-- amended). So a revocation changes what this returns and deliberately does not
-- change what that period is attributed to.
-- Internal: no client EXECUTE.
-- ---------------------------------------------------------------------------
create or replace function public._flow_pool_for_publisher(p_account uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select l.organisation_id
      from public.licence l
     where l.assignee_id = p_account
       and l.organisation_id is not null
       and l.product = 'photographer'
     order by l.created_at
     limit 1;
$$;

comment on function public._flow_pool_for_publisher(uuid) is
    'ADR-0055 §2.3 (amended 2026-08-09) — resolves whose prepaid Flow pack funds this publisher''s OVERFLOW: their organisation when they hold an organisation photographer seat, otherwise NULL. Their own 200 GB is always their own and is never pooled. Body unchanged by the amendment; only what the answer is used for changed.';

revoke all on function public._flow_pool_for_publisher(uuid) from public, anon, authenticated;
