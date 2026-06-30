-- 0059_list_my_clicks_recognised_counts.sql
--
-- CLICKS-HUB FACE COUNTS (ADR-0027 item #2) — fold two server-blind integer counts onto
-- list_my_clicks so the My Clicks hub card can show "N of M" — N of the people I recognise
-- in this Click, of M the Click recognises in total — WITHOUT a second read and WITHOUT
-- decrypting anything. Both are plain integer COUNTs over the opt-in table; no name, no
-- embedding, no ciphertext is touched, so the server stays blind (it counts rows it already
-- holds, exactly as member_count already does).
--
-- THE TWO COUNTS:
--   * recognised_total (M) — the COUNT of DISTINCT approved opt-in PERSONS in the Click (the
--     same population list_click_recognised_people / 0028 lists: state = 'approved', distinct
--     on person_id). is_member-GATED: only an active member may learn the size of the Click's
--     recognition roster, so for a row where the caller is NOT an active member (a pending
--     join) this is NULL — "M unavailable", and the card shows N only.
--   * my_recognised (N) — the COUNT of the caller's OWN approved opt-ins in the Click: distinct
--     approved persons the caller is a GUARDIAN of (guardianship, auth.uid()). Guardianship-gated
--     by construction (it counts only the caller's own people), so it is always safe to return —
--     even to a non-member guardian who opted a child into a Click they don't belong to.
--
-- APPROVED-ONLY + DISTINCT PERSON: both counts exclude pending / rejected / opted_out opt-ins
-- (state = 'approved' only) and count DISTINCT person_id, matching list_click_recognised_people
-- (0028) exactly so the card's M can never disagree with the recognised-people list's length.
--
-- The return type changes (adds the two columns), so this DROPs the prior version first (the
-- 0024 / 0052 drop+recreate idiom). EVERY existing column + the member-scoping/gate is preserved
-- VERBATIM from 0052; the two new counts are subqueries over the optin table on the same click row.
--
-- NUMBERING: next free after 0058_photographer_role_request_and_approve.sql (this branch's tail).
--
-- Conventions (0006 §7.1, mirrored from 0024 / 0028 / 0052): SECURITY DEFINER, pinned empty
-- search_path with schema-qualified identifiers, EXECUTE authenticated-only (revoked from public
-- + anon). Additive + idempotent (DROP IF EXISTS + CREATE OR REPLACE). No schema/enum change, no
-- table DML — a pure READ-shape extension.

-- ===========================================================================
-- list_my_clicks() — ALSO return recognised_total (M) + my_recognised (N)
-- ===========================================================================
drop function if exists public.list_my_clicks();

create or replace function public.list_my_clicks()
returns table (
    click_id                    uuid,
    name_ciphertext             text,     -- base64 of the sealed Click name, or NULL for an unconverted legacy Click
    name_needs_backfill         boolean,  -- derived: no ciphertext yet
    name_plaintext_for_backfill text,     -- MEMBER-ONLY: the legacy plaintext name to re-seal, or NULL once sealed
    category                    public.click_category,
    can_capture                 boolean,
    is_admin                    boolean,
    state                       public.membership_state,
    member_count                integer,
    streaming_enabled           boolean,  -- (0052) is this Click's photo streaming on?
    stream_ttl_days             integer,  -- (0052) days a streamed photo lives before it expires (7..90)
    recognised_total            integer,  -- (0059) M: DISTINCT approved opt-in persons in the Click; NULL when the caller is not an active member (is_member-gated)
    my_recognised               integer   -- (0059) N: DISTINCT approved opt-in persons in the Click the CALLER guards (guardianship, auth.uid())
)
language sql
stable
security definer
set search_path = ''
as $$
    select c.id                                  as click_id,
           encode(c.name_ciphertext, 'base64')   as name_ciphertext,
           (c.name_ciphertext is null)           as name_needs_backfill,
           -- MEMBER-ONLY backfill handle: the legacy plaintext name, returned ONLY for a Click that
           -- still needs backfill (no ciphertext). This RPC is member-scoped, so a non-member never
           -- reaches this column. NULL once the name is sealed, so a converted Click leaks nothing.
           case when c.name_ciphertext is null then c.name else null end
                                                 as name_plaintext_for_backfill,
           c.category                            as category,
           m.can_capture                         as can_capture,
           m.is_admin                            as is_admin,
           m.state                               as state,
           (select count(*)::integer
              from public.membership m2
             where m2.click_id = c.id
               and m2.state = 'active')           as member_count,
           c.streaming_enabled                   as streaming_enabled,
           c.stream_ttl_days                     as stream_ttl_days,
           -- M (recognised_total): the size of the Click's recognition roster — DISTINCT approved
           -- opt-in persons. is_member-GATED: only an active member learns it, so it is NULL for a
           -- pending (not-yet-admitted) membership ("M unavailable" — the card shows N only). The
           -- DISTINCT person_id + state = 'approved' filter matches list_click_recognised_people (0028)
           -- exactly, so M equals that list's length. Server-blind: a plain row count, no decrypt.
           case when public.is_member(c.id) then (
               select count(distinct o.person_id)::integer
                 from public.optin o
                where o.click_id = c.id
                  and o.state = 'approved'
           ) else null end                        as recognised_total,
           -- N (my_recognised): how many of those approved persons the CALLER guards. Counted only
           -- over the caller's own guardianships (auth.uid()), so it is guardianship-gated by
           -- construction and always safe to return — even to a non-member guardian who opted a child
           -- into a Click they don't belong to. DISTINCT person + approved, same as M.
           (select count(distinct o.person_id)::integer
              from public.optin o
              join public.guardianship g
                on g.person_id = o.person_id
               and g.account_id = auth.uid()
             where o.click_id = c.id
               and o.state = 'approved')           as my_recognised
      from public.membership m
      join public.click c on c.id = m.click_id
     where m.account_id = auth.uid()
       and m.state in ('active', 'pending')
       and c.archived_at is null
     order by c.created_at;
$$;

comment on function public.list_my_clicks() is
    'data-model.md §7.4/§7.5 / PROTOCOL.md §11 — the caller''s Clicks for the browse list (member-scoped). The Click name is BASE64 CIPHERTEXT (sealed under the group key, migration 0023; decrypted client-side by a member) with a name_needs_backfill flag; for a legacy Click that needs backfill, name_plaintext_for_backfill carries the legacy plaintext (MEMBER-ONLY) for the client to re-seal and call update_click. member_count is a count only. Migration 0052 also returns streaming_enabled + stream_ttl_days (the Click''s streaming posture). Migration 0059 (ADR-0027 #2) also returns two server-blind integer counts of the recognition roster: recognised_total (M — DISTINCT approved opt-in persons, is_member-gated, NULL for a non-member) and my_recognised (N — the DISTINCT approved persons the caller guards via auth.uid()), so the My Clicks card renders "N of M" with no second read and no decrypt.';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon (0024 / 0028 / 0052 style).
-- ===========================================================================
revoke execute on function public.list_my_clicks() from public, anon;
grant  execute on function public.list_my_clicks()  to authenticated;
