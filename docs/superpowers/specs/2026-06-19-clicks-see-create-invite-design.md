# Clicks — Slice 1: See, Create & Invite (design)

**Status:** Approved design — 2026-06-19. Brainstormed with Carl; pre-implementation. Next step: an implementation plan (writing-plans), then the feature-branch → staging build flow.

This spec sequences a buildable *first slice* of the Clicks arc. It does **not** change the product model — the model is locked in the founding brief (§4–§5), `docs/data-model.md` (§3, §7), and the engineering-locked `docs/v1-ux-spec.md` (§3–§5, §7). Where this spec makes a call, it is a build-sequencing or scope decision within that locked model.

## Table of contents

1. [Context: why now, and what already exists](#1-context)
2. [Scope of this slice](#2-scope)
3. [The end-to-end flow](#3-flow)
4. [Decisions (the calls we locked)](#4-decisions)
5. [Screens](#5-screens)
6. [Backend additions](#6-backend)
7. [The invite + deep-link mechanism](#7-invite)
8. [The cross-Click opt-in crypto flow (the genuinely new part)](#8-crypto)
9. [What we reuse (already built)](#9-reuse)
10. [Non-goals (deliberately deferred)](#10-non-goals)
11. [Testing reality](#11-testing)
12. [Open follow-ups (the rest of the Clicks arc)](#12-followups)
13. [Alignment with the locked specs](#13-alignment)
14. [References](#14-references)

---

## 1. Context: why now, and what already exists {#1-context}

Clicks is further built than it looks. A domain-mapping pass (2026-06-19) found:

- **The model is locked** — not only the founding brief and data-model, but a detailed `v1-ux-spec.md` that already specifies the Click-creation fork, the invite card + link, the join/consent screen (with a 5-second read-back gating "Accept"), the admin approval queue, the Click detail page, and notification copy.
- **The backend is essentially done** — migration `0007_clicks_membership_optin.sql` defines the full RPC family (create_click, create_invite, join_click, propose/accept_capture, set_admin, leave/remove/archive/delete_click, opt_in_person, approve_optin/reject_optin/opt_out_person), plus premises (`0008`), key distribution (`0009`), and approvals/audit (`0011`). `ios/MyClick/Backend/ApiClient.swift` wraps them.
- **The crypto is done and already multi-Click-capable** — `GroupKeyService` implements the Signal-style ratchet (create/distribute, opt-in content-key wrap, fetch-held, decrypt-roster, rotate with forward-only revocation).

What is **missing** is narrower than it sounds, and is exactly this arc:

1. **The read side.** There is no `list_my_clicks` and no member-list read (confirmed absent across all 58 RPCs). The app only works today because `AccountProvisioner.ensureFirstClick` caches the single auto-created "My family" Click id in device-local `AppSettings` (`activeClickID`). A second Click, second device, or returning user with cleared storage has no server discovery path. **This is the structural blocker to any multi-Click UI.**
2. **All the UI.** No Clicks list, create flow, invite/join screens, member view, or approval inbox. The "Clicks" nav chip (`ViewfinderView.swift`) is a "coming soon" placeholder (issue #71).
3. **Multi-Click recognition.** The camera reads exactly one stamped Click; the brief's "union of the photographer's can_capture Clicks filtered by active premises" is unbuilt.

Two honest flags surfaced (recorded here, addressed later — see §12):

- **Forward-immediate revocation is currently aspirational.** Key rotation runs on the admin's device, so a removed member keeps access until that device next runs.
- **The current invite token is forgeable.** `create_invite` returns a stateless base64 `<click_id>.<expiry>` with no signing secret and no invite record.

---

## 2. Scope of this slice {#2-scope}

**In:** an account can create Clicks beyond the auto-minted family one; invite people (two-link invite); invitees join as members; an invitee opts an already-enrolled child into the Click; the admin approves; the child lands in the Click's end-to-end-encrypted roster.

**Success criterion:** create a class Click → invite another parent → they join → they opt their enrolled child in → the admin approves → the child is in the Click's encrypted roster, verifiable in-app and on the backend.

**Out (this slice — see §10):** the camera does not change; no billing / photographer licence / capture grant; no member removal or admin-promotion; no premises map; no web / Universal-Link invite; no bulk/outlier approval polish; no single-use invites.

---

## 3. The end-to-end flow {#3-flow}

Two actors — the admin (you) and an invited parent:

1. **Admin — create the Click** (type: family / school / peer; type presets defaults, name edited inline).
2. **Admin — invite** (the app mints an invite and hands over the two links to share).
3. **Parent — join** (install if needed, tap the join link → a **PENDING** member). *(Realigned — see [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md).)*
4. **Admin — admit the joiner.** Admission is what hands the group key over to the joiner's device (`PROTOCOL.md` §6.2); only after this does the joiner hold the Click's group key and can opt a child in.
5. **Parent — opt a child in** (on the consent screen, toggle which already-enrolled child to bring in → pending; the device recovers the child's content key from the family roster and re-wraps it under this Click's group key — see §8).
6. **Admin — approve** the opt-in.
7. **Result — the child is in the Click's end-to-end-encrypted roster.**

The camera recognising shared kids across Clicks is the *next* slice (multi-Click recognition).

---

## 4. Decisions (the calls we locked) {#4-decisions}

- **D1 — Slice depth = through child-sharing (the data loop).** The slice ends when a shared child is in the Click's roster. The camera recognising across Clicks is a later slice; it stays unchanged here.
- **D2 — Invite = two links.** An App Store download link, plus a `myclick://join?code=<token>` app-link that carries the invite as a parameter. The user installs (if needed) then taps the join link; the app reads the token off the link (the re-tap carries it through install — no third-party deferred-deep-link SDK). The `https` Universal/magic link is a later upgrade of the *same* idea (it needs a hosted file + page; see §12).
- **D3 — The invite is a durable, signed, revocable record** — not the current stateless forgeable token. One **reusable** link with an expiry, that the admin can **revoke**. (A school hands the same link to every parent.) Single-use links are a later option.
- **D4 — Joining mints a PENDING membership; an admin ADMITS the member, and admission distributes the group key** (`PROTOCOL.md` §6.2). *Realignment from the original auto-active decision — see [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md).* The original D4 made a join an immediately-active member with no admit gate; that contradicted the locked protocol, because an auto-joined member would hold **no group key** (the key can only be handed over by an admin's device, riding on the admin-approval step) and would therefore be **crypto-inert** — active in the database but unable to decrypt the roster or wrap a child in. So a join is now a *request*: `join_click` mints `state='pending'`, the admin admits the member, and the admit step is what wraps the current group key for them (the existing `distribute_group_key` path). "Active" therefore always means "keyed." The pending-members read + admit action are IN scope for this slice (see §12).
- **D5 — Child opt-in requires admin approval** (the consent gate). The approval surface is **minimal** — a plain pending list with approve/reject (reusing the built `get_pending_approvals` / `approve_optin` / `reject_optin`). The spec's bulk actions and outlier ("this looks suspicious") flags come later.
- **D6 — Recognition context unchanged.** The camera still recognises the single active (family) Click. No Click-switcher is introduced. Multi-Click union-by-premises recognition is a later slice.

---

## 5. Screens {#5-screens}

Mostly wiring the intent already designed in `v1-ux-spec.md` §3–§5, scoped to this slice:

- **Clicks list** — replaces the "coming soon" chip; lists the account's Clicks (from the new `list_my_clicks`) with a "+" to create one.
- **Create-a-Click** — pick the type (family / school / peer; presets ACL/approval/premises defaults). Per the house rule "never make users fill in blank forms," the Click is **minted immediately with a sensible default name**, then the user lands on its detail and renames inline (dashed-underline, auto-commit). Category is read-only after creation.
- **Click detail** — name (inline-editable), type badge, the member list (from `list_members`), an **Invite** button, the admin's **pending approvals**, and a leave/archive danger zone. *(Deferred: set-admin, remove-member, the photographer capture grant.)*
- **Join screen** — opens from the invite link; shows "*Anna invited you to Greenfield 3B*" (from `peek_invite`); is the consent moment — per-child toggles (default OFF) over the joiner's already-enrolled children, the 5-second read-back gating "Accept," audit-logged per the spec.

House rules apply throughout: monochrome / single-accent (no colour-coding), founder-voice copy, both orientations, fail-loud, no exception-driven happy paths.

---

## 6. Backend additions {#6-backend}

Everything is additive and follows the established "RPC door" pattern (deny-all RLS; enumerated `SECURITY DEFINER` RPCs; predicate-gated; idempotent; `EXECUTE` to `authenticated` only). One additive, idempotent migration.

**New read RPCs (the keystone):**

- `list_my_clicks()` → the caller's memberships: `click_id`, name, category, role (`is_admin`, `can_capture`), membership state. Gate: `auth.uid()`. This replaces the device-local `activeClickID` stamp as the source of truth (the stamp becomes a cache only).
- `list_members(click_id)` → the Click's members with `can_capture` / `is_admin` / state, for the member list. Gate: `is_member`.
- `peek_invite(token)` → the Click name + inviter display, for the join screen preview, **without** joining. Gate: a valid, unexpired, unrevoked invite.

**Durable invite (replaces the stateless token):**

- A durable `invite` table — token hash, `click_id`, `created_by`, `expiry`, `revoked_at` (reusable; `max_uses`/`used_count` reserved for the later single-use option).
- `create_invite(click_id, expiry)` rewritten to mint a signed, durable, server-generated token. Gate: `is_admin`.
- `revoke_invite(token | invite_id)`. Gate: `is_admin`.
- `join_click(token)` updated to validate against the durable record (existence, expiry, not revoked) rather than decoding a forgeable string. Membership is created **`pending`** per the realigned **D4** ([ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md)) — an admin then admits the joiner, and the admit step distributes the group key (`distribute_group_key`). *(The earlier draft created the membership `active`; that contradicted `PROTOCOL.md` §6.2 — see D4.)* A **pending-members read** and an **admit RPC** (which calls `distribute_group_key` for the new member) are added.

**Reused as-is (already built):** `create_click`, `opt_in_person`, `approve_optin`, `reject_optin`, `get_pending_approvals`, the Family-6 key-distribution / content-key-wrap RPCs, and the predicate vocabulary.

---

## 7. The invite + deep-link mechanism {#7-invite}

- The admin's **Invite** action calls `create_invite` and produces two shareable links: the App Store link, and `myclick://join?code=<token>`.
- iOS handles `myclick://join?code=…` via the existing `onOpenURL` path (already used for the magic-link auth callback). The handler parses the token, calls `peek_invite` to render the join screen, then `join_click` on Accept.
- The custom-scheme link does nothing before the app is installed — which is fine, because the two-link framing tells a new user to install first, then tap the join link. **Known caveat:** some messaging apps do not make `myclick://` links tappable (they only auto-linkify `http(s)`), so the join link may arrive as plain text in those apps. This is the main reason the `https` Universal-Link form is more robust — and the reason it is the planned upgrade (§12), not the v1 mechanism.

---

## 8. The cross-Click opt-in crypto flow (the genuinely new part) {#8-crypto}

> **Corrected — see [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md).** The original version of this section assumed the guardian already holds *both* the child's content key and the target Click's group key. Neither is automatic: the group key is only held **after admin admission** (`PROTOCOL.md` §6.2), and the child's content key is **not** in memory (the child was enrolled in a past session) — it is recovered on-device from the guardian's family-Click roster. The corrected flow is below.

Everything else in this slice is UI + read RPCs over built rails. The one genuinely new piece is **opting a child into a Click whose admin is someone else** — until now, opt-in has only ever happened for the *family* Click, where the same account is both guardian and admin, so `EnrolmentBackendWriter` does opt-in → approve → group-wrap inline.

The corrected flow, with the two missing pieces supplied:

- **(a) The guardian holds the target Click's group key only AFTER admin admission** (`PROTOCOL.md` §6.2). Per [D4](#4-decisions) (realigned), a joiner is `pending` until an admin admits them; the admit step is what wraps the group key for the guardian's device. So the guardian cannot wrap anything into the target Click until they have been admitted. This gates the whole opt-in on post-admission key possession.
- **(b) The child's content key is recovered on-device, not handed over in memory.** The child was enrolled in a *past* session, so its content key is not sitting in memory. The guardian recovers it from **their own family-Click roster**: every enrolled child is opted into the family Click, the guardian is that Click's admin and holds its group key, so the guardian **unwraps the child's content key from the family group-wrap** (the content-key indirection of `PROTOCOL.md` §6.3 — the content key is recoverable by the owner) and then **re-wraps it under the target Click's group key**.
- **(c) The guardian opts-in (pending) + wraps, after admission.** Once admitted (a), the guardian's device performs `opt_in_person` (state `pending`) **and** `put_content_key_wraps([group])` — the re-wrap from (b) — in one pass.
- **(d) A separate admin approves (no auto-approve).** Because guardian ≠ admin in the cross-Click case (unlike the family case), the admin's `approve_optin` is a genuine consent gate held by someone else; there is no inline auto-approve.

The wrap sits dormant until approval: `fetch_roster_ciphertext` only returns **approved** opt-ins, so a pending child is invisible to the roster. **The admin's `approve_optin` simply flips visibility** — the wrap already exists, so no further device action is needed and the child appears in the roster on the next roster fetch. This preserves the "approval flips visibility, no fragile post-approval round-trip" property: there is no "admin approved → now the guardian's phone must come back online and wrap" dependency, because the wrap was already written at opt-in time (c). A rejected/opted-out child's group wrap is cleaned up (mirror `opt_out_person`, which already deletes the group content-key wraps).

---

## 9. What we reuse (already built) {#9-reuse}

- **RPCs:** `create_click`, `opt_in_person`, `approve_optin`, `reject_optin`, `get_pending_approvals`, plus the Family-6 crypto-port RPCs (`distribute_group_key`, `put_content_key_wraps`, `fetch_my_group_key_wraps`, `fetch_roster_ciphertext`) and the predicate vocabulary.
- **Client:** `ApiClient.swift` wrappers for the above; `GroupKeyService` (the ratchet); `onOpenURL` deep-link plumbing; `RosterStore` for the joiner's local persons (to populate the per-child opt-in toggles).
- **The recognition pipeline is untouched** (D6).

---

## 10. Non-goals (deliberately deferred) {#10-non-goals}

- The camera recognising shared kids across Clicks (multi-Click union-by-premises) — the next slice.
- Billing / photographer licences / the two-sided capture grant (Slice 7).
- Member removal, admin-promotion, the full member-management surface.
- Premises (the map-polygon editor) — Slice 5.
- The `https` Universal-Link / web landing / OG-card invite.
- Bulk approve/reject and outlier flags; single-use invites.

*Now IN scope (realigned — see [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md)): the admin-admits-members + key-distribution flow. Previously listed here as deferred under the auto-join (D4) decision; the protocol (`PROTOCOL.md` §6.2) requires admission to distribute the group key, so the pending-members read + admit action + `distribute_group_key`-on-admit are part of this slice's build, not a later refinement.*

---

## 11. Testing reality {#11-testing}

A *true* cross-person test (a different parent, on a different phone, opting their child in) needs a **second real device** — the simulator has no Secure Enclave or camera, so it cannot do the enrolment/crypto half (the software identity key cannot unwrap a device-Enclave-wrapped group key). Plan: prove the UI, the read RPCs, the invite/join, and the single-account paths on the phone + a sim; prove the full cross-device opt-in → approve → roster handshake on a real second device (TestFlight) when available. See `project_two_user_test_rig`.

---

## 12. Open follow-ups (the rest of the Clicks arc) {#12-followups}

In rough order:

- **④ already partly here** — the cross-Click opt-in + minimal approval ships in this slice; the *polished* approval queue (bulk, outlier flags) is later.
- **⑤ Multi-Click recognition** — the union-of-can_capture-Clicks-by-active-premises recognition context; decrypt across N group keys; viewfinder active-Clicks chip; post-shutter per-capture exclusion.
- **Premises (Slice 5)** — the map-polygon editor + read RPCs + the on-device point-in-polygon active gate that ⑤ depends on.
- **Billing (Slice 7)** — photographer licences and the two-sided capture grant (where `accept_capture` is the billing moment).
- **Invite upgrade** — the `https` Universal Link + AASA file + a minimal web landing (Vercel) + the OG preview card, replacing the app-link form without changing the model.
- ~~**Admin-admits-members**~~ — **moved INTO this slice** (realigned — see [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md)). The `pending` membership gate + pending-join read + admit UI are no longer a deferred school-Clicks refinement: the protocol (`PROTOCOL.md` §6.2) requires admission to distribute the group key, so an auto-joined member would be crypto-inert. The admit step now also runs `distribute_group_key` for the new member.
- **Single-use invites** — activate `max_uses` / `used_count`.
- **Revocation completeness (privacy hardening)** — make forward-immediate revocation reliable rather than admin-device-best-effort (a server rotation-needed flag/queue). Resolves the brand-promise gap noted in §1.
- **Retire the stateless token everywhere** — once the durable invite lands, ensure no path still trusts a forgeable token.

---

## 13. Alignment with the locked specs {#13-alignment}

- **No model change.** "Two joins, not three flags" (membership carries `can_capture`/`is_admin`; enrolment is derived from an approved opt-in) is preserved.
- **`v1-ux-spec.md`** — the create fork, the join screen as the consent moment + 5-second read-back, and the Click detail page are honoured; deferred surfaces (bulk approval, outlier flags, premises wizard, danger-zone depth) are explicitly out of this slice.
- **House rules** (CLAUDE.md) — mint-with-default + inline rename (no blank forms), monochrome, founder voice, fail-loud, no direct DB access (RPC door), both orientations.

---

## 14. References {#14-references}

- `docs/myClick_founding_brief.md` §4–§5 (Clicks as the universal primitive; schools as a first-class user).
- `docs/data-model.md` §3.3 (two-joins refinement), §7.4–§7.9 (RPC families 3–8).
- `docs/v1-ux-spec.md` §3 (onboarding + Click-creation fork), §4 (invite & join flow), §5 (admin surfaces).
- `supabase/migrations/0007_clicks_membership_optin.sql` (Click/membership/opt-in writes; the stateless-invite assumption at ~:104).
- `supabase/migrations/0009_key_distribution.sql` (Family-6 crypto-port: distribute/rotate/fetch + roster ciphertext).
- `ios/MyClick/Backend/ApiClient.swift`, `AccountProvisioner.swift` (`activeClickID` stamp), `Crypto/GroupKeyService.swift`, `Viewfinder/ViewfinderView.swift` (the #71 placeholder chip).
- Domain map: workflow `clicks-domain-map` (2026-06-19).
