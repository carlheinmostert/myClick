# ADR 0052 — opt_in_person accepts only an identity-free consent marker, not free-text PII

*Status: Accepted (2026-07-24). `optin.consent_ref` is stored in the clear, so it must never carry free-text PII. Migration `0025` closed that door by rejecting **any** non-null `consent_ref`. Migration `0053` (immediate opt-in) rebuilt `opt_in_person` from a pre-`0025` base and **silently dropped the guard** — the exact ADR-0050 failure mode, where a `CREATE OR REPLACE` off a stale body reverts a later fix with no red line in review — and the canonical function file has carried the guard-less body since. In the meantime the live iOS client began **sending** a non-null `consent_ref`: a structured, identity-free marker `inline-consent-v1:<ISO8601 timestamp>` that records THAT inline consent was given, and when, never who. Reinstating `0025`'s blanket reject would now break every live opt-in. **Decision (option 2): bless the identity-free marker shape and restore the PII stop for everything else** — `NULL` accepted, the marker accepted under a strict shape check, any other non-null value rejected fail-loud, until the encrypted-consent-record slice lands.*

## Table of contents

1. [Context](#1-context)
   - [1.1 How the guard was lost](#11-how-the-guard-was-lost)
   - [1.2 What the client now sends](#12-what-the-client-now-sends)
   - [1.3 There is no longer a server-side reader of consent_ref](#13-there-is-no-longer-a-server-side-reader-of-consent_ref)
2. [Decision](#2-decision)
   - [2.1 The accepted shape](#21-the-accepted-shape)
   - [2.2 Why the shape cannot smuggle PII](#22-why-the-shape-cannot-smuggle-pii)
   - [2.3 What is preserved from 0053](#23-what-is-preserved-from-0053)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Consequences](#4-consequences)
5. [Relates to](#5-relates-to)

## 1. Context

`opt_in_person(p_click_id, p_person_id, p_consent_ref)` is the RPC a guardian calls to opt their own child into a Click. Its third argument, `consent_ref`, lands in `optin.consent_ref`, a plaintext column. `consent_ref` is free-text PII by design — the schema and the Swift type both call it "free text", and it was intended to hold a school's consent note next to the (now encrypted) display name.

### 1.1 How the guard was lost

Migration `0025` (the E2EE-at-rest PII sweep) assessed `consent_ref` and — rather than leave a cleartext-PII hole a future caller could silently fill — closed the door **loudly**: `opt_in_person` was changed to `raise` on any non-null `consent_ref`, deferring real consent storage to an encrypted-consent-record slice.

Migration `0053` then changed the consent model to immediate opt-in (mint `state = 'approved'` directly, add the admin-`rejected` re-add guard, add `admin_remove_person`). It rebuilt `opt_in_person` with a `CREATE OR REPLACE` whose body was derived from a **pre-`0025`** definition. The immediate-opt-in changes landed; the `0025` `consent_ref` reject — which `0053` never meant to touch — **vanished**. This is precisely the defect ADR-0050 describes: the removal happens inside the database at apply time, the git diff is all green, and no reviewer sees a red line. The canonical `supabase/schema/functions/opt_in_person.sql` (extracted per ADR-0050) faithfully carries the guard-less body, and staging runs it: a non-null free-text `consent_ref` would be written to the clear today.

### 1.2 What the client now sends

Separately, the iOS client's inline recognise-consent flow began stamping a `consent_ref` when a guardian ticks the four inline consent statements. `ios/MyClick/Clicks/ClickRecognisedPeopleSection.swift` `inlineConsentRef()` returns:

    inline-consent-v1:<ISO8601 timestamp>

for example `inline-consent-v1:2026-07-24T14:23:45Z`. It is **identity-free and on-device**: it records THAT inline consent was given, and when — never who, never any PII. So the field is no longer always-NULL as it was when `0025` was written; every fresh inline opt-in now carries this marker. A blanket reinstatement of `0025`'s reject would break every live opt-in.

### 1.3 There is no longer a server-side reader of consent_ref

`0025`'s header noted that `consent_ref` could not be cleanly encrypted because `export_click_consent_csv` assembled a consent CSV server-side over `string_agg(o.consent_ref)`. That constraint is gone: migration `0032` **dropped** `export_click_consent_csv` (it was the last server-side plaintext-PII read, and after the name became a placeholder it was already broken as a consent record). So there is no server-side consumer of `consent_ref` at all. The column now exists only to hold the identity-free marker, for a future client-assembled consent record.

## 2. Decision

**Option 2: bless the identity-free marker shape; restore the PII stop for everything else.** `opt_in_person` validates `consent_ref` as follows:

- `NULL` is accepted (every legacy caller).
- A non-null value is accepted **only** when it is the identity-free marker `inline-consent-v1:<ISO8601 timestamp>`.
- Any other non-null value is **rejected fail-loud** (`raise`), restoring the PII stop `0053` dropped.

### 2.1 The accepted shape

The suffix after the fixed `inline-consent-v1:` prefix must match:

    ^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$

i.e. an ISO8601 / RFC3339 internet-date-time, optional fractional seconds, terminated by `Z` or a numeric `±HH:MM` offset (covering both the client's current `Z` output and any future timezone-offset variant). The extracted timestamp is then additionally cast to `timestamptz`, which rejects a regex-shaped but impossible instant such as `inline-consent-v1:2026-13-45T99:99:99Z`.

### 2.2 Why the shape cannot smuggle PII

After the fixed prefix the regex permits only digits and the timestamp punctuation (`-`, `T`, `:`, `.`, `Z`, `+`). No letters (beyond the literal `T`/`Z`), no spaces, no commas. A free-text consent note like `John Smith, room 4` cannot match — the marker is a fixed-width numeric envelope, not a free-text field with a prefix. The guard is therefore a genuine PII stop, not a substring allow-list a caller could pad with a name.

### 2.3 What is preserved from 0053

The change is purely additive to the `0053` body. The immediate-opt-in semantics are preserved verbatim: mint `state = 'approved'`; the admin-`rejected` guard (a guardian cannot silently re-add a child an admin removed); and the `consent_ref = coalesce(excluded.consent_ref, ...)` merge on conflict. Only the shape guard is inserted, after the click-existence check. Shipped as an edited canonical `opt_in_person.sql` (ADR-0050) plus migration `0098` restating the body; additive + idempotent, no schema/type/column change.

## 3. Alternatives considered and rejected

- **Reinstate `0025`'s blanket reject of any non-null `consent_ref`.** Rejected: it would break every live inline opt-in, which now sends the marker. `0025`'s premise ("the field is never populated today") is no longer true.
- **Accept any non-null `consent_ref` (drop the concern).** Rejected: the column is plaintext; a future caller (or a school-import path) could write a real name into the clear. That is the exact hole `0025` closed and the reason the guard mattered.
- **Encrypt `consent_ref` now.** Rejected as out of scope: a real encrypted consent record is a separable slice (client seals the note under the person's content key, a new export RPC returns ciphertext for client-side assembly — data-model.md §9.5). Until then, the honest move is to keep free-text out of the clear entirely and store only the identity-free marker.
- **Substring / `LIKE 'inline-consent-v1:%'` check.** Rejected: a prefix match would accept `inline-consent-v1:John Smith` — it must be a strict shape check on the whole value, which is why the timestamp is validated by regex *and* a `timestamptz` cast.

## 4. Consequences

- The live client's inline opt-in keeps working unchanged; its marker is accepted and persisted verbatim.
- Free-text PII can no longer reach `optin.consent_ref` in the clear — the `0053` regression is closed, shape-scoped.
- `consent_ref` now only ever holds the identity-free marker (there is no server-side reader after `0032`), so a future encrypted-consent-record slice starts from a clean, PII-free column.
- The guard is duplicated in the canonical function file and migration `0098`; ADR-0050's one-canonical-file discipline keeps the schema file the source of truth, with the migration existing so a fresh `db reset` chain carries the guard.

## 5. Relates to

- **ADR-0050** — one canonical file per database function; this fix is a textbook instance of the failure mode 0050 exists to prevent (the guard vanished in a stale-base `CREATE OR REPLACE`).
- **Migration 0025** — the original `consent_ref` cleartext-PII close (blanket reject).
- **Migration 0053** — immediate opt-in; silently dropped the `0025` guard.
- **Migration 0032** — dropped `export_click_consent_csv`, removing the last server-side reader of `consent_ref`.
- **Migration 0098** — restates the `opt_in_person` body with this shape guard.
- **data-model.md §9.5** — the deferred encrypted-consent-record slice.
