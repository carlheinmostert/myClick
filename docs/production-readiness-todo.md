# Production readiness — what must happen before the first production deploy

Everything on this list is **owed before myClick ships to the production TestFlight or the
App Store**. None of it blocks the dev/staging loop, which is why each item is easy to forget
until it bites at the worst possible moment.

Production Supabase is `wmfunnzchykqkkeuqmev` and is **HOLD** — nothing on this list should be
actioned against it casually. Staging is `gjwsgizrruxhviuffhqj`.

The mechanics of the release itself live in the `myclick-ci` skill (Mode 2). This document is
the checklist of things that are *not yet true* and must become true first.

## Table of contents

1. [Push notifications will fail on production](#1-push-notifications-will-fail-on-production)
2. [Prod extension App IDs are missing App Groups](#2-prod-extension-app-ids-are-missing-app-groups)
3. [The prod signing peel has never been ported](#3-the-prod-signing-peel-has-never-been-ported)
4. [A push to main arms a production deploy](#4-a-push-to-main-arms-a-production-deploy)
5. [The R2 byte-plane cutover set on prod](#5-the-r2-byte-plane-cutover-set-on-prod)
6. [Database migrations on prod](#6-database-migrations-on-prod)
7. [The privacy gate](#7-the-privacy-gate)
8. [The myClick Organisation does not exist on production](#8-the-myclick-organisation-does-not-exist-on-production)
9. [Production has no APP_FUNCTIONS_BASE_URL Vault secret](#9-production-has-no-app_functions_base_url-vault-secret)

---

## 1. Push notifications will fail on production

**Status: unverified, high confidence it will bite.**

On staging, every production-environment APNs send failed — 14 out of 14 across the whole
history — because the APNs auth key in use was scoped **Sandbox only**. Apple lets a key be
restricted that way, and a Sandbox-scoped key can never reach `api.push.apple.com`. It was
fixed on 2026-07-25 by revoking the Non-Prod key and recreating it as **Sandbox & Production**.

Production has its own separate **Prod** APNs key, which has **never been exercised**. If it is
also Sandbox-scoped, production push will fail exactly the same way, and the first real users
will simply never receive notifications.

**To do:**

- In the Apple Developer portal → Keys, open the Prod APNs key and confirm its environment is
  **not** Sandbox-only. If it is, revoke and recreate it covering both environments. (Apple caps
  the account at 2 APNs keys.)
- Confirm the prod Supabase project's edge-function secrets `APNS_KEY_ID`, `APNS_TEAM_ID` and
  `APNS_PRIVATE_KEY_P8` all belong to that same key. A `KEY_ID` that does not match the `.p8`
  produces `403 InvalidProviderToken` — which is how this was mis-diagnosed for an hour.
- Verify before shipping, not after, using the local JWT probe: mint a provider token and POST a
  deliberately invalid device token to both APNs hosts. `BadDeviceToken` on both means the key,
  Key ID and Team ID are all correct and the key is unrestricted.

Full detail of the failure modes and how to read each APNs error is in the memory note
`gotcha_apns_env_and_key_scope`.

## 2. Prod extension App IDs are missing App Groups

**Status: known outstanding.**

The two **production** extension App IDs —
`camera.myclick.ios.NotificationService` and `camera.myclick.ios.StreamLiveActivity` — still
need **App Groups = `group.camera.myclick.ios`** enabled in the Apple Developer portal.

The equivalent **dev** App IDs were done on 2026-07-25, which is why the dev TestFlight promotion
works. Production was deliberately left alone.

## 3. The prod signing peel has never been ported

**Status: known outstanding — expect the first prod archive to fail.**

The dev-flavour deploy took six layers of signing, versioning and icon fixes to get working
(manual signing style, the CI cert SHA-1 pin, `DEVELOPMENT_TEAM`, the `ReleaseDev` config, the
`BuildNumber.xcconfig` wiring, dev-icon-for-config). The production `Release` configuration has
**none** of them and is still on automatic signing.

So the first production CI archive will fail the same peel the dev flavour already cleared.
Either port those fixes to the prod `Release` config, or keep shipping production from a laptop
with `fastlane beta` (which is hard-gated to `main`) until it is done.

## 4. A push to main arms a production deploy

**Status: landmine — read before the first staging to main promotion.**

`ios-deploy.yml` currently lives only on `staging`. The moment it lands on `main`, a
**push-to-`main` production deploy is armed**. Combined with item 3, that means the first
staging to main merge would trigger a production archive that fails on signing.

Before or as part of the first promotion: either port the fixes, or guard/disable the main-push
trigger until production is genuinely ready.

## 5. The R2 byte-plane cutover set on prod

**Status: done on staging, owed on prod.**

Staging completed the ADR-0041 move of the ciphertext byte plane from Supabase Storage to
Cloudflare R2. Verified on staging on 2026-07-25: R2 signing live, the shred drain running once a
minute, the delete queue fully drained, the old `stream-blobs` bucket empty.

Production still needs the matching set at cutover — the `stream-blob-url` R2-signing version,
`stream-blob-shred`, the `send-stream-notifications` redeploy (SB4 — otherwise notification
thumbnails point at the retired bucket and 404), the `STREAM_SHRED_SECRET`, and migration
`0075_shred_reroute_to_r2.sql`.

Order matters: applying `0075` before the byte plane actually moves stops the old bytes being
deleted — a retention leak. Its file header carries the same warning.

## 6. Database migrations on prod

**Status: prod is HOLD.**

Staging is well ahead of production. Every migration must be applied to production at release
time, in order, additive and idempotent. Nothing should be applied to production ad hoc.

## 7. The privacy gate

**Status: process, not a task.**

`staging` to `main` is **the** review point for anything touching crypto, biometrics, or the
capture and data-flow contract. It is where a human reviews the sensitive diff before it can
reach production. Do not merge staging to main on autopilot.

## 8. The myClick Organisation does not exist on production

**Status: done on staging, owed on prod. Deliberately deferred by Carl on 2026-08-04 — this is
not a concern until production is a concern.**

**Create the myClick Organisation on production and register the team's test accounts on it.**
Today this exists on staging only.

Why it will bite the moment the licensing chain promotes. Production currently holds three
accounts, and all three signed up long enough ago that their `free_personal` licences are
already outside the 30-day signup window ([ADR-0042](adr/0042-flow-pricing-photographer-metered.md)).
Production also has **no `_signup_trial_window` function and no streaming tables at all**. So the
day this chain reaches production, those accounts land **already expired and unable to send** —
not because anything is broken, but because the gate will be working exactly as designed against
rows that predate it.

The fix is the same one staging already uses: an **Organisation holding photographer seats,
assigned to each development account**. An organisation-owned seat is a paid photographer seat,
so it admits both capture and receive, and it does not depend on anybody's signup clock.

**To do, at or before the first production promotion of the licensing chain:**

- Create the myClick Organisation on production, mirroring staging's shape.
- Buy/mint photographer seats on it and assign one to each team test account.
- Verify a test account can both publish and receive on production before handing builds out.

Note the general hazard this is a specific instance of. The broad version is handled: migration
`0111_signup_trial_reset_for_existing_accounts.sql` moves every pre-cutover `free_personal` licence
forward to 2026-09-01, so the existing user population is not expired by a clock that did not exist
when they signed up (ADR-0042 §4). It is replayable — a second run matches nothing — so applying it
to production in order is safe. That does soften this item without closing it. When the chain promotes,
`0111` comes with it and gives the three production accounts a fresh 30-day window from
2026-09-01, so they will not be dead on arrival. But a trial expires again thirty days later,
and a development account that has to keep working is exactly the case a trial is the wrong
instrument for. The organisation seat is the durable answer; `0111` just buys the month.
Item 6's rule applies — every migration in order, additive and idempotent, nothing ad hoc.

## 9. Production has no APP_FUNCTIONS_BASE_URL Vault secret

**Status: done on staging, owed on prod. Not a live fault — a trap laid for the first apply.**

**Create the `APP_FUNCTIONS_BASE_URL` Vault secret on production, before or with the apply that
first creates the cron dispatchers there.** Today it exists on staging only.

Four cron dispatcher functions call `net.http_post` against the edge functions —
`private.dispatch_account_notices_from_cron`, `private.dispatch_approval_notifications_from_cron`,
`private.dispatch_stream_notifications_from_cron` and
`private.drain_stream_blob_r2_deletions_from_cron`. Until 2026-08-08 all four carried a hard-coded
literal `https://gjwsgizrruxhviuffhqj.supabase.co` — the **staging** project. Canonical function
files are applied verbatim to whichever database they are pointed at
([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)), so applying those four to
production as they stood would give production's cron four jobs that post to **staging's** edge
functions. No error would surface anywhere. `net._http_response` would record perfectly healthy
replies, and the only symptom would be notices that silently never arrive.

The fix — merged to `integ/post-2217-wave` on 2026-08-08 as PR #1113 — replaces the literal with a
lookup through a new shared helper, `private.edge_function_url(...)`, which reads a Vault secret
named `APP_FUNCTIONS_BASE_URL`. Vault was chosen over any repo constant precisely because **Vault is
per database**: no file in the repository, not a default and not a fallback, can carry one project's
ref into another, because the value is not in the repository at all. Missing, blank and
non-`https://` values each raise by name, and there is deliberately no default — a silent fallback
would restore the exact bug being fixed while looking like it was on purpose. The secret holds the
**origin only**, `https://<project-ref>.supabase.co`; the `/functions/v1` path segment is a Supabase
constant rather than a per-project fact, so it stays in reviewable source where a typo shows up in a
diff.

Staging's secret was created on 2026-08-08 and verified — correct project, https, no stray path.
Production's has not been, and only Carl can create it.

Two things make the ordering matter.

**The secret must exist before or with the apply, not after.** Four of staging's five cron jobs run
every minute; the fifth, the TTL shred, runs every five and does not go through a dispatcher. The
same shape on production means a canonical apply without the secret leaves four jobs raising on
every tick. That is the fix working exactly as designed, but it is noisy and at a glance it reads
as an outage.

**This is cheap insurance rather than a live repair.** Production today has **no `private` schema,
no `pg_cron` extension and no dispatcher functions at all** — checked 2026-08-09. Nothing there is
posting anywhere, correctly or otherwise; production is simply far enough behind that this bug never
had the chance to land. So the value is prophylactic: the first apply that creates these functions
on production should find the secret already in place, rather than importing staging's project ref
or a minute-by-minute raise along with them. `supabase_vault` **is** already installed on
production, so the secret can be created today, well ahead of that apply, and creating it changes no
schema and breaks nothing while production sits on HOLD.

**To do:**

- Create the secret on production (`wmfunnzchykqkkeuqmev`). The SQL is the least ambiguous route:

  ```sql
  select vault.create_secret(
    'https://wmfunnzchykqkkeuqmev.supabase.co',
    'APP_FUNCTIONS_BASE_URL',
    'Origin of this project''s edge functions. Read by private.edge_function_url so the cron dispatchers resolve their target at runtime instead of carrying a baked-in project ref.'
  );
  ```

- Verify it, because pasting staging's origin into production is the same bug relocated:

  ```sql
  select name, decrypted_secret = 'https://wmfunnzchykqkkeuqmev.supabase.co' as is_this_project
    from vault.decrypted_secrets where name = 'APP_FUNCTIONS_BASE_URL';
  ```

- Apply `private.edge_function_url` and the four corrected dispatcher files as part of the normal
  ordered apply — item 6's rule, never ad hoc, and never before the secret exists.
