-- 0095_correct_admitted_at_join_window_self_references.sql
--
-- COMMENT-ONLY correction. Fixes stale self-references in migration 0086
-- (0086_membership_admitted_at_join_window.sql). That migration was drafted at ordinal
-- 0083 and renumbered to 0086 without updating four of its own self-references, all of
-- which still say "migration 0083". This migration corrects the TWO that are PERSISTED
-- as live database object comments; it changes NO schema, NO function body, NO data.
-- ADR-0038 already carries a dated note naming the correct ordinal (0086).
--
-- THE FOUR STALE REFERENCES IN 0086, AND WHICH ARE PERSISTED:
--   1. PERSISTED   — comment on column public.membership.admitted_at (0086 line 119).
--                    Says "migration 0083" TWICE; both corrected to 0086 below.
--   2. PERSISTED   — comment on function public.admit_member(uuid, uuid) (0086 line 166).
--                    Says "migration 0083" once; corrected to 0086 below.
--   3. NOT PERSISTED — clause-6 in-file `--` comment (0086 line 228).
--   4. NOT PERSISTED — clause-6 in-file `--` comment (0086 line 233).
--
-- References 3 and 4 are plain SQL `--` comments inside the applied 0086 file. They live
-- only in that file's text, never in the database. Rewriting an already-applied migration
-- file's history is a ledger call we deliberately DO NOT make here: the applied 0086 file
-- is left byte-for-byte as it shipped. This header is the durable record that its clause-6
-- in-file comments read "0083" where the migration is in fact ordinal 0086.
--
-- Conventions: additive + idempotent. `comment on ...` is inherently idempotent (it replaces
-- the object's comment wholesale), so re-running this migration is a no-op. No grants, no DDL.

-- ===========================================================================
-- 1. membership.admitted_at column comment — corrected 0083 -> 0086 (two occurrences).
-- ===========================================================================

comment on column public.membership.admitted_at is
    'When this account''s CURRENT admission to this Click began. Stamped by admit_member on EVERY pending->active transition (migration 0086) and defaulted to now() on insert. Deliberately NOT membership.created_at: created_at is the first-ever join and survives a leave/rejoin, so a rejoining member would inherit their original back catalogue. Clause 6 of the delivery gate compares stream_blob.uploaded_at against this value. Rows that predate migration 0086 were backfilled to the earliest possible moment for their Click so that no existing member lost any access on the day the rule landed.';

-- ===========================================================================
-- 2. admit_member function comment — corrected 0083 -> 0086 (one occurrence).
-- ===========================================================================

comment on function public.admit_member(uuid, uuid) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 / ADR-0025 / ADR-0038 — admits a pending member (state pending->active; is_admin-gated; idempotent no-op for a non-pending member). Grants MEMBERSHIP ONLY: can_capture is NOT set. Stamps membership.admitted_at = now() on the pending->active edge (migration 0086), which opens the member''s Stream join window: they receive photos published at or after this instant and no earlier ones. A leave-and-rejoin re-stamps, so a returning member does not recover their original back catalogue. On admission, enqueues content-light member-request-approved APNs to the requester. The group-key distribution is the admin device''s job; this RPC only flips state.';
