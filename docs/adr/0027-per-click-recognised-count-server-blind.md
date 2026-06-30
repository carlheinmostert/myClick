# ADR 0027 — Per-Click recognised-face count (N of M) is a server-blind count of opt-in rows

*Status: Proposed (2026-06-30). The My Clicks card shows a recognised-face metric "N of M": **N** = the count of my own approved opt-ins in the Click, **M** = the total approved opt-ins (distinct persons) in the Click. Both are computed server-side as plain integer `COUNT`s over the opt-in table — never a roster decrypt, never a name, key, or face — so the metric is **server-blind** in the same sense as the existing Stream / distribution-revocation counts. N is guardianship-gated (`auth.uid()` owns the person); M is member-gated; a non-member guardian sees N only. M counts **distinct persons**; both counts are **approved-only** (pending, rejected, and opted-out rows are excluded). The two integers are folded onto `list_my_clicks` as additional columns so the My Clicks hub needs no extra round-trip. A new additive, idempotent migration delivers it (SECURITY DEFINER, empty `search_path`, EXECUTE to `authenticated` only). `PROTOCOL.md` is unchanged (recorded here as a no-op). Tracks feedback item #2.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 What N and M mean](#21-what-n-and-m-mean)
   - [2.2 Server-blind by construction](#22-server-blind-by-construction)
   - [2.3 The gates: N is guardianship-gated, M is member-gated](#23-the-gates-n-is-guardianship-gated-m-is-member-gated)
   - [2.4 Distinct persons, approved only](#24-distinct-persons-approved-only)
   - [2.5 Delivery: folded onto list_my_clicks](#25-delivery-folded-onto-list_my_clicks)
3. [What does not change](#3-what-does-not-change)
4. [Consequences](#4-consequences)
5. [Affected artifacts](#5-affected-artifacts)
6. [Relates to](#6-relates-to)

## 1. Context

The My Clicks hub shows a card per Click. One of the things a user wants to see at a glance is **how many recognised faces this Click carries** — both their own contribution ("how many of my children are in this Click?") and the Click's total reach ("how many children does this Click recognise in all?"). The natural metric is a fraction: **N of M**.

The risk is that "how many faces" sounds like a question that needs the roster, and the roster is exactly the thing the server must never read. myClick's whole posture is that the company holding the servers cannot decrypt anything sensitive — names, faces, and embeddings are E2EE and server-blind. So the metric must be derived **without** decrypting anything: not the embeddings, not the names, not the keys. It must be a count of **rows**, not a count of **decrypted people**.

There is already precedent for exactly this kind of server-blind count in the product: the distribution / revocation machinery and `list_stream` return integer counts (how many recipients, how many live blobs) computed over opaque rows, never over decrypted content. The recognised-face count should be the same shape of thing.

## 2. Decision

### 2.1 What N and M mean

The card metric **N of M** is:

- **M** — the **total number of approved opt-ins in the Click**, counted as **distinct persons**. This is the Click's full recognised-face reach: every child any guardian has opted into this Click.
- **N** — the number of **my own** approved opt-ins in the Click (the persons I guard who are opted in here). This is my contribution to that reach.

So a parent looking at the "Greenfield 3B" card might see "2 of 47": two of my children are opted in, out of forty-seven children opted in across the whole Click.

### 2.2 Server-blind by construction

**Both N and M are computed as plain integer `COUNT`s over the opt-in table, server-side. Neither involves a roster decrypt, a name, a key, or a face.** The opt-in table is a set of rows linking a person to a Click with a state; counting rows in it reveals only *how many* opt-ins exist, never *who* they are or *what they look like*. This is **server-blind in exactly the same sense** as the existing distribution-revocation counts and `list_stream` counts — the server returns an integer it can compute from row metadata alone, and learns nothing it did not already structurally hold. No embedding is opened, no name ciphertext is touched, no group key is used. The metric is a property of the membership graph, not of the biometric content.

### 2.3 The gates: N is guardianship-gated, M is member-gated

The two counts have **different access gates**, because they answer questions of different sensitivity:

- **N is guardianship-gated.** N counts only persons where `auth.uid()` is the guardian — the caller's own children. A guardian can always see how many of their **own** children are opted into a Click, because it is their own data.
- **M is member-gated.** M — the Click's total reach — is returned only to an **active member** of the Click (`is_member`). The Click's total recognised-face count is information about the Click as a whole, so it is gated on belonging to the Click.

The consequence is a clean degradation: **a non-member guardian sees N only.** A guardian who has opted a child into a Click they are not themselves a member of (the authenticated-only parent managing a child's class membership without joining the class) can see *their own* count N, but not the Click's total M — which they have no membership standing to see. The card shows N alone in that case, not a fraction.

### 2.4 Distinct persons, approved only

Two precision rules keep the counts honest:

- **M counts distinct persons.** If the data model ever allows more than one opt-in row per person per Click (e.g. a re-opt-in after an opt-out), M counts the **person**, not the rows — it is a count of recognised children, not of records.
- **Both counts are approved-only.** Only opt-ins in the **approved** state are counted. Pending, rejected, and opted-out rows are **excluded** from both N and M. The metric reflects who the Click actually recognises right now, not who has ever been proposed or removed. (This matches the guardian-opt-in model where an approved opt-in is the one that puts a child in the roster — [ADR-0018](0018-guardian-optin-immediate-admin-curates-by-removal.md).)

### 2.5 Delivery: folded onto list_my_clicks

The two integers are delivered by **folding two additional columns onto `list_my_clicks`** — `recognised_total` (M) and `my_recognised` (N) — rather than adding a separate count RPC. This is the recommended delivery because the My Clicks hub already calls `list_my_clicks` to render the cards; folding the counts in means **no extra round-trip** and no second query to keep consistent with the first. `recognised_total` is null/omitted for Clicks the caller is not a member of (the non-member-guardian case from §2.3), and `my_recognised` is always present (it is the caller's own data).

A **new additive, idempotent migration** delivers this: it extends `list_my_clicks` (or adds a thin companion the hub calls) to compute the two counts inline. SECURITY DEFINER, empty `search_path`, EXECUTE granted to `authenticated` only — the standard RPC posture, no direct DB access.

## 3. What does not change

- **`PROTOCOL.md` is unchanged.** This metric touches no key material, no sealed artifact, and no biometric content; it is a count over membership-graph rows. It does **not** touch the cryptographic or data-flow contract, so there is no protocol delta. (Recorded here explicitly as a no-op, per "protocol spec first" — the answer is that no spec change is owed.)
- **No roster decrypt anywhere.** The counts never open an embedding, a name, or a key, on the server or the client. The client renders the two integers as received.
- **The opt-in state machine is unchanged.** This ADR reads the opt-in table; it does not change how opt-ins are created, approved, or removed ([ADR-0018](0018-guardian-optin-immediate-admin-curates-by-removal.md) stands).

## 4. Consequences

- **The My Clicks card gains an honest, server-blind reach metric.** A user sees their own contribution and the Click's total at a glance, with no privacy cost — the server computed two integers from rows it already holds.
- **Non-members see only their own contribution.** The degradation to "N only" for a non-member guardian is automatic and correct, not a special-cased UI branch the client has to reason about — the server simply omits M.
- **No extra round-trip.** Folding onto `list_my_clicks` keeps the hub a single query.
- **The count is "approved persons," not "rows" or "ever-opted-in."** A future reader must know pending/rejected/opted-out are excluded and that M is distinct-persons — the migration comments and this ADR are the record.
- **It sits inside the existing server-blind-count family.** The same auditable property the distribution-revocation and `list_stream` counts have (the server returns integers, never content) now covers the recognised-face metric too.

## 5. Affected artifacts

- **A new additive, idempotent migration** (the implementation, not written here): fold `recognised_total` (M, member-gated, distinct approved persons) and `my_recognised` (N, guardianship-gated, my approved persons) onto `list_my_clicks`. SECURITY DEFINER, empty `search_path`, EXECUTE to `authenticated` only.
- **`data-model.md` §7.5** — document the two derived counts on the My Clicks projection: their definitions, the distinct-persons + approved-only rules, and the N-guardianship / M-member gates.
- **iOS `ApiTypes` / `ApiClient`** — add `recognisedTotal` (optional, member-only) and `myRecognised` to the `list_my_clicks` row binding.
- **My Clicks hub view** — render "N of M" on the card when M is present, "N" alone when it is not (the non-member-guardian case).

No `PROTOCOL.md` change.

## 6. Relates to

- **[ADR-0018](0018-guardian-optin-immediate-admin-curates-by-removal.md)** — the guardian opt-in model whose **approved** state these counts read; opt-in is immediate and guardian-authoritative, and the approved row is the one that puts a child in the roster (and so in M).
- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the streaming / distribution machinery whose server-blind recipient and live-blob counts are the precedent this metric follows (`list_stream` and the distribution-revocation counts).
- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md)** — the recognition union and `list_my_clicks` projection this metric is surfaced alongside.
- **`data-model.md`** — §7.5 (the recognition union and the My Clicks projection, gaining the two counts), §7.4 (Click and membership).
- **CLAUDE.md** — the "privacy is the product / server cannot decrypt anything sensitive" principle the server-blind count honours, and the "no direct DB access — enumerated SECURITY DEFINER RPCs" rule the migration follows.
