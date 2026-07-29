-- 0110_account_notice_drain_cron.sql
--
-- Schedule the owed-notice email drain. THIS FILE SCHEDULES A JOB AND NOTHING ELSE.
--
-- 0108 created public.account_notice_delivery and the enqueue helper that writes to it, and said
-- in its own header that the claim/mark RPCs and the edge function were deliberately out of its
-- scope. Those now exist, and under ADR-0050 they live as canonical files that are edited in
-- place, not as bodies pasted into a migration:
--
--   supabase/schema/functions/claim_account_notice_deliveries.sql
--   supabase/schema/functions/mark_account_notice_delivery.sql
--   supabase/schema/functions/private.dispatch_account_notices_from_cron.sql
--
-- So the only thing left that a migration legitimately owns is the pg_cron schedule, which is
-- neither a function body nor something the canonical set can express.
--
-- ORDERING. cron.schedule stores its command as TEXT and does not resolve it at schedule time, so
-- this migration does not depend on private.dispatch_account_notices_from_cron() existing yet.
-- That matters: both CI and deploy apply the migration chain first and the canonical function set
-- second (see .github/workflows/supabase-sql-tests.yml). The job's first tick after the canonical
-- apply is the first time the function is needed, and by then it is there.
--
-- pg_cron itself is created by 0050, which sorts before this file in the same replay chain. It is
-- deliberately NOT re-created here: this migration owns one thing.
--
-- CADENCE. Every minute, matching the two existing dispatch drains
-- (send-approval-notifications and drain-stream-blob-r2-deletions). An owed notice is a parent
-- being told their child's streaming licence has ended; a minute is the right order of latency,
-- and the drain is a no-op query when the outbox is empty.
--
-- IDEMPOTENCE. Unschedule-then-schedule by job name, the 0050 idiom -- NOT the bare
-- `select cron.schedule(...)` of 0075. A bare schedule on a database that already carries the job
-- raises on the jobname unique constraint, which makes the whole migration non-replayable.

-- ---------------------------------------------------------------------------
-- ADR-0056 reconciliation, and why it is HERE rather than in 0108.
--
-- 0108's prose said the notice must tell the parent "who did it". ADR-0056 narrows that: the
-- notice names the ORGANISATION and never a person. Staff names are E2EE and
-- organisation_membership has no name column, so the acting administrator's EMAIL ADDRESS would
-- have been the only identifier the server could resolve, and Carl decided against showing a
-- parent that. The column stays -- it is still worth holding for audit, and for any future
-- surface that CAN legitimately resolve a name.
--
-- The prose halves of that correction are fixed in 0108 in place, because prose exists only in
-- git and there is nowhere else to fix it. This statement is different: a column comment is read
-- OUT OF THE LIVE DATABASE, and 0108 is already applied to staging and production, so editing it
-- there would fix git while leaving every real database carrying the superseded claim. 0110 is
-- the file that actually reaches those databases.
--
-- NOTE: 0108 never wrote a `comment on column` for actor_account_id at all -- only an inline
-- `--` comment in the DDL, which is invisible to \d+ and to anyone reading the database. So this
-- does not replace a stale comment; it writes the column's first one, already narrowed.
-- ---------------------------------------------------------------------------
comment on column public.account_notice_delivery.actor_account_id is
    'The account whose action caused this notice, held for AUDIT. ADR-0056: the notice itself names the ORGANISATION and NEVER this person — staff names are E2EE and organisation_membership has no name column, so the only server-resolvable identifier would have been this account''s email address, which is not shown to a parent. Kept for audit and for any future surface that can legitimately resolve a name.';

do $cron$
begin
  perform cron.unschedule(jobid)
  from cron.job
  where jobname = 'dispatch-account-notices-every-minute';

  perform cron.schedule(
    'dispatch-account-notices-every-minute',
    '* * * * *',
    $job$select private.dispatch_account_notices_from_cron();$job$
  );
end
$cron$;
