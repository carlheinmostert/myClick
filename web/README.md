# web/ — site assets for myClick

## Table of contents

1. [What is here](#1-what-is-here)
2. [apple-app-site-association (passkeys)](#2-apple-app-site-association-passkeys)
3. [Hosting requirements](#3-hosting-requirements)
4. [The TEAMID a human must fill in](#4-the-teamid-a-human-must-fill-in)

## 1. What is here

- `.well-known/apple-app-site-association` — the Apple App Site Association (AASA) file that
  binds the myClick iOS app's passkeys to the relying-party domain `myclick.camera`
  (ADR-0017, passkey design spec §4). Without this file served correctly, the OS refuses to
  create or use passkeys for the app.
- `index.html` — a deliberately minimal, brand-neutral placeholder holding page (adapts to
  light/dark; commits to no accent colour, which is pending the brand sprint). To be replaced
  by the real marketing splash after brand identity is decided.
- `vercel.json` — Vercel static-hosting config. Its one load-bearing job is forcing
  `Content-Type: application/json` on the extension-less AASA file (see §3).

Deploy target is Vercel (the planned marketing-site / status-page host). This directory is the
deploy root.

## 2. apple-app-site-association (passkeys)

The file declares a `webcredentials` section listing the app identifiers allowed to use
passkeys scoped to this domain. Each entry is `<TEAMID>.<bundle-id>`:

- `<TEAMID>.camera.myclick.ios` — the production / TestFlight app.
- `<TEAMID>.camera.myclick.ios.dev` — the Debug dev-device build (separate `.dev` bundle id),
  so passkeys also work on the dev build during development.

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
further action needed on the file contents; the remaining work is hosting (§3) + DNS.

Cross-check: the entitlement side is `webcredentials:myclick.camera` in `ios/project.yml`
(`com.apple.developer.associated-domains`). The bundle ids here must match
`PRODUCT_BUNDLE_IDENTIFIER` (`camera.myclick.ios`) and its Debug `.dev` variant
(`camera.myclick.ios.dev`).
