# ADR 0058 — An addressed invitation is not a bearer token, and a photographer's Flow is their own

*Status: Accepted (2026-08-09). **Amended 2026-08-13 (A20):** invitation starts the journey for addresses with no account; `no_account_yet` retired; invitation email hung on the invitation row.*

*Status note retained from:* Accepted (2026-08-09). **AMENDED 2026-08-13 by A22/A23 (Organisation console wave, PR #1155 / `feat/org-console-a23-a24`) — §2.2 IS REVERSED.** The 2026-08-09 text kept the unaddressed Organisation **cohort join link** as a deliberate bearer credential for the forwarding case. That is retired: Organisation invitations are addressed-only; `create_organisation_invitation` and `list_organisation_invitations` raise fail-loud; migration `0123` revoked every live unaddressed invitation. The addressed-invitation design in §2.1 / §2.3 / §2.4 is unchanged. See §2.2.* Two changes land together because one console wave triggered both. **First**, an organisation invitation may now name the address it was sent to. When it does it stops being a bearer credential: `accept_organisation_invitation` refuses it unless the caller's own GoTrue-confirmed address matches, so forwarding the link achieves nothing, and a join on one records the address with provenance `confirmed` rather than [ADR-0057](0057-organisation-records-a-members-contact-address.md)'s weaker `snapshot`. **Second**, [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.3's 2026-08-09 amendment is implemented: each photographer's 200 GB is metered to their own account, the organisation pools only the prepaid Flow Expansion Pack as a single global balance drawn first-come, and exhaustion, the warnings, the grace window and the publishing pause all run per photographer. Neither change moves any key, any ciphertext or any boundary; there is no `PROTOCOL.md` change. **Three consequences are recorded here rather than discovered later:** the organisation surface now reads `auth.users` in a second place, which falsifies a claim [ADR-0057](0057-organisation-records-a-members-contact-address.md) §10 enumerated; the bulk invite is an account-existence oracle for an organisation admin; and per-photographer grace multiplies the unfunded Flow exposure a school can accrue by the number of photographers it has. Retention of `addressee_email` is **owed**, not paid.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 An addressed invitation is not a bearer token](#21-an-addressed-invitation-is-not-a-bearer-token)
   - [2.2 Organisation cohort join links are retired](#22-organisation-cohort-join-links-are-retired)
   - [2.3 We invite only addresses that already hold an account](#23-we-invite-only-addresses-that-already-hold-an-account)
   - [2.4 The joining status is derived, never stored](#24-the-joining-status-is-derived-never-stored)
   - [2.5 A photographer's Flow allowance is their own](#25-a-photographers-flow-allowance-is-their-own)
   - [2.6 Seat changes are requested, not bought](#26-seat-changes-are-requested-not-bought)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Consequences](#4-consequences)
5. [What is deliberately not built](#5-what-is-deliberately-not-built)
6. [Relates to](#6-relates-to)

---

## 1. Context

Two things were half-built and one was wrong.

**Half-built.** The register recorded on 2026-08-06 that an addressed invitation should stop being a bearer token. `accept_organisation_invitation`'s own header has carried the design since: *when the invitation carries an addressee and the caller proved control of it, write that address with provenance `confirmed`; otherwise fall through*. Migration `0112` shipped the `organisation_contact_provenance` enum with a `confirmed` value that nothing wrote. The column existed; the invitation did not.

**Wrong.** [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.3 was amended on 2026-08-09 (commit `d0fa80d1`) so that an Organisation pools only the prepaid Flow Expansion Pack, and each photographer's 200 GB belongs to the account holding the seat. The shipped code did the opposite: `_flow_debit` rolled every organisation photographer's bytes into one `organisation_flow_period` row, `_organisation_flow_bundled_gb` returned assigned-seats × 200 as one organisation allowance, `get_organisation_flow_pool` returned one row for the whole school, and `_organisation_flow_reconcile_exhaustion` stamped one `exhausted_at` for everybody. One teacher shooting a gala could pause every colleague.

Both surface in the same place: the Organisation console's Members table, which is being rebuilt to show one row per person with their seat as a column and their own Flow position beside it. A screen that shows a per-photographer bar over a per-organisation number would be a lie rendered in good faith.

## 2. Decision

### 2.1 An addressed invitation is not a bearer token

`organisation_invitation` gains one nullable column, `addressee_email`, in the same normal form as `organisation_membership.contact_email` (`0112`). When it is set:

- the invitation is forced single-use, enforced by a table CHECK rather than only by the minting function;
- `accept_organisation_invitation` resolves the caller's confirmed address through `_organisation_contact_email` and refuses unless it matches;
- the refusal is placed **after** the locked liveness re-read and **before** the `used_count` increment, so a wrong person presenting a forwarded link burns nothing;
- the refusal **never echoes the addressee**. Echoing the caller's own address tells them nothing they did not know; echoing the addressee would tell any link-holder which address was invited, which is precisely the forwarding resistance being bought.

The proof of address control is GoTrue's own `email_confirmed_at`, the same one `_organisation_contact_email` already demands, so the read and the write surfaces cannot come to disagree about which addresses are usable.

A successful addressed accept records `contact_email_provenance = 'confirmed'`. That is the provenance write the accept function's header predicted for an addressed token — no second column, no parallel write path, no backfill.

### 2.2 Organisation cohort join links are retired

**Supersedes the 2026-08-09 decision in this section** (was: "The cohort link stays, and moves behind a disclosure"). Amended 2026-08-13 by A22, folded into the A23/A24 Organisation console wave.

An unaddressed Organisation invitation named nobody, **was** a bearer credential, and could be reusable. The register and this ADR kept it deliberately for the forwarding case — a class rep passing it on, a school newsletter. That posture is withdrawn for Organisations:

- **Minting is dead.** `create_organisation_invitation` always raises fail-loud (`feature_not_supported`): *"Organisation cohort join links are retired; invite by address via `invite_organisation_members_by_email`"*. The signature is kept so a stale client gets that sentence rather than "function does not exist".
- **Listing is dead.** `list_organisation_invitations` always raises the same way. An empty list would look like "you have no links"; a raise is honest. Addressed invitations are people and come back on `list_organisation_member_rows` beside the members they will become.
- **Live cohort links are revoked.** Migration `0123` sets `revoked_at` on every live unaddressed invitation (`addressee_email is null`, not yet revoked/expired/exhausted). Addressed invitations are untouched. The revoke is idempotent on re-apply.
- **Accept still works for addressed tokens.** `accept_organisation_invitation` / `peek_organisation_invitation` remain; only the unaddressed mint/list path is retired. Click open-invite links are a different surface and are not in scope here.

The cost accepted on 2026-08-09 for addressed invitations still stands: forwarding to a colleague no longer works, and a typo burns the invitation. What is no longer true is that an Organisation has a second, bearer path for the forwarding case. Provenance on join is therefore only the addressed path's `confirmed` write (or [ADR-0057](0057-organisation-records-a-members-contact-address.md)'s snapshot backfill for members who joined before addressed invites existed) — there is no longer a console choice that deliberately mints a weaker provenance.

### 2.3 An invitation starts the journey — including for addresses with no account yet

*Amended 2026-08-13 by A20.* Migration 0105 already said an organisation invitee does **not** need an existing account. The 2026-08-09 text of this section refused those addresses (`no_account_yet`) because there was no email rail and no landing page. Both now exist.

`invite_organisation_members_by_email` takes an array of up to 200 addresses and returns one row per address, in input order, with a closed outcome word: `invited`, `already_a_member`, `previously_removed`, `already_invited`, `duplicate_in_request`, `not_an_address`. **`no_account_yet` is retired.** A bare address mints an addressed invitation; the Members row stands as `awaiting_email_verification`; the invitation email is hung on `organisation_invitation` itself (not `account_notice_delivery`, which keys on an account that may not exist) and drained through Resend ([ADR-0056](0056-transactional-email-through-resend-a-named-sub-processor.md)). The link is `https://myclick.camera/org-invite?invite=<id>` — not Click `/join`. Accept works on that page and in iOS; `console?invite=` remains for existing console sessions. The email carries **no** one-tap sign-in credential (register decision 4).

**It still sends the good ones.** Every per-address refusal is a returned row, never a raise. Active and previously-removed members are still refused. The account-existence oracle that `no_account_yet` was (§4) dies with it.

### 2.4 The joining status is derived, never stored

Migration `0114` adds an addressee column and **no status column**. Every state in the ladder except the addressee itself is derivable from columns that already exist, and a stored status is a second copy of a fact — the same instinct that gave the signup trial no expiry column ([ADR-0042](0042-flow-pricing-photographer-metered.md)) and the contact snapshot no refresh path ([ADR-0057](0057-organisation-records-a-members-contact-address.md) §3).

The status is a **closed server-side vocabulary** returned by `list_organisation_member_rows` — `awaiting_email_verification` (A20; was `invited`), `invitation_expired`, `invitation_cancelled`, `active`, `removed` — exactly the pattern `0112` established with `contact_email_status`, and for the same reason: `escapeHtml(null)` renders a silently blank cell, so a state inferred in the browser is a no-silent-fallback violation.

No `'invited'` value is added to `organisation_member_state`. `0104`'s reasoning survives the change: an addressed invitation names an **address**, not an **account**, and `organisation_membership.account_id` demands an account that may not exist yet.

**Two states in the drawn ladder are deliberately narrower than drawn, and both are reported rather than quietly dropped.**

- *"Address confirmed"* is not a durable state. The proof and the bind are one atomic RPC, so a confirmed-but-not-joined row is reachable only by a crash between two calls and would last milliseconds. The durable record that the address was **proven** is `contact_email_provenance = 'confirmed'` on the live membership row.
- *"Awaiting first sign-in"* is a **flag on active**, not a stage before it. The honest proxy is `account.identity_public_key is null`, which means no device has ever provisioned crypto — and a marketing officer who only ever uses the console is permanently null, so a status word saying "awaiting first sign-in" would be a permanent lie about her. `list_organisation_member_rows` returns both `member_status` and `has_identity_key`, and the console renders the word plus a sub-line.

### 2.5 A photographer's Flow allowance is their own

[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.3 as amended, implemented:

- **This is a re-route, not a second ledger.** `public.flow_usage_period` has metered publishers per account since `0076_flow_delivery_meter.sql`. Migration `0113` gives those rows the three facts they never carried — an organisation attribution, a bundle, and the two crossing instants — and `_flow_debit` writes there always. There is still exactly one accumulator.
- **The bundle is a maximum over the applicable licences, not a sum** (*corrected 2026-08-12; it shipped as a strict precedence ladder*). `_flow_bundled_gb` is now a one-line wrapper over `_flow_bundle_grant`, which takes the **largest** of: a paid photographer seat assigned to the account, a paid photographer licence it owns and has not handed out, and a `free_personal` signup trial while its window is open. A plain row count would have given **every** organisation photographer 400 GB, because `create_account` mints a `free_personal` photographer licence for every account at signup and an organisation photographer therefore holds two photographer licences — a maximum still cannot exceed 200, so the bound the ladder existed for is kept. What the ladder got **wrong** is that it let a paid seat win outright even when that seat had nothing left to give, which would leave somebody handed a spent seat worse off than somebody handed no seat at all. Ties go to the paid licence, so a fresh seat beside an open trial is not left looking unspent. The owner-held arm, which used to **sum** across a personal subscription's unhanded-out inventory, is capped at one licence for the same reason: counting inventory as allowance is the abuse the seat rule closes, one level down.
- **And a licence funds 200 GB per calendar month IN TOTAL, however many accounts hold it** (founder decision 2026-08-12, the second correction of that day; [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.3 carries the decision, its cost and four decided edges). An account's allowance is the largest **remaining share** of any one applicable licence, where a licence's remaining share is 200 GB less what it has already granted to **other** accounts that month. Reassigning a seat mid-month does not re-fund it: the new holder inherits the remainder, which in practice is nothing, because a grant is all-or-nothing of what is left at the moment the holder first publishes. Two photographers publishing in one month cost two seats. **Still no second ledger** — `flow_usage_period.funding_licence_id` (migration `0122`) stores no quantity, only WHICH licence justified the allowance the row already carries, written once and frozen on the same `coalesce` idiom as `organisation_id`, by **both** writers of `bundled_gb`. A licence's spend is recomputed by summing rows that already exist, so nothing is incremented by a delivery, a retry cannot double-apply it, and no stored total can go stale. `bytes_used` remains the only accumulator. **The monotonic floor of the earlier correction that day is untouched:** an allowance already granted is never taken back — the seat's remainder is `200 −` grants already made, no grant is ever unmade, so it is monotone non-increasing and cannot lower a row already standing at 200.
- **The pack is a single global balance, decomposed into disjoint prefix shares** ordered by first overflow, so "whoever overflows first draws first" is arithmetic rather than a convention and the same gigabyte can never be handed to two photographers. A cap was considered and rejected in the founder decision: it would require an administrator to predict a sports day, and a wrong guess stops a photographer mid-event.
- **Exhaustion is stamped per photographer**, and `publish_stream_blob`'s refusal names the photographer rather than the school. A colleague publishing alongside an exhausted photographer is unaffected.
- **`exhausted_at` is stamped only on organisation-attributed rows**, so a personal publisher is never paused. The amendment's stated scope is the organisation case, and switching the personal pause on would pause the entire existing beta the moment anybody crossed 200 GB. Turning it on later is one predicate plus a founder decision.

`get_organisation_flow_pool`, `_organisation_flow_bundled_gb` and `_organisation_flow_admits_publish` are dropped: every quantity they returned was an organisation allowance or an organisation exhaustion that no longer exists. `organisation_flow_period` keeps its rows — it holds real billing data written by shipped code — but stops being read or written, and its comments say so.

**`get_organisation_dashboard` deliberately returns no summed allowance.** `Σ bundled_gb` across photographers is not an allowance, because no photographer may spend another's share of it, and rendering that sum as a denominator would recreate in the browser exactly the pooled reading the amendment reverses.

### 2.6 Seat changes are requested, not bought

`organisation_seat_change_request` records what an administrator asked for. It has no money column, no currency and no price, because there is no payment rail for an Organisation and this table must not imply one. The console button reads **"Request these changes"** and must never read Buy, Pay, Purchase or Checkout.

Seat figures are **absolute targets**, floored per product at the number currently handed out — choosing whose seat to take away is not a stepper's decision. The pack figure is a top-up **amount**, because a pack rolls over and cannot be reduced. `settle_organisation_seat_change_request` is granted to nobody, exactly like `credit_organisation_flow_pack`.

## 3. Alternatives considered and rejected

- **A stored `joining_status` column.** Rejected: a second copy of a derivable fact. See §2.4.
- **A partial UNIQUE index on `(organisation_id, addressee_email)`.** Impossible as wanted and wrong as possible: a predicate including `expiry >= now()` is not `IMMUTABLE` and Postgres refuses it, and one omitting expiry would block re-inviting after an expiry — the commonest legitimate second invitation. The duplicate check is serialised by the organisation row lock instead.
- **An `addressee_account_id` column.** Rejected: a second identity carrier the accept guard must not use anyway, because proving control of the address is the security property.
- **Letting `accept_organisation_invitation` create the missing account.** Rejected: `create_account` mints the `free_personal` signup trial and its own header calls that a billing-critical write. One provisioning entry point; a legible sentence when it has not been used.
- **Order-free symmetric pack shares.** Rejected on arithmetic. A 20 GB pack with two photographers each 15 GB over pauses **both** and leaves 10 GB unspendable, which is strictly harsher than the ADR and contradicts "whoever overflows first draws first" verbatim.
- **Seat seniority (`licence.created_at`) as the pack-priority key.** Free — no new column — but it means "the longest-serving photographer draws first", which is not what the ADR says.
- **Renaming `_organisation_flow_grace_window` to `_flow_grace_window`.** The name now under-describes what it clocks. Rejected for this wave: a drop-and-create, three call sites and a `config.toml` regeneration for zero behaviour. The comment tracks the code; the rename stays cheap.

## 4. Consequences

- **The organisation surface now reads `auth.users` in TWO places, and the enumeration in [ADR-0057](0057-organisation-records-a-members-contact-address.md) §10 is falsified.** `_organisation_account_for_address` is the second. `0112`'s header claims `_organisation_contact_email` is "THE ONLY PLACE"; that claim is now false and both must be corrected. §10's own instruction was that the next posture-cracking change should start from a fresh sweep rather than a remembered list — this is that change, and the sweep is owed: re-grep `main` for *no contact PII*, *no email column*, *no roster*, *no contact store*.
- ~~**`no_account_yet` is an account-existence oracle.**~~ **Superseded 2026-08-13 by A20.** Bare addresses are invited; the refusal word is gone, so the mint path no longer discloses account existence.
- **Retention of `addressee_email` is unbounded, and is OWED.** Nothing deletes invitations and no sweep nulls the column. The exposure is bounded meanwhile by a 14-day default expiry. The sweep needs a cron job, which could not be verified in the session that wrote this.
- **Per-photographer grace multiplies the unfunded exposure, and [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §4 does not currently mention it.** The pause refuses only *new* publishes, only seven days after exhaustion, while `_flow_debit` keeps rolling in delivery bytes for already-published photos with no allowance check. Under organisation pooling that excess accrued behind **one** grace window; per photographer it accrues behind **N concurrent** ones, so a seven-photographer school can run up roughly seven times the unfunded excess before anything stops. It is never materialised as a negative number — `balance_gb >= 0` is a CHECK, no delivery decrements it, and every derived read is floored — and it is written off at the next credit by the settle-and-re-anchor rule. It is a real widening this amendment causes.
- **Migration `0113` re-anchors every existing Flow pack's `charged_from` to the current period.** Backfilled historical rows carry `bundled_gb = 0` and would otherwise read as pure overflow against a live pack. The model changed; the drawdown window restarts at the change. Balances are not touched and each affected pack is named in an apply-log notice. This is the riskiest line in the migration and is commented as such.
- **[ADR-0057](0057-organisation-records-a-members-contact-address.md) §8's debt gets larger and is not paid.** `confirmed` addresses will now be held for people whose only surface is this console, and a plain member still has no way to see or erase what an Organisation holds for them. §8 says the read is the cheaper debt and should ship first.
- **An existing member who joined by an unaddressed (cohort) link before A22 cannot be upgraded to `confirmed` in place.** `accept_organisation_invitation` short-circuits on an already-active member before the bind, and `0112`'s ratchet refuses an in-place edit of the three contact columns. Both the accept header and [ADR-0057](0057-organisation-records-a-members-contact-address.md) §5 name that a **named exception belonging in its own ADR**. Their addresses read "Recorded from the account", which is true. New joins cannot take that path: cohort minting is retired (§2.2).

## 5. What is deliberately not built

- ~~**The invitation email.**~~ **Superseded 2026-08-13 by A20.** Delivery state hangs on `organisation_invitation` (`email_state` …, migration `0125`); `claim_organisation_invitation_emails` / `mark_organisation_invitation_email` / `send-organisation-invitations` drain it through Resend. **Still owed:** nothing in the repo ingests a Resend bounce, so a syntactically valid wrong address can still bounce asynchronously without telling the administrator.
- **A web account bootstrap.** `supabase/config.toml` has no `[auth]` block at all, so the whole GoTrue surface is dashboard-managed; one load-bearing assumption (that GoTrue stamps `email_confirmed_at` on a first successful `verifyOtp` signup) is untested; and `create_account` would burn a parent's 30-day signup trial before they ever installed the app, which is a founder decision rather than an implementation detail.
- **A held licence.** ~~A licence assigned before a member is active would need either a licence-level reservation — which makes "spare" a join and touches every seat writer — or a second copy of `sponsor_stream_seat`'s precedence logic. In a wave where no invitation is even emailed, neither is worth it. An invitation row's licence cell reads "None - set one once they join" and is not a control, which is true. The smallest honest path later is `licence.held_for_invitation_id` plus one `_seat_is_spare` helper.~~
  **Superseded 2026-08-12 by migration `0117_organisation_reservable_seat`,** which built exactly the path this bullet described as "later": `licence.held_for_invitation_id`, one `_seat_is_spare` helper, and `_take_spare_seat` shared by both seat controls. The deferral no longer holds and the invitation row's licence cell **is** a control — a three-state None / Streaming / Photographer menu, the same shape the member row carries. `0117`'s own header names this reversal; this bullet is the other half of it, amended here because the feature that triggers a documentation change owns that change.
- **A retention sweep** nulling `addressee_email` on dead invitations. Recorded as owed above.
- **Any payment rail, invoice, price or currency.** See §2.6.

## 6. Relates to

- **[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.3** — amended 2026-08-09 so the Organisation pools only the prepaid pack. This ADR is that amendment landing in code, and §4's *"a per-member Flow reading becomes a console requirement, not a nicety"* is what `list_organisation_member_rows` answers.
- **[ADR-0042](0042-flow-pricing-photographer-metered.md) §2.5** — the warning-grace-pause ladder, which now reads the same inside an Organisation as outside one. §2.2's 200 GB is what `_flow_bundled_gb` returns — and §2.2 attaches it to **the licence**, which is what the correction of 2026-08-12 puts back: `_flow_bundled_gb` returns that licence's remaining share for the calendar month, not a flat 200 for whoever holds the seat today.
- **[ADR-0057](0057-organisation-records-a-members-contact-address.md)** — the recorded address, its provenance enum, and the erasure posture. This ADR writes the `confirmed` value that ADR shipped unused, and falsifies §10's enumeration. Its §10 "unaddressed cohort link remains" consequence is amended by §2.2's 2026-08-13 retirement.
- **[ADR-0050](0050-canonical-function-files-one-file-per-function.md)** — canonical function files. Every function here is edited in place; the migrations own only tables, columns, indexes, backfills and the three drops that a return-type change requires. A22's fail-loud bodies for `create_organisation_invitation` / `list_organisation_invitations` land the same way; migration `0123` owns the one-shot revoke of live unaddressed invitations.
- **[ADR-0046](0046-school-admin-verified-email-exception.md) §2.2** — an unconfirmed address resolves to nothing. Both `_organisation_contact_email` and the new `_organisation_account_for_address` enforce it, in opposite directions.
- **[organisation-portal-requirements-register.md §6.1](../organisation-portal-requirements-register.md#61-invite-by-email)** — register decision 3 (addressed invitation stops being a bearer token); the "cohort link remains" half is amended 2026-08-13 to match §2.2.
