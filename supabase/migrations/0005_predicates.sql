-- 0005_predicates.sql
--
-- Implements docs/data-model.md §8.2 — the authorisation predicate vocabulary.
--
-- These are the small, explicit predicate functions that every RPC in families
-- 1-8 (migrations 0006-0011) calls before it acts. They are the in-body
-- authorisation layer described in §8: SECURITY DEFINER functions bypass RLS, so
-- the access-control model places one predicate check inside each RPC.
--
-- Caller identity (§8.4): inside an RPC, auth.uid() resolves to account_id. v1
-- auth is Supabase email magic link only; the account's primary key IS the auth
-- uid (create_account, migration 0006, mints account.id := auth.uid()). So every
-- predicate below resolves the caller as auth.uid() and compares against the
-- relevant ownership/membership row.
--
-- SECURITY NOTES (non-negotiable):
--   * Every function is SECURITY DEFINER (it must read rows the caller's role
--     cannot, because the tables are deny-all RLS) and pins an empty search_path
--     (set search_path = '') with every identifier schema-qualified. This closes
--     the search-path-injection class that the security advisor flags as
--     function_search_path_mutable.
--   * Marked STABLE: they read but never write, and are constant within a
--     statement. This lets the planner fold repeated calls.
--   * EXECUTE is granted to authenticated only; revoked from public and anon.
--     These are internal helpers — clients never call them directly, but a
--     SECURITY DEFINER caller runs as the definer role, so the grant set is
--     about who may invoke, and authenticated is the only legitimate invoker.
--
-- All predicates are NULL-safe: a NULL argument yields false, never an error,
-- because they are used as guards (no exception-driven control flow, §7.1).

-- ---------------------------------------------------------------------------
-- current_account_id() — the caller's account id (auth.uid()).
-- A thin, named indirection so the rest of the layer reads intent, not the raw
-- auth.uid() call, and so a future auth-binding change (2c) has one site.
-- ---------------------------------------------------------------------------
create or replace function public.current_account_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select auth.uid();
$$;

comment on function public.current_account_id() is
    'data-model.md §8.4 — the calling account id; auth.uid() resolves to account_id in v1.';

-- ---------------------------------------------------------------------------
-- is_self(account_id) — is the argument the caller's own account? (§8.2)
-- Gates account create / close / export.
-- ---------------------------------------------------------------------------
create or replace function public.is_self(p_account_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select p_account_id is not null and p_account_id = auth.uid();
$$;

comment on function public.is_self(uuid) is
    'data-model.md §8.2 — true when the argument is the caller''s own account.';

-- ---------------------------------------------------------------------------
-- is_guardian(person_id) — is the caller a guardian (primary OR co) of the
-- person? (§8.2) Gates enrol, re-enrol, store embedding, opt-in, handover.
-- ---------------------------------------------------------------------------
create or replace function public.is_guardian(p_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.guardianship g
        where g.person_id = p_person_id
          and g.account_id = auth.uid()
    );
$$;

comment on function public.is_guardian(uuid) is
    'data-model.md §8.2 — true when the caller is a primary or co guardian of the person.';

-- ---------------------------------------------------------------------------
-- is_member(click_id) — is the caller an active member of the Click? (§8.2)
-- Gates fetch roster ciphertext, fetch my group-key wraps.
-- "Member" for access purposes means a live membership (state = 'active'); a
-- 'pending' join has not yet been admitted, and 'left'/'removed' are gone.
-- ---------------------------------------------------------------------------
create or replace function public.is_member(p_click_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.membership m
        where m.click_id = p_click_id
          and m.account_id = auth.uid()
          and m.state = 'active'
    );
$$;

comment on function public.is_member(uuid) is
    'data-model.md §8.2 — true when the caller holds an active membership of the Click.';

-- ---------------------------------------------------------------------------
-- is_admin(click_id) — does the caller hold governance rights on the Click?
-- (§8.2) Gates invite, set admin, remove member, premises, approve/reject,
-- rotate and distribute keys. Admin implies an active membership with is_admin.
-- ---------------------------------------------------------------------------
create or replace function public.is_admin(p_click_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.membership m
        where m.click_id = p_click_id
          and m.account_id = auth.uid()
          and m.state = 'active'
          and m.is_admin
    );
$$;

comment on function public.is_admin(uuid) is
    'data-model.md §8.2 — true when the caller is an active admin member of the Click.';

-- ---------------------------------------------------------------------------
-- is_licence_owner(licence_id) — does the caller own the seat? (§8.2)
-- Owner gates assign / revoke / transfer.
-- ---------------------------------------------------------------------------
create or replace function public.is_licence_owner(p_licence_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.licence l
        where l.id = p_licence_id
          and l.owner_id = auth.uid()
    );
$$;

comment on function public.is_licence_owner(uuid) is
    'data-model.md §8.2 — true when the caller owns the licence seat.';

-- ---------------------------------------------------------------------------
-- is_assignee(licence_id) — is the caller the seat's assignee? (§8.2)
-- Assignee gates accept.
-- ---------------------------------------------------------------------------
create or replace function public.is_assignee(p_licence_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.licence l
        where l.id = p_licence_id
          and l.assignee_id = auth.uid()
    );
$$;

comment on function public.is_assignee(uuid) is
    'data-model.md §8.2 — true when the caller is the licence''s assignee.';

-- ---------------------------------------------------------------------------
-- EXECUTE grants: authenticated only; revoke public + anon.
-- ---------------------------------------------------------------------------
revoke execute on function public.current_account_id()      from public, anon;
revoke execute on function public.is_self(uuid)             from public, anon;
revoke execute on function public.is_guardian(uuid)         from public, anon;
revoke execute on function public.is_member(uuid)           from public, anon;
revoke execute on function public.is_admin(uuid)            from public, anon;
revoke execute on function public.is_licence_owner(uuid)    from public, anon;
revoke execute on function public.is_assignee(uuid)         from public, anon;

grant execute on function public.current_account_id()       to authenticated;
grant execute on function public.is_self(uuid)              to authenticated;
grant execute on function public.is_guardian(uuid)          to authenticated;
grant execute on function public.is_member(uuid)            to authenticated;
grant execute on function public.is_admin(uuid)             to authenticated;
grant execute on function public.is_licence_owner(uuid)     to authenticated;
grant execute on function public.is_assignee(uuid)          to authenticated;
