# Drill-down notifications — design spec

*Status: design resolved (2026-06-22). A badge means "an action you owe." It propagates **up** the navigation hierarchy and guides the user **down** to a single, deliberate, terminal tap. Two action families feed it: server-side **social** actions on the Clicks you admin, and local **Light Table** captures sitting un-resolved on-device. This spec documents the resolved v1 design (in-app drill-down + a locally-set app-icon badge, no push) and names the v2 backlog (APNs push, accept-capture, deep-link jump, realtime). The one protocol/data-flow addition — a server-blind `my_actionable_counts()` read RPC — is specified in §5. Grounds in [ADR-0005](../../adr/0005-capture-on-disk-posture.md) (capture-on-disk posture), [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md) (admin-admission), and the data model's RPC surface.*

## Table of contents

1. [Overview and motivation](#1-overview-and-motivation)
2. [The two badge families](#2-the-two-badge-families)
3. [The app-icon badge: one number, two in-app badges](#3-the-app-icon-badge-one-number-two-in-app-badges)
4. [Phasing: v1 in-app, v2 push](#4-phasing-v1-in-app-v2-push)
5. [The `my_actionable_counts()` server-blind RPC](#5-the-my_actionable_counts-server-blind-rpc)
6. [The drill-down: light the path](#6-the-drill-down-light-the-path)
7. [Clear semantics: a badge decrements only on resolution](#7-clear-semantics-a-badge-decrements-only-on-resolution)
8. [Freshness: when the count is recomputed](#8-freshness-when-the-count-is-recomputed)
9. [Offline: last-known, visibly stale, never a false zero](#9-offline-last-known-visibly-stale-never-a-false-zero)
10. [Multi-account: one device-global number, the active account's count](#10-multi-account-one-device-global-number-the-active-accounts-count)
11. [Privacy posture](#11-privacy-posture)
12. [Out of scope for v1 / v2 backlog](#12-out-of-scope-for-v1--v2-backlog)

## 1. Overview and motivation

myClick runs on **two-sided actions**. Almost nothing important happens on one person's say-so. An admin proposes membership and the joiner accepts; a member proposes a child's opt-in and a separate admin approves; the camera captures a photo and the photographer decides, by hand, whether it develops or gets shredded. Every one of these is a deliberate decision that the product refuses to make on the user's behalf — admitting a member hands over a group key (a biometric-consent decision, [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md)), and developing a photo crosses the irreversible leak boundary (writing to Apple Photos, which syncs to iCloud and cannot be pulled back).

The cost of two-sided actions is that **work piles up out of sight**. A pending admission sits on a Click detail screen the admin may not open for days. A photo sits on the Light Table, an encrypted scratch artifact, waiting to be resolved. The user has no way of knowing, from the app's home, that anything is owed.

A badge fixes that. The rule is narrow and honest: **a badge means an action you owe — something only you can resolve, that is still un-resolved.** It is not a "new activity" feed and not a marketing nudge. It does not light up because something happened; it lights up because something is *waiting on you*, and it goes dark the moment you deal with it. The badge then guides you down the navigation hierarchy to the exact row and the exact action — but it never takes the action for you.

This design fits myClick's grain in three ways:

- **It surfaces owed work, not noise.** The two families it covers (§2) are precisely the places where a deliberate decision is required and the decision can sit unseen.
- **It respects the leak boundary.** Un-resolved Light Table captures are privacy-relevant encrypted scratch ([ADR-0005](../../adr/0005-capture-on-disk-posture.md), and the develop-is-the-leak-boundary principle). Clearing the Light Table is not busywork — it is reconciling on-device encrypted originals down toward empty. The badge makes that visible, which is *why it is a feature and not noise*.
- **It stays server-blind.** The social count is a number the server already structurally knows (how many opt-ins are pending in a Click). Reading that number leaks no name and no biometric (§5, §11).

## 2. The two badge families

A badge can mean one of two things. They are kept distinct everywhere they can be (§3), because they differ enormously in weight and in frequency.

### 2.1 Social (server-side) — actions on Clicks you admin

The social family covers the admin-side approvals that the protocol requires a human to make. It surfaces **under the Clicks nav button**. Two action types:

- **Pending member admissions.** A person has joined a Click in `pending` state and is waiting for an admin to admit them. Reads via `list_pending_members`; the terminal action is `admit_member` (admit) or its decline counterpart. Admission is weighty: per [ADR-0011](../../adr/0011-click-membership-key-distribution-rides-on-admin-admission.md), admitting a member is what *distributes the group key* — "active" means "keyed." An auto-join would leave the member crypto-inert, so admission is deliberately a human admin step, and it is exactly the kind of owed action a badge should surface.
- **Pending opt-in approvals.** A guardian has opted a child into a Click (writing the content-key wrap at opt-in time) and a separate admin must approve. Reads via `get_pending_approvals`; the terminal action is `approve_optin` (a pure pending→approved state-flip) or reject. This is a biometric-consent decision: approval is what makes the already-wrapped child visible in the Click's recognition roster.

Only an **admin** of a Click ever owes these. A member who is not an admin owes nothing here and sees no social badge for that Click.

### 2.2 Light Table (local, on-device) — captures awaiting develop-or-shred

The Light Table family covers every captured photo sitting un-resolved on the Light Table. It surfaces **under the Light Table / pocket affordance**. The terminal action is **develop or shred**:

- **Develop** writes the obscured photo to Apple Photos — the irreversible leak boundary. It is gated and deliberate by design.
- **Shred** crypto-shreds the encrypted scratch original (discard the per-file key, not a plain delete — [ADR-0005](../../adr/0005-capture-on-disk-posture.md)).

Un-resolved captures are not just a to-do list; they are **privacy-relevant encrypted scratch**. The capture-on-disk posture holds these originals as `NSFileProtectionComplete` encrypted scratch in the app container, tracked in a durable review-set journal reconciled toward empty. A photo on the Light Table is exactly one of these journalled originals that has not yet been developed-or-shredded. **Clearing the Light Table is reconciling that set down to empty.** That is why the count is a feature, not clutter: the badge is the visible face of "you have un-obscured encrypted originals still on this device, and only you can resolve them."

### 2.3 Deferred from the families (v2)

- **Accept-capture.** The two-sided `can_capture` propose/accept grant (an admin proposes capture rights, the member must explicitly accept — a biometric-processing consent) joins the social family **once that UI exists**. It is omitted from v1 only because the accept-capture surface is not yet built, not because it doesn't belong.
- **Purely-informational notices.** "Your request was approved," "you were added to a Click," and similar read-only confirmations are **out of v1 entirely**. A badge means an action you *owe*. A notice you can only acknowledge is not an owed action; surfacing it as a badge would dilute the rule and train the user to ignore badges. (If informational notices are ever wanted, they get their own non-badge channel.)

## 3. The app-icon badge: one number, two in-app badges

iOS gives an app exactly **one** integer for its Home-Screen icon badge, device-global. We cannot show two numbers there. So:

- **The app-icon badge is the sum of both families** — pending social actions plus un-resolved Light Table captures — as a single integer. This is the iOS constraint, met honestly: the icon says "you owe N things," summed.
- **In-app, the two families are split into separate badges.** The Clicks nav button carries the social count; the Light Table / pocket affordance carries the capture count. They are never merged in-app.

The split matters because of weight and frequency. Light Table captures are frequent and arrive in bursts — a parent at a sports day can stack a dozen in a minute. Social actions are **rare and weighty** — admitting a member, approving a child into a biometric roster. If the two shared one in-app badge, the rare social item would routinely hide behind a pile of photos: "12" on a single badge reads as "lots of photos to develop," and the one admission waiting underneath it goes unnoticed for days. Splitting them in-app guarantees the weighty social item gets its own, visible count that a stack of captures can never bury.

The icon badge accepts the sum because the Home Screen has no room for nuance and "you owe N things" is still true and useful; the moment the user opens the app, the two counts separate.

## 4. Phasing: v1 in-app, v2 push

### 4.1 v1 — in-app drill-down + locally-set icon badge, no APNs

v1 ships the **full in-app drill-down badge system** (§6) for both families, plus an **app-icon badge that is set locally when the app backgrounds**. There is **no APNs / push** in v1.

When the app moves to the background, it sets the icon badge to the current sum:

- The **Light Table count is exact and instant** — it is local on-device state the app holds with certainty.
- The **social count is "last known"** — the most recent value fetched from `my_actionable_counts()` (§5) while the app was foreground. The app does not (and in v1 cannot) freshen the social count while it is closed, so the icon's social contribution is a snapshot from the last foreground session.

This is the honest v1 posture: the icon is accurate for the part the device owns (captures) and best-effort-last-known for the part the server owns (social). It never blocks on the network at background time, and it never claims more freshness than it has.

### 4.2 v2 — APNs push so the social count freshens while closed

v2 adds **APNs push via a Supabase edge function** (already named as planned infrastructure in `CLAUDE.md`) so the **social count freshens the icon badge while the app is closed**. When a member joins or a guardian opts a child in, the edge function pushes to the admin's device and updates the icon badge — so the admin learns of owed social work without opening the app.

The push payload is **strictly server-blind**: it carries a count and a generic, name-free string only — *"1 person is waiting"* — **never a decrypted name**. The server does not hold the plaintext name (names are E2EE), so it physically cannot put one in the payload, and the design forbids even trying. The Light Table count needs no push (it is always exact on-device).

## 5. The `my_actionable_counts()` server-blind RPC

The social count needs a single source of truth on the server. v1 adds one new read RPC. This is the protocol/data-flow element of the feature, specified here **before** implementation (protocol-spec-first).

### 5.1 Placement

`my_actionable_counts()` joins **Family 8 — Approvals and audit** in the data model's `SECURITY DEFINER` RPC surface, alongside `get_pending_approvals` and the audit reads. It is a **read** RPC: it computes counts, writes nothing.

### 5.2 Signature and return

```
my_actionable_counts() returns table (
  click_id            uuid,    -- a Click the caller admins
  pending_admits      int,     -- members in state 'pending' awaiting admission
  pending_approvals   int      -- opt-ins in state 'pending' awaiting approval
)
```

- **Input:** none. The caller is identified by the authenticated session; the RPC's authorisation predicate restricts the result to Clicks where the caller `is_admin`.
- **Output:** one row per Click the caller admins, carrying that Click's pending-admit count and pending-approval count. **Numbers only — never names, never person IDs, never biometric material.**
- The client sums the rows (and may keep the per-Click breakdown to badge the specific Click in the drill-down, §6). The app-icon social contribution is the grand total.

The names that belong to those counts are **decrypted on-device during the drill-down**, not here — when the admin opens the specific Click's pending list, `list_pending_members` / `get_pending_approvals` return the encrypted rows and the device decrypts them under the keys it already holds. The count RPC and the name-revealing reads are deliberately separate calls.

### 5.3 The privacy argument: it leaks nothing

`my_actionable_counts()` is a **read of counts the server already structurally knows**. The server stores membership rows with a `state` column and opt-in rows with a `state` column; counting how many are `pending` in a Click reveals no information the server did not already hold in those state flags. Specifically:

- **No name.** Names of people, children, and accounts are E2EE; the server holds ciphertext (see the encrypt-PII-at-rest spec). The count RPC returns integers and Click IDs — it touches no name column, so there is nothing to leak.
- **No biometric.** Embeddings and matcher crops never reach the server in cleartext; the count RPC does not read them at all.
- **No new persistence.** It is a pure read over existing state columns. It stores nothing, computes nothing biometric, and introduces no new table or key.

So the only thing the feature lets the server "see" is a number it could already derive from its own state machine — *how many admissions/approvals are pending in a Click*. That is the same shape of metadata the server already needs to operate the admit/approve flow at all. No name, no biometric, no new exposure.

## 6. The drill-down: light the path

The badge's job is to **light the path** from the app's home to the single tappable action — and then stop, and let the human act.

### 6.1 Badging each level

Each level of the navigation hierarchy carries a badge that is the sum of what lies beneath it, so the user can always follow the lit trail down:

**Social family:**

```
Clicks nav button  →  the specific Click  →  the Approvals / Pending section  →  the row  →  the action
   (sum of all          (this Click's          (admissions vs opt-ins,             (one          (Admit /
    admin Clicks)        pending count)          each badged)                       person)       Approve)
```

**Light Table family:**

```
Light Table / pocket affordance  →  the un-resolved captures  →  the action
        (count of captures)              (each photo)              (Develop / Shred)
```

At every level the badge is a **signpost**: it tells the user there is owed work below and points the way. Follow it down and the next badge narrows the search, until the trail ends at one row and one action.

### 6.2 The badge guides; it never auto-executes

This is the non-negotiable core of the design. **The badge GUIDES. It NEVER auto-executes.** Following the lit path takes the user *to* the action; it never *performs* the action. The terminal step is always an explicit, deliberate tap by the user:

- **For develop** — because develop crosses the irreversible leak boundary (writing to Apple Photos → iCloud, unrecoverable). A badge that auto-developed would be the single most dangerous bug the app could ship. So develop is always a deliberate, gated tap.
- **For approve / admit** — because approval is a biometric-consent decision (admitting a child into a recognition roster; handing a member the group key). The product refuses to make that call automatically. So approve/admit is always a deliberate tap.

Lighting the path makes the owed action *findable*. It never makes it *automatic*. (A "jump straight to the next action" deep-link is a v2 convenience — §12 — and even that lands the user *on* the action, finger over an explicit button; it never taps it for them.)

## 7. Clear semantics: a badge decrements only on resolution

A badge is kept honest by a single rule: **it counts things still undone, and it decrements only on resolution.**

- **A glance never clears it.** Opening the Clicks screen, scrolling past a pending row, or even reading the name does **not** decrement the count. Seeing the work is not doing the work. (This is the opposite of a "mark as read" inbox — deliberately, because the badge tracks owed *actions*, not unseen *messages*.)
- **Resolution decrements it.** The count drops when the owed action is actually resolved: **approve / reject** an opt-in, **admit / decline** a member, **develop / shred** a capture. Either terminal outcome resolves it — rejecting is as much a resolution as approving; the action is no longer owed.
- **The other side resolving it also drops the count.** Because the social count is recomputed from server state (§8), if the *other* party resolves the item first — the joiner cancels their own pending join, a co-admin approves the opt-in before you do — then on the next recompute the item is simply gone and the count falls. No stale "1 waiting" lingers for work someone else already cleared. The Light Table is local, so its count only changes when *this* device resolves a capture.

The result is a badge that always means the same thing: **things still undone, by you, right now.**

## 8. Freshness: when the count is recomputed

The two families have different freshness because they have different sources of truth.

**Social count (server-derived) is recomputed at three moments in v1:**

1. **On app-foreground** — when the app returns to the foreground, refetch `my_actionable_counts()` so the user sees current owed work the moment they come back.
2. **On the relevant screen appearing** — when the Clicks list or a Click detail appears, refresh that scope so the drill-down is showing live counts as the user descends.
3. **Optimistically, right after the user acts** — the instant the user approves/admits/rejects, decrement locally without waiting for a round-trip, so the badge responds immediately; the next recompute reconciles to authoritative server state.

**Light Table count (local) is always live.** It is on-device state; it updates synchronously as captures arrive and as the user develops or shreds. There is nothing to fetch and no staleness.

A **realtime subscription** that pushes social-count changes into a foreground app the instant server state changes is a v2 refinement (§12); v1's three recompute moments are enough to keep the in-app social badge honest without it.

## 9. Offline: last-known, visibly stale, never a false zero

When the social count **cannot be fetched** — the "Can't reach your Clicks" state — the design follows myClick's fail-loud / no-silent-fallback discipline:

- **Show the last-known social count, visibly stale.** The social badge renders the most recent value it successfully fetched, drawn in a **stale style** (hollow / greyed) so the user can see it is a remembered number, not a fresh one.
- **Never show a fresh zero offline.** A confident `0` would *lie* — it would claim nothing is waiting when the truth is "we don't know." If the last-known value was non-zero, that non-zero stays (greyed); the badge never collapses an unreachable count to a clean zero.
- **The Light Table badge stays fully live.** It is local; connectivity has no bearing on it. Offline, the Light Table count is exactly as trustworthy and exactly as bright as online.

This mirrors the project's broader "offline recognition of your own family" posture — the device-owned thing keeps working at full fidelity offline; the server-owned thing degrades **visibly and honestly** rather than silently faking certainty.

## 10. Multi-account: one device-global number, the active account's count

The iOS icon badge is a single device-global integer, but a device can hold more than one account (the developer account-switcher, and in principle a shared device).

- **v1 shows the active account's count** on the icon badge — the summed owed work for whoever is currently signed in. The badge tracks the active account and updates when accounts switch.
- **True per-account push** — where a *backgrounded* account's owed social work freshens the icon — lands with the **v2 APNs work** (§4.2), since per-account server-driven freshening needs the push channel.
- **Known limitation:** with the dev account-switcher, the icon reflects only the active account; a different signed-out account's pending social work is not represented on the icon until that account is active (or until v2 push). This is acceptable for v1's single-active-account model and documented here so it isn't mistaken for a bug.

## 11. Privacy posture

The whole feature is built so that turning notifications on adds **no new exposure**.

- **The server sees counts, not names.** `my_actionable_counts()` returns integers and Click IDs — numbers the server already structurally knows from its own state columns (§5.3). Names stay E2EE; they are decrypted on-device only during the drill-down, under keys the device already holds.
- **No new biometric persistence.** The feature reads and counts existing state. It computes no embedding, stores no crop, and creates no new biometric artifact anywhere — server or device.
- **The icon badge reveals only a number.** The single integer on the Home Screen says "you owe N things." It carries no name, no Click identity, no detail. Anyone glancing at the locked Home Screen sees a count and nothing more.
- **The v2 push payload is server-blind.** When push arrives (§4.2), the payload is a name-free count string — *"1 person is waiting"* — never a decrypted name, because the server holds no plaintext name to send.

Net: the feature surfaces owed work and guides the user to it, while the server learns nothing it didn't already know and the device persists no new sensitive data.

## 12. Out of scope for v1 / v2 backlog

Explicitly **not** in v1, deferred to v2 (or later):

- **APNs push via a Supabase edge function** — so the social count freshens the icon while the app is closed, with a strictly server-blind name-free payload (§4.2).
- **Accept-capture as a badge family** — the two-sided `can_capture` propose/accept grant joins the social family once that UI exists (§2.3).
- **Deep-link "jump to next action"** — a one-tap deep-link that drops the user straight onto the next owed action, skipping the manual descent. Even then it lands *on* the explicit action button; it never taps it (§6.2).
- **Realtime subscription for the social count** — pushing server-state changes into a foreground app instantly, replacing v1's three recompute moments (§8).
- **True per-account icon push** — a backgrounded account's owed work freshening the icon, which depends on the v2 push channel (§10).
- **Purely-informational notices** — "your request was approved" and similar acknowledge-only messages are out of v1 entirely and, if ever wanted, get a non-badge channel (§2.3).
