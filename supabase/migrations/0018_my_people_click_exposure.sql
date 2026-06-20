-- 0018_my_people_click_exposure.sql
--
-- Implements docs/data-model.md §7.5 read foundation for the Clicks UX pass: a
-- single guardian-scoped read that maps the caller's OWN people to the REAL
-- (non-family) Clicks they're opted into, with the opt-in state and whether the
-- caller administers each Click. Two product surfaces consume it:
--
--   * Item 4 — person cards on the Family screen: per person, a pill per real
--     Click they're opted into (in / pending) + an admin marker on Clicks the
--     caller administers; a calm "Only in My Family" / "Not shared" otherwise.
--   * Item 5 — Click rows on the Clicks list: per real Click, the caller's own
--     people opted into it (names + in / pending); "No one of yours here yet"
--     otherwise.
--
-- Both views slice the SAME flat rows differently (group by person vs by Click),
-- so one read serves both — no duplicate round-trips.
--
-- Conventions (§7.1): SECURITY DEFINER, empty search_path, schema-qualified,
-- EXECUTE granted to authenticated only (revoked from public + anon). The read
-- is gated by guardianship — it returns ONLY rows for people the caller guards
-- (is_guardian semantics inlined into the join), so it never leaks another
-- account's children or another Click's roster. Family-category Clicks are
-- excluded server-side: the family Click is implicit plumbing, never a shared
-- exposure (a child is always in their own family Click — surfacing it as a
-- "shared" pill would be noise and is filtered here, not just in the client).
--
-- Additive + idempotent: create or replace only, so re-applying over objects
-- built piecemeal on the staging branch is a no-op. No new tables, no RLS
-- changes — a pure read over optin / membership / person / click / guardianship.

-- ---------------------------------------------------------------------------
-- list_my_people_click_exposure()
--   For the caller's guarded people, one row per (person, NON-family Click the
--   person is opted into with a live opt-in state), carrying:
--     * person_id / person_name — the caller's guarded person
--     * click_id / click_name / click_category — the REAL Click
--     * optin_state — 'pending' or 'approved' (the two live exposure states;
--       'rejected' / 'opted_out' are NOT exposures, so they're excluded)
--     * i_admin — whether the CALLER administers this Click (drives the admin
--       marker on the pill)
--
--   Guardianship-gated: only people with a guardianship row for auth.uid() are
--   returned (the caller's own people), so the read never leaks others' children.
--   A person the caller guards who is in no real Click simply has no rows — the
--   client renders the calm "Only in My Family" state for them (it already holds
--   the full roster locally, so absence here = "not shared anywhere real").
-- ---------------------------------------------------------------------------
create or replace function public.list_my_people_click_exposure()
returns table (
    person_id      uuid,
    person_name    text,
    click_id       uuid,
    click_name     text,
    click_category public.click_category,
    optin_state    public.optin_state,
    i_admin        boolean
)
language sql
stable
security definer
set search_path = ''
as $$
    select p.id                as person_id,
           p.display_name      as person_name,
           c.id                as click_id,
           c.name              as click_name,
           c.category          as click_category,
           o.state             as optin_state,
           -- Does the CALLER administer this Click? An active admin membership of
           -- their own. Drives the admin marker on the exposure pill.
           exists (
               select 1
                 from public.membership m
                where m.click_id = c.id
                  and m.account_id = auth.uid()
                  and m.is_admin
                  and m.state = 'active'
           )                   as i_admin
      from public.guardianship g
      join public.person p on p.id = g.person_id
      join public.optin  o on o.person_id = p.id
      join public.click  c on c.id = o.click_id
     where g.account_id = auth.uid()        -- the caller's OWN people only (is_guardian inlined)
       and o.state in ('pending', 'approved')  -- live exposures only (not rejected / opted_out)
       and c.category <> 'family'           -- the family Click is implicit plumbing, never a shared pill
       and c.archived_at is null
     order by p.display_name, c.created_at;
$$;

comment on function public.list_my_people_click_exposure() is
    'data-model.md §7.5 — maps the caller''s guarded people to the REAL (non-family) Clicks they''re opted into (state pending/approved), with the caller''s admin role per Click. Guardianship-gated; family Clicks excluded. Drives the person-card and Click-row exposure pills (Clicks UX pass items 4/5).';

revoke execute on function public.list_my_people_click_exposure() from public, anon;
grant  execute on function public.list_my_people_click_exposure() to authenticated;
