# Organisation portal — the console

## Table of contents

1. [What this document is](#1-what-this-document-is)
2. [Terminology](#2-terminology)
3. [Constraints that are not negotiable](#3-constraints-that-are-not-negotiable)
4. [What already exists, and what does not](#4-what-already-exists-and-what-does-not)
5. [Sequencing — three tranches](#5-sequencing--three-tranches)
6. [Slice 1 — scope](#6-slice-1--scope)
7. [The sign-in path](#7-the-sign-in-path)
8. [The one new read](#8-the-one-new-read)
9. [Screens](#9-screens)
   - [9.1 Visual language](#91-visual-language)
10. [Architecture](#10-architecture)
11. [Error handling posture](#11-error-handling-posture)
12. [Testing and verification](#12-testing-and-verification)
13. [Decisions](#13-decisions)
14. [Deliberately deferred](#14-deliberately-deferred)
15. [Open risks](#15-open-risks)

---

## 1. What this document is

The design for the **Organisation portal console** — the web surface an Organisation
administrator uses to run their Organisation: see who is in it, hand out seats,
sponsor streaming, and watch the Flow pool.

The commercial machinery underneath it is built. Slice 1 of the portal — Organisations,
membership, seats with a product axis, sponsored receive with a restoring release,
the Flow pool, the commission ledger — is merged to staging and, as of 2026-07-28, has
been exercised end to end against the real staging project: 39 of 39 checks green,
including the assertion that withdrawing sponsorship restores a member to their prior
entitlement rather than lapsing them. See
[organisation-portal-slice-1-design.md](organisation-portal-slice-1-design.md) for that
layer and [ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)
for why the Organisation sits outside the encryption boundary.

None of it has a screen. This document is about the screens.

## 2. Terminology

The entity is an **Organisation**. A school is one *kind* of Organisation, and the
closed-beta recruitment track happens to target schools — but the product noun is
Organisation, in user-facing copy, in this document, and in conversation. The data model
carries no notion of schooling: the table is `organisation` and it has no relationship to
any Click.

Spelling is British throughout — `organisation`, matching every table, function and ADR.

## 3. Constraints that are not negotiable

**The console lives at a path on the apex domain: `myclick.camera/console/`.**
`RP_ID` is the hard-coded constant `"myclick.camera"` in
`supabase/functions/_shared/passkey.ts`, and `EXPECTED_ORIGIN` is exactly
`["https://myclick.camera"]`. A console on `console.myclick.camera` fails in the worst
available way: Face ID succeeds and the server rejects the assertion as a signature
failure, which reads as a cryptography bug rather than a configuration one. Changing
`RP_ID` invalidates every passkey ever issued, so it will never change.

**Sign-in is email first, then the authenticator.** `passkey-login-begin` takes
`{ email }` and nothing else — it needs the address to look up which credentials to
allow. There is no bare "continue with a passkey" button available without changing the
edge function. An unknown email still returns well-formed options with an empty
credential list, deliberately, so the page cannot be used to discover who has an account.

**There is no preview deployment of this page.** Any origin other than
`https://myclick.camera` fails the assertion check — Vercel preview URLs, localhost, all
of it. This shapes the verification plan in §12.

**`web/` has no build step and no dependencies.** No `package.json` anywhere in the repo,
no bundler, no CDN reference. Every script in `web/` today is hand-written and
same-origin. Whatever the console adds has to hold that line.

**Three files in `web/` are untouchable.** `web/vercel.json` and
`web/.well-known/apple-app-site-association` carry the content-type forcing that makes
passkeys work at all on iOS; `web/help/` is a vendored snapshot from the `myclick-help`
repo where edits vanish silently.

## 4. What already exists, and what does not

Every Organisation table is deny-all RLS with zero policies. There is no direct-table
read path from a browser; enumerated `SECURITY DEFINER` RPCs are the only surface. This
matches the project's standing rule and needs no new server tier — every permission check
already lives inside the functions, which return an empty result rather than an error to
a non-admin.

**Reads that exist and are granted to `authenticated`:**

| Function | Returns |
|---|---|
| `list_organisation_members(uuid)` | `account_id`, `role`, `state`, `joined_at`, `removed_at` |
| `list_organisation_seats(uuid)` | `licence_id`, `product`, `assignee_id` |
| `list_organisation_invitations(uuid)` | **Retired A22 (2026-08-13)** — always raises fail-loud. Organisation cohort join links are gone; addressed invitations are on `list_organisation_member_rows`. Signature kept so a stale client gets a sentence, not an empty list. See [ADR-0058 §2.2](adr/0058-addressed-invitations-and-per-photographer-flow.md#22-organisation-cohort-join-links-are-retired). |
| `get_organisation_flow_pool(uuid)` | 12 columns — period, bundled, consumed, pack balance, allowance, remaining, utilisation, state, exhaustion, grace |
| `peek_organisation_invitation(text)` | Organisation id and **name**, offered role, member count (addressed tokens only in practice after A22) |
| `is_organisation_admin(uuid)` | boolean |

**Reads that do not exist:**

- **No way to enumerate the caller's Organisations.** Every read above demands an
  `organisation_id` the caller must already hold, and nothing produces one from a login.
  The Click side has exactly this — `list_my_clicks()` — and the Organisation side never
  got its mirror. This is the console's missing front door.
- **No Organisation profile read.** Name, billing email and state are unreadable by the
  Organisation's own administrator. The name is reachable only through
  `peek_organisation_invitation`, i.e. only by someone holding a live invitation token.
- **No human-legible identity per member.** `organisation_membership` has no name column
  at all — not encrypted, absent. Unlike the Click side, which carries a group-key-sealed
  `member_name_ciphertext` an admin can open, an Organisation has no equivalent. No email
  is reachable either: there is no email column in the app schema, and the one function
  that returns verified emails is gated to *Click* admins of school-category Clicks, which
  an Organisation explicitly is not.

  > **Superseded 2026-08-08 — this is exactly the gap that was closed.** The clause "there
  > is no email column in the app schema" was a standing schema claim and is no longer
  > true. [ADR-0057](adr/0057-organisation-records-a-members-contact-address.md) and
  > migration `0112` add `contact_email`, `contact_email_provenance` and
  > `contact_email_recorded_at` to `organisation_membership`, and
  > `list_organisation_members` returns them to an Organisation's **admins**, so a member
  > renders as an address rather than a raw account id. The **name** half of this
  > paragraph still stands: `organisation_membership` still has no name column.
- **No subscription read**, no sponsorship listing, no notice read, no commission read,
  and Organisation audit rows are written with a null `click_id` which the Click-scoped
  audit reader filters out — so they are unreachable.

**myClick has never sent an email.** There is no SMTP configuration anywhere; the
Supabase config has no auth section. The passkey flow deliberately avoids email by
generating a magic-link token and consuming its hash programmatically — the code says so
in as many words. Anything requiring a delivered email is new infrastructure, not a
feature.

## 5. Sequencing — three tranches

**Tranche A — prove the seam.** Vendored SDK, passkey sign-in in a browser, the one new
read, one read-only Organisation page. Needs no email. Retires the single riskiest
unknown in the whole portal.

**Tranche B — email infrastructure.** A provider, DNS on `myclick.camera`, GoTrue SMTP,
templates, deliverability. Unblocks two things at once: web bootstrap for an
administrator with no iPhone, and the owed-notice drain that slice 1 already enqueues and
nothing delivers.

**Tranche C — the console proper.** People, seats and sponsorship, invitations, Flow —
each shipping something an administrator can use.

The ordering is deliberate. The sign-in path is the only part that might not work at all,
and it is the cheapest to test. Email is an external dependency with unknown lead time
(DNS propagation, deliverability reputation) and blocks nothing in tranche A. Screens are
ordinary web work once the two below them are known to hold.

**This document specifies tranche A.** Tranches B and C get their own designs.

## 6. Slice 1 — scope

**In:**

- The Supabase browser SDK, vendored into `web/`
- Passkey sign-in at `myclick.camera/console/`, and sign-out
- Session persistence across a page refresh
- One new read: `list_my_organisations()`
- An Organisation picker, skipped automatically when the caller administers exactly one
- A read-only Organisation page: name, seat list, Flow gauge
- An "under construction" notice at the top of every console page

**Out, deliberately:**

- Every write. No invitations, no seat assignment, no sponsorship, no removal.
- The People screen. It needs the member-email read agreed in §13.1, which carries a
  privacy decision that deserves its own design pass rather than riding along here.
- Email of any kind, and therefore any account creation or bootstrap.
- Subscription display, commission, audit.
- Mobile layout beyond not being broken. An administrator doing this work is at a desk.

The read-only posture is load-bearing, not laziness: it means the slice cannot corrupt a
real Organisation's data while we are still learning whether the sign-in path holds.

## 7. The sign-in path

Six steps. Steps 1 to 4 and step 6 exercise machinery iOS already runs daily —
`PasskeyService.swift` calls exactly these functions, with the same challenge handling and
the same sign-counter clone detection. Nothing new is written there.

1. The administrator types their email at `myclick.camera/console/`.
2. `passkey-login-begin` looks the address up and returns a challenge plus the credentials
   it will accept. `userVerification` is `required`.
3. The browser calls WebAuthn; the authenticator signs the challenge behind Face ID,
   Touch ID or a security key.
4. `passkey-login-finish` verifies the signature, enforces sign-counter monotonicity, and
   consumes the challenge one-shot.
5. **It returns a one-time ticket, not a session** — `{ token_hash, type: "email" }`,
   minted through `auth.admin.generateLink`. The client must redeem it with
   `verifyOtp({ type: 'email', token_hash })` to obtain a real refreshable session.
   **No browser has ever done this.** iOS does it in `PasskeyService.swift`; there is no
   browser precedent anywhere in the repo to copy.
6. With a session, the console calls `list_my_organisations()` and renders.

Step 5 is why this slice exists and why it ships alone. If it works, it is roughly forty
lines and everything after it is ordinary web work. If it does not, we learn that on a
page with nothing else on it rather than underneath four finished screens.

## 8. The one new read

`list_my_organisations()` — no arguments, `stable`, `SECURITY DEFINER`, `search_path`
pinned, granted to `authenticated`. It mirrors `list_my_clicks()`, which already solves
precisely this problem on the Click side.

It returns one row per Organisation the caller is an **active** member of:

| Column | Why |
|---|---|
| `organisation_id` | the id every other read demands |
| `name` | so the console can render a header without a second call |
| `role` | admin or member |
| `state` | the Organisation's own state |
| `member_count` | active members, for the picker |
| `seat_count` | total seats |
| `assigned_seat_count` | seats handed out |

Returning the name here collapses two missing reads into one: without it the console would
need both an enumeration call and a separate profile call. Mirroring an existing pattern
also means one shape to learn rather than two.

`organisation_membership` already carries an index on `account_id`, so the read is cheap.

**It must return only active memberships.** A removed member enumerating an Organisation
they were expelled from would be a disclosure, and `list_organisation_members` already
returns both active and removed rows for admins, so filtering is established as the
caller's job elsewhere but must not be the caller's job here.

## 9. Screens

**Sign-in** — an email field and a button. Under-construction notice at the top. On
submit, the Face ID prompt. On success, straight to the Organisation.

**Organisation picker** — a list of the caller's Organisations by name with their member
count. **Skipped entirely when there is exactly one**, which is every beta Organisation.

**Organisation page** — three regions:

- *Header*: the Organisation's name, and the caller's role.
- *Seats*: every seat, its product (photographer or streaming), and whether it is handed
  out or spare. Assignees show as account ids in this slice — see §14.
- *Flow*: the current period, the allowance, what has been consumed, what remains, and the
  state. The gauge always returns exactly one row even before anything has been published,
  so there is no empty state to design.

No control on any of these screens changes anything.

An interactive mockup of all seven states is at
[org-portal-console-mockup.html](engineering/org-portal-console-mockup.html); the
treatment comparison that settled the notice component is at
[org-portal-notice-treatments.html](engineering/org-portal-notice-treatments.html).

### 9.1 Visual language

The console inherits the splash's tokens exactly — one ink, one muted grey, one hairline,
system font stack, and a dark mode that follows the operating system. It looks like the
same product because it uses the same values.

**The action colour is `#2F6BFF`**, taken from `AccentColor` in the iOS asset catalogue
rather than invented. The console and the app therefore press the same blue. This is *not*
the brand signature colour, which remains unpicked and is a brand-sprint decision; it is
the established "this is the thing you press" colour and nothing more.

Two tokens, because they do different jobs:

| Token | Value | Used for |
|---|---|---|
| `--accent` | `#2F6BFF` in both modes | solid fills — buttons, the notice mark. **Always white text.** |
| `--accent-text` | `#2F6BFF` light, `#6F9BFF` dark | accent-coloured marks *on* the page — focus rings, the picker chevron |

The accent does not lighten in dark mode. Lightening it is what forces dark text onto
buttons; holding it fixed is what lets white always work, and white on `#2F6BFF` measures
about 4.5:1, which clears the bar for a button label.

**Colour means action.** Data stays monochrome — the seat table, the Flow numbers, the
member counts. Red and green are reserved elsewhere in the product for delete and
verified, so failures are *not* red here. On a failure screen the blue sits on the "Try
again" button, not on the error: the message explains, the button is what you do.

**Notices are a tinted block with a solid mark.** One component carries every
attention-drawing message — the under-construction bar, a failed read, a missing
credential. It is a panel tinted in the accent hue with a full-strength accent disc
beside the text. The tint and the fill being the same hue at different strengths is what
separates them: solid means press, tinted means read. The mark anchors the block so it
does not drift into reading as a large button.

Eight treatments were compared before this one was chosen, including a left rule, a
hairline box, an inverted block and pure typographic hierarchy. The comparison page is
kept because the reasoning matters more than the outcome.

## 10. Architecture

Native browser ES modules, so the no-build-step rule holds without a bundler.

```
web/console/index.html     one page, three states, one visible at a time
web/console/console.css    shared styles
web/console/session.js     sign-in, the ticket exchange, persistence, sign-out
web/console/api.js         the ONLY module that talks to the database
web/console/views.js       rendering
web/console/main.js        wiring
web/vendor/supabase-js/    the vendored SDK, served same-origin
```

`api.js` is the enumerated data-access layer, mirroring the `api_client.dart` /
`api.ts` pattern the project already mandates. Every RPC the console can call is a named
function in that file; nothing else issues a request. A screen that wants new data adds a
function there, which keeps the console's entire data surface reviewable in one file.

The SDK is vendored rather than loaded from a CDN so the console makes **no external
request of any kind** — the property the marketing splash already holds and which was
verified after its deploy. Vendoring also matches iOS, which uses the official Swift SDK
rather than hand-rolling the protocol.

## 11. Error handling posture

Fail loud. No silent fallbacks, per the standing rule.

- A failed read renders an explicit failure in that region — never zeros, never an empty
  list that reads as "you have no seats".
- A failed sign-in says which step failed. The three failure modes are meaningfully
  different to a user: no credential for this address, the authenticator was cancelled or
  timed out, and the ticket exchange failed. The third is the interesting one and must be
  distinguishable in what the page says, because it is the step we are testing.
- No automatic retry anywhere. A retry masks exactly the intermittency this slice is
  built to detect.
- An expired session returns the caller to sign-in with an explanation, not a blank page.

## 12. Testing and verification

**There is no simulator for this and no way to prove it from a terminal.** The whole
question is whether a real browser with a real authenticator completes the exchange.

The console deploys to **production**, at `myclick.camera/console/`, unlinked from
anywhere and carrying an under-construction notice. This is not meaningful exposure: the
page shows nothing without a passkey, and passkeys cannot be guessed or enumerated —
`passkey-login-begin` deliberately returns well-formed options for unknown addresses so
the page cannot even confirm whether an account exists.

For this slice the console points at the **staging** database. The origin check governs
which domain served the page, not which project it talks to, so a page on
`myclick.camera` calling staging's edge functions passes. Staging holds two real passkey
credentials and five accounts, so verification uses a real credential against real data
with no production risk.

`robots: noindex` stays, as it already does on the splash.

Verification is Carl, on his own device:

1. Open `myclick.camera/console/` — the under-construction notice shows, an email field is
   present, no data is visible.
2. Enter an address with no passkey — a clear "no credential" message, and nothing that
   reveals whether the account exists.
3. Enter the real address, complete Face ID — lands on the Organisation page.
4. The Organisation's name, seats and Flow gauge match what the database holds.
5. Refresh the page — still signed in, no second Face ID prompt.
6. Sign out — returns to sign-in, and a refresh does not restore the session.
7. Sign in from a desktop browser where the passkey lives on the phone — the cross-device
   QR prompt appears and completes. This is expected passkey behaviour rather than
   something the console controls, but it is the path a real administrator will hit.

## 13. Decisions

**13.1 — Roster identity is the verified email.** An Organisation admin will see members
by email address. Names are unavailable: Organisation membership carries no name field,
encrypted or otherwise. This requires a new read, gated to Organisation admins, that
reaches `auth.users.email` — service-role-only territory today.

This is a **real privacy widening**: it exposes every member's email address to the
Organisation. There is precedent — `get_click_member_verified_emails` does exactly this
for Click admins of school-category Clicks — but precedent is not permission. It belongs
in the DPIA and in the Organisation-facing terms, and it must be named there rather than
arriving silently. An admin-typed nickname was considered as an alternative and remains
available later as a display layer over the email.

**13.2 — The Supabase SDK is vendored, not loaded from a CDN.** Keeps the
zero-external-request property; matches iOS using the official Swift SDK. Cost: a large
third-party file in an auditable repo, and updates are a manual re-vendor.

**13.3 — Web bootstrap is the destination, but not in this slice.** An Organisation admin
should eventually be able to start in a browser with no iPhone. That needs email
delivery, which does not exist. Tranche B.

**13.4 — The console runs on production from day one.** There is no preview origin that
passkeys accept. Unlinked, noindex, under-construction notice, pointed at staging data.

**13.5 — One new read, not two.** `list_my_organisations()` returns the name, so no
separate profile read is needed for tranche A.

**13.6 — Slice 1 is read-only.** No write can be issued from the console until the
sign-in path is proven.

**13.7 — The action colour is the app's `AccentColor`, `#2F6BFF`, with white text always.**
Reusing the value the app already ships means the two surfaces press the same blue, and it
avoids pre-empting the brand signature colour, which is still an open brand-sprint
decision and is explicitly not this. The accent holds the same value in both light and
dark so white text always reads; a separate lighter token exists for accent-coloured marks
sitting on the page background, where the button's value would be too dim on near-black.

**13.8 — One notice component: a tinted block with a solid accent mark.** Chosen from
eight candidates. It carries every attention-drawing message in the console, including the
permanent under-construction bar. Failures are not red — red and green are reserved for
delete and verified — so the accent goes on the recovery action rather than the message.

## 14. Deliberately deferred

- **The People screen and the member-email read** — needs its own design pass because of
  §13.1's privacy widening.
- **Seat assignee names.** Seats show account ids until the email read lands. This is
  ugly and it is honest; inventing a placeholder would be worse.
- **The Organisation profile read** — billing email, state, discount. Nothing in tranche A
  needs it.
- **Email delivery**, and everything downstream: bootstrap, the owed-notice drain,
  invitation emails.
- **Subscription display.** `sync_organisation_subscription` is a write with no
  corresponding read; the console cannot show what an Organisation is paying for.
- **Organisation audit.** Rows are written with a null `click_id` and the only audit reader
  filters on `click_id`, so they are unreachable without a new function.
- **Mobile layout**, beyond not being broken.

## 15. Open risks

**The ticket may be too short-lived for a slow authenticator.** Step 5 redeems a
magic-link token that is normally consumed within seconds of being emailed. A slow Face ID
prompt on a poor connection may exceed its window. Unknown until run; if it bites, the
fallback named in the passkey notes is signing a short-lived JWT directly instead.

**`generateLink`'s response shape is version-sensitive.** The edge function reads
`properties.hashed_token`, and its own notes flag that a GoTrue change would break it
silently. The browser client inherits that fragility.

**Cross-device sign-in will surprise administrators.** A passkey held on a phone requires
a QR scan to use on a desktop. Standard, not ours, and not something the console can
smooth over — but it is a support burden worth knowing about before an Organisation hits it.

**Vendoring pins a version.** The SDK will not receive security updates unless someone
re-vendors it. This needs an owner and a review cadence, or it rots.

**The email read in §13.1 has no legal sign-off yet.** Building the People screen before
that is settled would be building on an assumption.
