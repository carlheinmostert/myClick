# Design — one-link Click invites (universal link, App Clip deferred to launch)

## Table of contents

1. [Why](#1-why)
2. [Decisions (locked)](#2-decisions-locked)
3. [The flow](#3-the-flow)
4. [The honest limitation, and why the zero-tap path is an App Clip](#4-the-honest-limitation-and-why-the-zero-tap-path-is-an-app-clip)
5. [What changes — iOS](#5-what-changes--ios)
6. [What changes — web (myclick.camera)](#6-what-changes--web-myclickcamera)
7. [The apple-app-site-association change](#7-the-apple-app-site-association-change)
8. [Privacy posture and backward compatibility](#8-privacy-posture-and-backward-compatibility)
9. [App Clip — the deferred zero-tap upgrade](#9-app-clip--the-deferred-zero-tap-upgrade)
10. [Implementation plan](#10-implementation-plan)
11. [Verification](#11-verification)
12. [Needs a human](#12-needs-a-human)
13. [What this supersedes; protocol and brand footprint](#13-what-this-supersedes-protocol-and-brand-footprint)
14. [Risks and open questions](#14-risks-and-open-questions)

---

## 1. Why

Sharing a Click today produces a message with **two** links (see
`ios/MyClick/Clicks/InviteLinks.swift`, `shareMessage`):

- an **install** link — `https://myclick.camera` (the holding page), and
- a **join** link — `myclick://join?code=<token>&c=<clickName>&i=<inviterName>`, a custom URL scheme.

The custom `myclick://` scheme only resolves if the app is already installed. If it is not, the OS
does not know what `myclick://` means and the tap does nothing. That is the whole reason there are
two links, and the reason a fresh recipient cannot be carried smoothly from "tap" to "in the Click".

Now that `myclick.camera` is a live site (it already serves an `apple-app-site-association` file for
passkeys — `web/.well-known/apple-app-site-association` on `feat/passkey-auth`), we can replace the
two links with a single **universal link** that the OS routes correctly whether or not the app is
installed.

## 2. Decisions (locked)

- **Install target (pre-App-Store, closed beta): a public TestFlight link.** When a recipient
  without the app taps an invite, the web page's "Get myClick" button sends them to a public
  TestFlight URL. The button's destination is a single value on the web page and can be swapped for
  the App Store URL at launch with no app change and no resubmission.
- **Sequencing: universal link now, App Clip at launch.** Build the one-link foundation now (a
  perfect, zero-extra-tap experience for everyone who already has the app — the entire closed-beta
  cohort). The App Clip, which removes the last tap for brand-new recipients, is a named
  launch-window upgrade because its seamless web-link behaviour only switches on once the app is on
  the App Store (see §4, §9).

## 3. The flow

One link goes in the invite: `https://myclick.camera/join?code=<token>&c=<clickName>&i=<inviterName>`.

- **App installed.** iOS hands the link straight to the app (no browser, no extra tap) via the
  `applinks` association. The app opens the existing join sheet.
- **App not installed.** The same link opens `myclick.camera/join` in the browser. The page previews
  the invite ("Cat invited you to Greenfield 3B" — read from the link's own parameters, no server
  call) and offers a "Get myClick" button to the TestFlight build. After installing, the recipient
  taps the same link again and, now that the app is present, it opens in the app and joins. That
  second tap is the interim cost removed by the App Clip at launch.

## 4. The honest limitation, and why the zero-tap path is an App Clip

iOS does not carry a link's parameters through an App Store (or TestFlight) install. A freshly
installed app is handed nothing about the link the user came from. So a plain "redirect to the App
Store" genuinely cannot remember which Click the person was invited to — the second tap is the price
of that platform behaviour, not an oversight.

The apps that appear to do "tap a link, install, land in exactly the right place" use one of three
mechanisms. For myClick, only one is acceptable:

- **Fingerprint-matching SDKs (Branch, Adjust, the post-Firebase-Dynamic-Links crowd)** — probabilistically
  match the web visit to the install using IP address and device characteristics. This is third-party
  tracking and breaks the "no third-party SDKs, no tracking" principle outright. It is also only
  probabilistic. **Disqualified** — using covert tracking to power a privacy product is brand suicide.
- **Clipboard bridge** — the web page writes the code to the clipboard and the app reads it on first
  launch. iOS now surfaces a "pasted from…" banner and gates programmatic reads behind a permission;
  it is clunky and, for this product, reads as creepy. **Disqualified.**
- **App Clip** — Apple-native, no tracking. A lightweight slice of the app launches instantly from
  the link (no install), already holding the code, and can complete the ask-to-join there. When the
  user installs the full app, iOS transfers a secure App Group container so the full app continues
  seamlessly. **This is the zero-tap path** — and it requires the app to be live on the App Store
  (App Clip experiences are configured in App Store Connect), which is why it is sequenced to launch.

## 5. What changes — iOS

All on the build branch off `feat/passkey-auth`.

1. **Associated Domains entitlement** — `ios/project.yml`, the `entitlements.properties`
   `com.apple.developer.associated-domains` array (which passkeys added). Add `applinks:myclick.camera`
   alongside the existing `webcredentials:myclick.camera`:

   ```yaml
   com.apple.developer.associated-domains:
     - webcredentials:myclick.camera
     - applinks:myclick.camera
   ```

   XcodeGen regenerates `MyClick/MyClick.entitlements` (git-ignored) and wires
   `CODE_SIGN_ENTITLEMENTS`. Run `xcodegen generate` from `ios/` before any device build.

2. **`InviteLinks.context(from:)`** — generalise the parser to recognise the universal link in
   addition to the legacy scheme. It currently requires `url.scheme == "myclick"` and
   `url.host == "join"`. Accept **both**:
   - `myclick://join?code=…` (legacy — keep for back-compat), and
   - `https://myclick.camera/join?code=…` (new canonical — `scheme == "https"`,
     `host == "myclick.camera"`, `path == "/join"`).

   The query parsing (`code`, `c`, `i`, base64url-decoded) is identical for both. The token and
   server-blind name extraction does not change.

3. **A canonical web join-URL builder** — add `webJoinURL(token:clickName:inviterName:)` producing
   `https://myclick.camera/join?code=…&c=…&i=…` (same params, same base64url name encoding as the
   existing `joinURL`). Keep `joinURL` (the `myclick://` builder) for the in-app fallback link on the
   web page and for any internal use.

4. **`InviteLinks.shareMessage(...)`** — emit the single universal link, dropping the separate
   install line. The website now owns the not-installed case. Proposed copy (founder voice):

   ```
   You're invited to join <clickName> on myClick.

   Tap to join: https://myclick.camera/join?code=…&c=…&i=…
   ```

5. **Universal-link delivery in `MyClickApp`** — SwiftUI delivers a tapped https universal link via
   `onContinueUserActivity(NSUserActivityTypeBrowsingWeb)` (its `webpageURL`), **not** via
   `.onOpenURL` (which receives custom-scheme URLs). Add an
   `.onContinueUserActivity("NSUserActivityTypeBrowsingWeb")` handler on `rootView` that pulls
   `userActivity.webpageURL`, runs it through `InviteLinks.context(from:)`, and — on a match — sets
   the same `pendingJoin` state the existing `onOpenURL` invite branch sets. The `.onOpenURL` branch
   stays for `myclick://join` (back-compat) and the magic-link callback. Both routes converge on the
   existing `JoinView` sheet; no change to the join sheet, the view model, or the join RPCs.

6. **Tests** — extend `ios/MyClickTests/Clicks/InviteLinksTests.swift`: the https link round-trips
   token + names; `context(from:)` parses the https form; a wrong https host/path is rejected; the
   legacy `myclick://join` form still parses (back-compat); `shareMessage` contains the https link.

## 6. What changes — web (myclick.camera)

The site source is `web/` on `feat/passkey-auth` (static HTML on Vercel; `vercel.json` forces the
AASA Content-Type). Two additions:

1. **A `/join` page** at `web/join/index.html` (a directory index so it serves at the clean path
   `/join`, given `cleanUrls: false` / `trailingSlash: false`). Plain static HTML + a little inline
   JS, matching the existing holding page's brand-neutral, light/dark, no-accent style. It:
   - reads `code`, `c`, `i` from `location.search`;
   - base64url-decodes `c` / `i` **in the browser** and shows "<inviter> invited you to <Click>"
     (name-free fallback copy if a param is absent or malformed — mirrors the app's fail-soft
     behaviour). No server call — the names live only in the URL (§8);
   - shows a primary **"Get myClick"** button → the public TestFlight URL (§12);
   - shows a secondary **"Already have myClick? Tap to join"** link that fires
     `myclick://join?code=…&c=…&i=…` (the in-app fallback for the rare case where the universal link
     did not intercept — e.g. the link was pasted into the Safari address bar);
   - carries one honest line of interim copy: once installed, tap your invite again to finish joining.

2. **`web/README.md`** — document the `applinks` section and the `/join` page next to the existing
   passkey notes.

`vercel.json` needs no change for the directory-index `/join` route; the AASA Content-Type header
stays as-is.

## 7. The apple-app-site-association change

Extend the existing file (`web/.well-known/apple-app-site-association`) to add an `applinks` block
while keeping `webcredentials` untouched:

```json
{
  "applinks": {
    "details": [
      {
        "appIDs": [
          "J9R837QRR6.camera.myclick.ios",
          "J9R837QRR6.camera.myclick.ios.dev"
        ],
        "components": [
          { "/": "/join", "?": { "code": "?*" }, "comment": "Click invite links" }
        ]
      }
    ]
  },
  "webcredentials": {
    "apps": [
      "J9R837QRR6.camera.myclick.ios",
      "J9R837QRR6.camera.myclick.ios.dev"
    ]
  }
}
```

Both the production (`camera.myclick.ios`) and dev (`camera.myclick.ios.dev`) app IDs are listed so
universal links work on Carl's dev build too. The component matches `/join` with a `code` query
present, so only invite links are claimed by the app — the bare site and other paths still open in
the browser. The file stays extension-less and served as `application/json` with a 200 and no
redirect (the AASA hosting rules in `web/README.md` continue to apply).

## 8. Privacy posture and backward compatibility

- **Server-blind, unchanged.** The Click name and inviter name still travel only inside the link's
  `c` / `i` parameters and are decoded on the device (in-app) or in the browser (on the web page).
  They never reach myClick's server in either case. Moving from a `myclick://` query to an
  `https://myclick.camera/join` query does not change this: the web page reads them from
  `location.search` client-side and makes no network call to resolve them. The token is validated
  only inside the app, by the existing `peek_invite` RPC, exactly as today. **No change to what we
  store, and no new data-flow** — so no "what we store" / public-promise delta.
- **Old invites keep working.** Every `myclick://join?…` link already shared stays valid: the
  `onOpenURL` branch and the `myclick://` parser are retained. No in-flight invite breaks.

## 9. App Clip — the deferred zero-tap upgrade

Not built now; specified here so the launch-window work is unambiguous.

- A new lightweight **App Clip target** whose only job is the join flow: receive the invoking
  `https://myclick.camera/join?code=…` URL via `NSUserActivity`, show the invite preview, and let the
  user **ask to join from the clip** (it can run the same `peek_invite` / `join_click` path, subject
  to the sign-in/auth model the clip can support; auth-in-clip is a detail to resolve at build).
- On installing the full app, hand the code (and any join state) to the full app via a **secure App
  Group** container that iOS transfers from clip to app — so the full app continues with zero extra
  taps.
- Configured as an **Advanced App Clip Experience** in App Store Connect pointing at
  `https://myclick.camera/join`. This is the part that needs the app to be on the App Store; it
  cannot be exercised end-to-end from TestFlight by an arbitrary recipient. Hence the sequencing.
- Size budget applies (the clip must stay small), which is why it is a focused slice, not the whole
  app.

## 10. Implementation plan

Bite-sized, in dependency order. Web and iOS are independent until device verification.

**Web (on the `feat/passkey-auth`-based branch):**

1. Add the `applinks` block to `web/.well-known/apple-app-site-association` (§7).
2. Add `web/join/index.html` (§6).
3. Update `web/README.md`.
4. Redeploy `myclick.camera` from the real deploy source (see §14 — confirm the source of truth
   first), and verify the AASA serves the new `applinks` with a 200 + `application/json` and the
   `/join` page renders the preview from URL params.

**iOS (same branch):**

5. Add `applinks:myclick.camera` to the associated-domains entitlement in `ios/project.yml` (§5.1).
6. Generalise `InviteLinks.context(from:)`; add `webJoinURL(...)`; update `shareMessage(...)` (§5.2–5.4).
7. Add the `onContinueUserActivity(NSUserActivityTypeBrowsingWeb)` handler in `MyClickApp` (§5.5).
8. Extend `InviteLinksTests` (§5.6); run the unit suite on the iPhone 17 Pro simulator.

**Integration:**

9. Merge the branch into `feat/passkey-auth` (only on Carl's explicit go).

## 11. Verification

- **Unit (simulator):** `InviteLinksTests` — https round-trip, https parse, wrong-host/path
  rejection, legacy `myclick://` still parses, `shareMessage` contains the https link.
- **Join sheet (simulator):** the existing `JoinRig` still drives the preview/joined screens
  unchanged (no behaviour change to `JoinView`).
- **Web (browser / preview):** `/join?code=…&c=…&i=…` renders the named preview; a missing/garbled
  `c`/`i` falls back to name-free copy; "Get myClick" points at the TestFlight URL; the
  "Already have myClick" link fires the `myclick://` fallback.
- **Universal link (device-only):** universal links do not resolve on the simulator. On a device
  with the app installed, tapping `https://myclick.camera/join?code=…` opens the app to the join
  sheet (no browser). Tapping it without the app opens the `/join` page. This needs a device build
  and install — to be requested explicitly (device-install discipline), not done unprompted.

## 12. Needs a human

- **The public TestFlight URL.** A public TestFlight link must be enabled for an external test group
  in App Store Connect; the resulting URL is the single value the "Get myClick" button uses. Until
  Carl provides it, the page ships with a clearly-marked placeholder constant and a short note. This
  is the only human input the feature needs, and swapping it later (TestFlight URL now, App Store URL
  at launch) is a one-line change with no app rebuild.

## 13. What this supersedes; protocol and brand footprint

- **Supersedes** the deep-link half of
  `docs/superpowers/plans/2026-06-19-clicks-invite-join.md` (the two-link `myclick://join?code=`
  share message). The join screen, view model, durable invite, and join RPCs from that plan are
  unchanged and remain in force.
- **Protocol:** no cryptographic or data-flow change — the invite token mechanism and server-blind
  name handling are untouched (§8). Confirm the `myclick-protocol` `PROTOCOL.md` invite section does
  not pin the `myclick://` scheme as normative; if it mentions a link shape, note the https universal
  link as the canonical share artifact with `myclick://` retained for back-compat. No relay, key, or
  RPC change.
- **Brand:** no "what we store" / public-promise change (nothing new stored; server-blindness
  preserved). The share-message copy is updated in `InviteLinks.shareMessage` as part of this work.
- **Library:** this design doc is registered in `docs/library/library.json` (Specs & plans) and the
  Library rebuilt.

## 14. Risks and open questions

- **Deploy source of truth.** `web/` currently lives only on the unmerged `feat/passkey-auth`
  branch, and `myclick.camera` was deployed by hand via the Vercel CLI from that directory. Step one
  of the web work is confirming where the live site is actually deployed from, so the AASA edit and
  the `/join` page land on the deployed site and not a stray copy. If the live deploy is not yet
  git-connected, the redeploy is a manual Vercel CLI step from the updated `web/`.
- **`feat/passkey-auth` is behind `staging`.** The branch is ~7 commits ahead of `staging` and ~58
  behind. The iOS changes here are small and additive (one entitlement line, parser/handler edits,
  tests), so they do not materially worsen the eventual `feat/passkey-auth → staging` merge, but the
  staleness is a property to keep in mind when that merge happens.
- **AASA cache.** iOS caches `apple-app-site-association` per app install; after editing the file,
  device testing may need a reinstall (or time) before the new `applinks` component is honoured.
- **App Clip auth-in-clip.** Whether the ask-to-join can complete inside the App Clip depends on the
  auth the clip can carry (passkey/magic-link in a clip context). Resolve at App Clip build time; it
  does not affect the work shipping now.
