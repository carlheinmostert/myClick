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
