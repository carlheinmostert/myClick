# web/ — site assets for myClick

## Table of contents

1. [What is here](#1-what-is-here)
2. [apple-app-site-association (passkeys + applinks)](#2-apple-app-site-association-passkeys--applinks)
3. [Hosting requirements](#3-hosting-requirements)
4. [The TEAMID (filled)](#4-the-teamid-filled)
5. [join/ — the universal-link invite landing page](#5-join--the-universal-link-invite-landing-page)
6. [help/ — product Help shell + content pack](#6-help--product-help-shell--content-pack)

## 1. What is here

- `.well-known/apple-app-site-association` — the Apple App Site Association (AASA) file that
  (a) binds the myClick iOS app's passkeys to the relying-party domain `myclick.camera`
  (ADR-0017, passkey design spec §4) and (b) declares the universal-link routes for Click
  invites (the `applinks` block, see §2). Without this file served correctly, the OS refuses to
  create or use passkeys, and tapped `https://myclick.camera/join?code=…` invite links open the
  website instead of the app.
- `index.html` — **the marketing splash.** No longer a placeholder. Carries the signature blue
  (`#2F6BFF`) in a hero and in a second field lower down for the organisations pitch, with a
  monochrome body between them, per the treatment the founder chose from
  `docs/engineering/org-portal-mockup.html`. Follows the system light/dark preference with a
  switch to override. **Makes no external request of any kind** — the app icon is inlined as a
  data URI and the type is system fonts, because the front page of a privacy product should not
  be phoning a CDN. No framework and no build step. Links to `/help/` and `/join`.
- `join/index.html` — the universal-link invite landing page, served at the clean path `/join`
  (see §5). When the app is NOT installed, a tapped invite link lands here.
- `help/` — product Help UI + versioned content pack (ADR-0036). **Authored in `myclick-help`**,
  synced here for the `myclick-web` Vercel deploy. Do not edit atoms in this tree by hand.
- `vercel.json` — Vercel static-hosting config. Its one load-bearing job is forcing
  `Content-Type: application/json` on the extension-less AASA file (see §3).

Deploy target is Vercel project **`myclick-web`** (`https://myclick.camera`). This directory is the
deploy root.

## 2. apple-app-site-association (passkeys + applinks)

The file declares two sections, both keyed to the app identifiers `<TEAMID>.<bundle-id>`:

- `<TEAMID>.camera.myclick.ios` — the production / TestFlight app.
- `<TEAMID>.camera.myclick.ios.dev` — the Debug dev-device build (separate `.dev` bundle id),
  so passkeys and universal links also work on the dev build during development.

**`webcredentials`** lists the app ids allowed to use passkeys scoped to this domain (§4).

**`applinks`** declares the universal-link routes for Click invites. One `details` entry
covering both the prod and `.dev` app ids, with a single component matching the `/join` path
that carries a `code` query param:

```json
{ "/": "/join", "?": { "code": "?*" }, "comment": "Click invite links" }
```

This is what makes the OS hand a tapped `https://myclick.camera/join?code=…` invite link to the
app (when installed) instead of opening Safari. The matching iOS side is
`applinks:myclick.camera` in `ios/project.yml` (`com.apple.developer.associated-domains`), and
the app parses the link in `InviteLinks.context(from:)` (delivered via `onContinueUserActivity`).
When the app is NOT installed, the OS opens the link in the browser, landing on `join/` (§5).

It is JSON with **no file extension** (the filename is literally `apple-app-site-association`).

## 3. Hosting requirements

The file MUST be served at exactly:

```
https://myclick.camera/.well-known/apple-app-site-association
```

with all of the following, or the OS will silently refuse passkeys:

- `Content-Type: application/json`
- HTTP **200** with **no redirect** (a 301/302 to the file, or to https, breaks AASA — serve
  it directly at the path).
- Over **HTTPS** with a valid certificate.
- No authentication / no query string required.

The relying-party id `myclick.camera` is the **forever** RP id — it must never change, or every
issued passkey is invalidated (spec §4).

## 4. The TEAMID (filled)

`<TEAMID>` is the Apple Developer **Team ID** — the same value as `DEVELOPMENT_TEAM` in
`ios/project.yml`. **Filled 2026-06-27: `J9R837QRR6`** in both `webcredentials` entries. No
further action needed: the file is filled, deployed, and live. A request to
`https://myclick.camera/.well-known/apple-app-site-association` returns HTTP 200 with
`Content-Type: application/json` and no redirect, satisfying §3 (verified 2026-07-19).

Cross-check: the entitlement side is `webcredentials:myclick.camera` +
`applinks:myclick.camera` in `ios/project.yml` (`com.apple.developer.associated-domains`). The
bundle ids here must match `PRODUCT_BUNDLE_IDENTIFIER` (`camera.myclick.ios`) and its Debug
`.dev` variant (`camera.myclick.ios.dev`).

## 5a. org-invite/ — Organisation invitation landing page (A20)

`org-invite/index.html` is served at `/org-invite`. Email invitations link here (not
Click `/join`, not `console?invite=`). The page peeks the invitation (anon-granted),
offers a custom-scheme open for an installed app, Accept when a browser session
already exists, and a console link for existing passkey accounts. No one-tap sign-in
credential is emailed (register decision 4).

**There is deliberately NO install button here** (founder decision, 2026-08-14). It
pointed at a `PLACEHOLDER` TestFlight URL that had never worked, and the honest fix was
removal rather than a real link: there is no App Store listing yet, and a *public*
TestFlight link on a page reached from a forwardable email would let anyone who was
ever forwarded one install the closed beta. The page says myClick is in closed testing
and that whoever invited them will send an install link. `/join` still carries its own
`TESTFLIGHT_URL` placeholder (section 5) — same dead link, different page, and it was
left alone because this decision was scoped to the Organisation invitation path.

## 5. join/ — the universal-link invite landing page

`join/index.html` is served at the clean path `/join` (it is a directory index;
`vercel.json` keeps `cleanUrls:false` / `trailingSlash:false`, so the directory resolves at
`/join` with no `.html` and no trailing-slash redirect). It is the not-installed destination of
a Click-invite universal link: when the app IS installed, the OS intercepts the link and the
website never loads; when it is NOT, the OS opens this page.

What it does, entirely client-side (no server call, server-blind):

- Reads the invite's own params from the link — `code` (the opaque invite token), and the
  base64url-encoded `c` (Click name) / `i` (inviter name). It decodes `c`/`i` locally and
  previews "`<inviter>` invited you to join `<Click>` on myClick." These names live only in the
  link the inviter chose to send; nothing is fetched, so no plaintext name touches any server
  (same server-blind posture as the in-app preview). The preview text is set with
  `textContent` (never `innerHTML`), so a hostile link param cannot inject markup.
- "Get myClick" button → a `TESTFLIGHT_URL` placeholder (one-line swap to the public TestFlight
  link, then the App Store URL at launch).
- "Already have myClick? Tap to join" → a `myclick://join` + the same query, the custom-scheme
  fallback for the rare case the universal link did not intercept.

It matches the brand-neutral `index.html` style (same CSS variables, light/dark via
`prefers-color-scheme`, the `my`**`Click`** wordmark, no accent colour) and is `noindex`.

## 6. help/ — product Help shell + content pack

Served at `https://myclick.camera/help/` (pack at `/help/pack/`).

**Source of truth:** private repo [`myclick-help`](https://github.com/carlheinmostert/myclick-help)
(ADR-0036). Atoms, hubs, articles, and diagrams are authored there. This `web/help/` tree is a
**vendored snapshot** for the `myclick-web` Vercel project so Help ships with the same deploy as
passkeys and `/join` — without a second domain or a second Vercel project.

Sync (from a checkout of `myclick-help`):

```bash
python3 scripts/validate_corpus.py
python3 scripts/build_pack.py
python3 scripts/sync_to_myclick_web.py /path/to/myClick/web
```

Or manually: copy `web/*` + `dist/pack/*` into `myClick/web/help/` and `myClick/web/help/pack/`.

Do **not** edit Help prose under `web/help/` in the app repo — it will be overwritten on the next
sync. Do not place Help files under `/.well-known/` or `/join`.
