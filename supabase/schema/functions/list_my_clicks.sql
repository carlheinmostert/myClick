-- public.list_my_clicks
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 5 time(s) across 0016_clicks_read_and_durable_invite.sql, 0023_pii_click_name_ciphertext.sql, 0024_click_name_no_plaintext_to_nonmembers.sql, 0052_streaming_click_settings.sql, 0059_list_my_clicks_recognised_counts.sql.
-- True-latest definition taken from 0059_list_my_clicks_recognised_counts.sql.
--
-- RETURN-TYPE CHANGE, migration 0134: name_server_visible + name_server_visible_is_set. The old
-- shape is dropped there, because CREATE OR REPLACE cannot change a return type.
--
-- THIS IS THE ONLY READ THAT GAINS THE SERVER-VISIBLE NAME, and that is deliberate. It is
-- MEMBER-SCOPED (m.account_id = auth.uid()) — the same scoping that made migration 0024's
-- name_plaintext_for_backfill safe to add. peek_invite and list_my_people_click_exposure, the two
-- NON-member-reachable reads whose plaintext leak 0024 closed, are NOT touched by migration 0134:
-- they still emit the derived 'Click <id-stub>'. Whether a stranger holding an invite link should
-- see a published Click name is a real product question and one of the open portal questions; it is
-- not answered by accident here.
--
-- name_plaintext_for_backfill IS UNCHANGED, DELIBERATELY AND TO THE BYTE. It is 0024's MEMBER-ONLY
-- re-seal handle for a legacy Click, it sources from click.name, and it has nothing to do with the
-- new field. Teaching it to prefer the readable name would make it a reader of the new field that
-- falls back to click.name — which is the one shape ADR-0063 §3.5 rules out, because click.name still
-- holds real names belonging to Clicks whose members were never part of this decision.

create or replace function public.list_my_clicks()
returns table (
    click_id                    uuid,
    name_ciphertext             text,     -- base64 of the sealed Click name, or NULL for an unconverted legacy Click
    name_needs_backfill         boolean,  -- derived: no ciphertext yet
    name_plaintext_for_backfill text,     -- MEMBER-ONLY: the legacy plaintext name to re-seal, or NULL once sealed
    name_server_visible         text,     -- (0134) the name in readable form, VERBATIM: NULL means this Click has no server-visible name; '' would mean the name IS the empty string. Never coalesced. Where this is set it IS the Click's name (ADR-0063 §3.6 precedence).
    name_server_visible_is_set  boolean,  -- (0134) derived: name_server_visible is not null. The explicit form of the distinction above, so no client has to infer intent from an absent string.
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
           -- (0134) VERBATIM, null-preserving. Nothing here may coalesce these two columns into one
           -- "display name": "this Click has no server-visible name" and "this Click's server-visible
           -- name is the empty string" are different facts, and the caller decides what to do about
           -- each. Nor may anything resolve this from c.name — see the header. Pinned by
           -- supabase/tests/0134_click_server_visible_name.test.sql, case D.
           c.name_server_visible                 as name_server_visible,
           (c.name_server_visible is not null)   as name_server_visible_is_set,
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
    'data-model.md §7.4/§7.5 / PROTOCOL.md §11 — the caller''s Clicks for the browse list (member-scoped). The Click name is BASE64 CIPHERTEXT (sealed under the group key, migration 0023; decrypted client-side by a member) with a name_needs_backfill flag; for a legacy Click that needs backfill, name_plaintext_for_backfill carries the legacy plaintext (MEMBER-ONLY) for the client to re-seal and call update_click. Migration 0134 (ADR-0063 §3.6) also returns name_server_visible VERBATIM — the Click''s name in readable form, which where set IS the Click''s name by precedence; NULL means this Click has no server-visible name and is NEVER coalesced with the empty string, and is never resolved from click.name — plus name_server_visible_is_set, the explicit form of that distinction. member_count is a count only. Migration 0052 also returns streaming_enabled + stream_ttl_days (the Click''s streaming posture). Migration 0059 (ADR-0027 #2) also returns two server-blind integer counts of the recognition roster: recognised_total (M — DISTINCT approved opt-in persons, is_member-gated, NULL for a non-member) and my_recognised (N — the DISTINCT approved persons the caller guards via auth.uid()), so the My Clicks card renders "N of M" with no second read and no decrypt.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon (0024 / 0028 / 0052 style).
-- ===========================================================================
revoke execute on function public.list_my_clicks() from public, anon;
grant  execute on function public.list_my_clicks()  to authenticated;
