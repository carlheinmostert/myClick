# E2EE At-Rest PII — Names First (Design Spec)

Status: DESIGN — proposed 2026-06-20. No code in this slice; this is protocol-spec-first work (CLAUDE.md "protocol spec first, code second"). Companion to `myclick-protocol/PROTOCOL.md` (the separate public repo) and `docs/data-model.md`.

## Table of Contents

1. [Why this exists](#1-why-this-exists)
2. [The audit: what plaintext PII the server holds](#2-the-audit-what-plaintext-pii-the-server-holds)
3. [The key principle: reuse the key whose audience already matches](#3-the-key-principle-reuse-the-key-whose-audience-already-matches)
4. [Threat model and non-goals](#4-threat-model-and-non-goals)
5. [Names first — the shippable slice](#5-names-first--the-shippable-slice)
   - [5.1 Storage change](#51-storage-change)
   - [5.2 RPC changes](#52-rpc-changes)
   - [5.3 Client flow (encrypt-on-write, decrypt-on-read)](#53-client-flow-encrypt-on-write-decrypt-on-read)
   - [5.4 The default mint name](#54-the-default-mint-name)
   - [5.5 Migration of existing rows](#55-migration-of-existing-rows)
   - [5.6 Error handling and fail-closed behaviour](#56-error-handling-and-fail-closed-behaviour)
   - [5.7 Testing approach](#57-testing-approach)
6. [The follow-on sweep — the remaining fields](#6-the-follow-on-sweep--the-remaining-fields)
7. [PROTOCOL.md and data-model.md deltas](#7-protocolmd-and-data-modelmd-deltas)
8. [Open questions](#8-open-questions)
9. [Slice boundary and what ships when](#9-slice-boundary-and-what-ships-when)

---

## 1. Why this exists

myClick's promise is that "the company holding the servers cannot decrypt anything sensitive" (CLAUDE.md, Architecture principles). The biometric hierarchy already honours that: embeddings, content keys, vault keys, and group keys never reach the server as usable plaintext (PROTOCOL.md §5.2; data-model.md §4.3). But a class of **app-domain PII** still lands on the server in the clear — most importantly the **names of enrolled people, including children**. A server-side breach, a subpoena, or an insider with database access reads "Sipho Khumalo, age 6" today, even though it can read none of his biometric.

That is a hole in the privacy story precisely where the brand is loudest ("Every click, only your people"). The names of children are the single most sensitive non-biometric field we hold. This spec closes the hole, names first, and lays out the follow-on sweep for the rest of the plaintext PII.

This is a protocol-and-data-flow change, so per CLAUDE.md it updates the spec docs *before* any code lands. The triggering feature owns its own protocol and data-model deltas (CLAUDE.md "the triggering feature ships its own brand and protocol updates"); §7 enumerates them.

## 2. The audit: what plaintext PII the server holds

Everything biometric or key-shaped is already E2EE. What remains in the clear, server-readable, is app-domain text and geometry:

| Field | Table.column | Sensitivity | Reader audience (who should be able to read it) | Encryption key under this design |
|-------|--------------|-------------|--------------------------------------------------|----------------------------------|
| **Person display name** | `person.display_name` | **High — names of children. The priority.** | Anyone who can already recognise the person (their guardians + every member of a Click they are opted into) | The person's **content key** |
| Person age band | `person.age_band` | Medium | Same as the name | The person's **content key** |
| Click name | `click.name` | Medium ("Greenfield 3B", "The Smiths") | Every member of the Click | The Click's **group key** |
| Premises label | `premises.label` | Medium ("School grounds") | Every member of the owning Click | The Click's **group key** |
| Premises polygon | `premises.polygon` (GeoJSON) | Medium — a geofence reveals a location | Every member of the owning Click | The Click's **group key** |
| Opt-in consent reference | `optin.consent_ref` | Low–medium (a free-text consent note) | Click members / guardian | Content **or** group key (see §6) |

**Explicitly NOT in scope** (these stay server-visible by design, and that is correct):

- `account.auth_ref` — the login email. The server needs it to authenticate; it is the metadata the model already concedes (data-model.md §8.4). Encrypting it would break login.
- All **structural enums the server enforces RLS on**: `membership.state`, `click.category`, `optin.state`, `premises.kind`, guardianship `role`, licence/subscription states, `wrapped_under`. The server gates access on these (the predicates in data-model.md §8.2 read them), so they must stay cleartext. Encrypting them would either break RLS or force the server to hold a key.
- Structural ids (UUIDs), timestamps, and counts. The server already concedes the social/institutional graph and timing as visible metadata (PROTOCOL.md §5.3; data-model.md §9.4 metadata-hiding is a v2 deferral). This slice does not change that.

The boundary is exactly: **names and human-meaningful labels get encrypted; the enums and references the server must act on stay plaintext.**

## 3. The key principle: reuse the key whose audience already matches

This is the load-bearing design decision, and it is already agreed: **no new key material is introduced.** Each private field is encrypted under the key whose audience *already* matches who should be able to read that field. The crypto hierarchy in PROTOCOL.md §3 / data-model.md §4 already has exactly the right keys; we are only widening what each key protects from "the biometric" to "the biometric and the human-readable PII that travels with it."

- **Person fields (`display_name`, `age_band`) → the person's content key.** A person already has a single per-person content key (AES-256) that encrypts their template set, wrapped under the owner's vault key *and* under each Click group key they are opted into (data-model.md §4.1 "one embedding, many locks"). Anyone who can recover that content key can already decrypt the face. Sealing the name under the **same content key** means: exactly the audience that can recognise the person can read their name; nobody else; and the server, holding only ciphertext and wraps, reads neither the face nor the name. The name rides the existing wrap chain for free — no extra wrap, no extra key, no new escrow surface.

- **Click / premises fields (`click.name`, `premises.label`, `premises.polygon`) → the Click group key.** Every member of a Click already holds (via their identity key) the Click's group key (PROTOCOL.md §6.2). Sealing the Click's name and its premises under the group key means every member reads them and the server cannot. This reuses the group-key ratchet that already exists; rotation already re-wraps content keys, and these labels follow the same versioning discipline (§6 of this spec).

- **`optin.consent_ref` → content or group key (minor; §6 picks).**

The phrase to hold onto: **the name is just another thing the content key locks.** We are not building a new envelope; we are putting one more item inside an envelope we already seal, address, and deliver.

## 4. Threat model and non-goals

**In scope.** A server-side adversary — breach, subpoena, curious insider, cloud-provider compromise — must not be able to read the display name (and, in the sweep, the age band, Click name, premises label/polygon, consent ref) of any person or Click. The server holds **only ciphertext** for these fields after this lands.

**Out of scope / unchanged.**

- **Metadata and the social graph.** The server still sees who is in which Click, when rows were created, how many people are in a roster, and the login email. That is the conceded boundary (PROTOCOL.md §5.3); metadata-hiding is a v2 item (data-model.md §9.4). Encrypting names does not blind the graph, and we will not over-claim that it does.
- **The authorised-member boundary.** Within a Click, members already share the people they can recognise (data-model.md §8.3). A member who can decrypt a person's face can decrypt their name — that is the *point*, not a leak. We are not hiding names from people who are already entitled to recognise the person.
- **A live attacker inside the unlocked app.** Plaintext names necessarily exist in memory while the UI shows them. Same posture as the roster embeddings (roster-encryption.md threat model). This slice is at-rest-on-the-server, not in-memory-on-device.
- **Length/shape leakage.** A name's ciphertext length leaks an approximate name length. We judge this acceptable for v1 and call it out honestly (§5.1 discusses optional padding). It is not a hill to die on for the names slice.

**Honesty rule (CLAUDE.md founder voice).** Public copy and the "what we store" page must say plainly: after this lands, the server stores names as ciphertext it cannot read; it still sees the membership graph and the login email. No over-claiming.

## 5. Names first — the shippable slice

The shippable unit is **`person.display_name` only**. Everything else (age band, Click/premises, consent ref) is the documented follow-on sweep in §6. Shipping the name alone is a complete, demonstrable privacy win and exercises the whole pattern end to end (storage, RPC, encrypt-on-write, decrypt-on-read, migration, mint-name, fail-closed) so the sweep is then mechanical.

### 5.1 Storage change

**The server must hold only ciphertext for the name.** The chosen shape:

- Add a new column **`person.display_name_ciphertext bytea`** (nullable during migration; see §5.5).
- The existing **`person.display_name text`** column is **retired as a PII store**. We do **not** drop it in the same migration (a drop is irreversible and would break the migration window). Instead:
  1. The new ciphertext column is added and becomes the source of truth.
  2. `create_person` / `update_person` stop writing real names into `display_name`. They write a **non-identifying placeholder** there instead (see below), and write the real name only into `display_name_ciphertext`.
  3. A later migration (after all clients are on the new build and all rows are re-encrypted — §5.5) drops `display_name` entirely. That drop is a separate, explicit migration so the cutover is reversible until then.

**What the placeholder is.** `display_name` becomes a short, non-identifying token so existing server-side machinery that assumed a non-null text name does not choke, and so a human glancing at the table sees nothing personal. The placeholder is the person's own id-derived stub, e.g. `Person 7QF2` (first 4 chars of the person UUID, matching the app's existing "Member XXXX" house style in `EnrolmentModel.defaultName()`). It carries **zero** PII — it is derivable from the already-visible `person.id`. The server-side `NOT NULL` + non-empty check in `create_person` is satisfied by the placeholder, not by a real name.

**Why a new column, not just re-typing `display_name` to bytea.** Re-typing in place would force every existing plaintext row to be readable-as-ciphertext (it is not) and would make the migration window all-or-nothing. A new nullable column lets old and new rows coexist while clients lazily re-encrypt (§5.5), and lets us keep the cutover reversible until the final drop.

**Length exposure.** The ciphertext is `AES-256-GCM(name)` = `[12-byte nonce][ciphertext == name length][16-byte tag]`, so the stored length leaks the approximate UTF-8 byte length of the name. For the names slice we accept this. An optional hardening (deferred, noted in §8) pads the plaintext to a fixed bucket (e.g. round up to 16/32/64 bytes) before sealing, at the cost of a few bytes per row; not built now.

**No new key column.** There is deliberately no new key, wrap, or escrow row for the name. It is sealed under the person's existing content key, whose wraps already live in `content_key_wrap` (data-model.md §4.2). Storage gains exactly one bytea column and nothing else.

### 5.2 RPC changes

All access stays behind the `SECURITY DEFINER` RPC door (CLAUDE.md "no direct DB access"; data-model.md §2). The family-2 person RPCs change to take/return ciphertext.

**The bytea-param gotcha (load-bearing).** Two known traps from prior slices apply here and the design follows the established fix:

- A Postgres `bytea` RPC parameter does **not** base64-decode a base64 string the client sends; it would store the base64 *string's bytes* literally (double-encode). So the ciphertext param is declared **`text` (base64)** and the function body calls **`decode(p_..., 'base64')`** to get `bytea`, exactly the `put_content_key_wraps` / `store_embedding` pattern (migration 0009; memory `gotcha_postgres_bytea_param_no_base64_decode`).
- On read, `encode(bytea, 'base64')` inserts a newline every 64 chars, and Swift's `Data(base64Encoded:)` returns nil on whitespace unless decoded with `.ignoreUnknownCharacters` (the `ApiClientStoragePort.decodeServerBase64` helper; memory `gotcha_postgres_base64_newlines_swift_decode`). The client decode path reuses that helper.

Concretely:

- **`create_person`** signature changes from `create_person(p_display_name text, p_is_self boolean, p_age_band age_band)` to take a **base64 ciphertext** instead of the plaintext name:
  - new: `create_person(p_display_name_ciphertext text, p_is_self boolean, p_age_band age_band)`.
  - body: `insert into person (display_name, display_name_ciphertext, is_self, age_band) values ('Person ' || <id-stub>, decode(p_display_name_ciphertext, 'base64'), ...)`. The placeholder for `display_name` is computed from the freshly-minted `person.id` (so it is minted *after* the id is known, or via a trigger / a two-step insert-then-update; the SQL detail is the build's, the contract is "real name only in the ciphertext column").
  - The non-empty validation moves to validating the **ciphertext** is non-null / non-empty, not the plaintext.
- **`update_person`** changes from `update_person(p_person_id, p_display_name text, p_age_band)` to `update_person(p_person_id, p_display_name_ciphertext text, p_age_band)`; `nil` ciphertext still means "leave the name unchanged" (the partial-update convention is preserved). Body writes `display_name_ciphertext = coalesce(decode(p_display_name_ciphertext,'base64'), display_name_ciphertext)`.
- **A read RPC returns the ciphertext.** Today there is **no** person-name read RPC — names are shown from the local `RosterStore`, and `create_person` returns only the id (ApiClient.createPerson). For multi-device / multi-member name display the design adds (or extends) a read path that returns `display_name_ciphertext` as base64 (`encode(...,'base64')`). Two honest options, picked in §8:
  - extend the existing roster read so each row can carry the person's name ciphertext (the roster is already member-gated and already decrypted on-device — the name decrypts in the same pass with the same content key, §5.3); or
  - add a small `fetch_person(person_id)` / `list_my_persons()` read RPC returning `{id, display_name_ciphertext, age_band(_ciphertext later), ...}`, guardian/member-gated.
  Either way the RPC returns **base64 ciphertext only**; the server never returns a readable name.

The RPC **gating is unchanged**: `create_person` mints the caller's primary guardianship and is self-scoped; `update_person` stays `is_guardian`-gated; any name-returning read is `is_guardian` (own persons) or `is_member` (Click roster) gated, matching data-model.md §8.2.

### 5.3 Client flow (encrypt-on-write, decrypt-on-read)

The client already holds the content key at the two moments that matter, so encrypting/decrypting the name reuses existing seams with no new key recovery.

**Encrypt-on-write at enrolment.** In `EnrolmentBackendWriter.write(...)`, the content key is minted inside `CryptoCore.enrolOwnedPerson` (it calls `VaultCryptoService.sealTemplateSet`, which mints one fresh content key per person). Today that content key is internal to the seal. The change: surface it (or seal the name inside the same call) so the writer can also produce `display_name_ciphertext = BlobCrypto.seal(nameUTF8, with: contentKey)` before calling `create_person`. The cleanest shape:

- `VaultCryptoService` gains a tiny helper `sealField(_ plaintext: Data, with contentKey: SymmetricKey) -> Data` (it is literally `BlobCrypto.seal`); and `enrolOwnedPerson` / `sealTemplateSet` expose the content key to the writer (it already returns the vault-wrapped content key; it can also hand back, or accept, the name plaintext to seal under the same key in the same place the templates are sealed). Either way the name is sealed **under the same content key, in the same code path, at the same instant** as the templates — the audience is guaranteed identical.
- The writer then calls `create_person(displayNameCiphertextBase64:, isSelf:, ageBand:)` instead of passing the plaintext name. The plaintext name string is dropped after sealing (it is not a biometric, so it is not subject to the §4.6 zeroing discipline, but we do not keep it around server-bound).

**Encrypt-on-write for a later rename.** A rename happens long after enrolment, when the writer no longer has the content key in hand. Per the agreed principle, the client **recovers** the content key first:

1. Fetch the person's **vault-wrapped content key** (the owner-private `.vault` wrap stored at enrolment, `content_key_wrap` where `wrapped_under = 'vault_key'`).
2. `VaultCryptoService.unwrapContentKeyFromVault(wrap)` → the content key (the same call `CryptoCore.optInOwnedPerson` already uses to recover it for the group wrap).
3. `BlobCrypto.seal(newNameUTF8, with: contentKey)` → new `display_name_ciphertext`.
4. `update_person(personID:, displayNameCiphertextBase64:)`.

This is the existing recover-content-key-from-vault flow (CryptoCore already does it at opt-in), reused verbatim — no new recovery path. Only the **primary guardian / owner** (who holds the vault key) can rename, which is exactly the existing `update_person` `is_guardian` gate. (A co-guardian who is a Click member could rename via the group-key-recovered content key instead; v1 scopes rename to the owner path to match the current gate, and the group-key rename path is a noted follow-on.)

**Decrypt-on-read in the roster path.** The member-side roster decrypt already unwraps each person's content key to decrypt templates (`GroupKeyService.decryptRoster`: it recovers the held group key, unwraps the content key, opens the embedding). The name decrypts **alongside** in that same loop: once the content key is in hand for a person, `BlobCrypto.open(displayNameCiphertext, with: contentKey)` yields the name with zero extra key work. The decrypted name lives in memory only, exactly like the decrypted templates, and is the caller's to hold/clear at session end (same contract as the roster plaintext today).

**The owner-side read** (the guardian looking at their own person, e.g. the roster list / people card) recovers the content key from the **vault** wrap (not the group wrap) and decrypts the name the same way — the mirror of the enrolment seal.

**An account that cannot decrypt a person.** If a fetched name ciphertext cannot be opened (no held content key for that person — i.e. the caller is not entitled to recognise them), the decrypt **fails closed**: the name is simply not shown. This is consistent with the roster rule that a row whose key the member does not hold is skipped (GroupKeyService.decryptRoster), and with the access model: an account that cannot decrypt a person should not be listing them anyway (the read RPCs are guardian/member-gated, so an unentitled caller does not receive the row in the first place). There is **no plaintext-name fallback** and no "[encrypted]" placeholder that leaks existence beyond what the gate already allows — fail-closed means the entitled audience sees the name and nobody else does.

### 5.4 The default mint name

Today, enrolment mints a local default `"Member XXXX"` (`EnrolmentModel.defaultName()`, first 4 hex of a UUID) shown under a dashed underline and renamed inline — never a blank form (CLAUDE.md "never make users fill in blank forms"). Under E2EE names this is **unchanged from the user's point of view** and trivially compatible:

- The default `"Member XXXX"` is a perfectly ordinary string. It is sealed under the content key exactly like any name. There is no "local placeholder vs encrypted" split to design — **the default name is encrypted immediately**, the same instant the person is sealed, because the person is created with whatever name is current (default or user-typed) and that string is sealed once.
- The flow is: person minted locally with the default name → user may rename inline before/at save → on the dual-write the *current* name (default or edited) is sealed under the content key and sent as ciphertext to `create_person`. There is never a moment where the server holds the readable default either; even "Member 7QF2" goes up as ciphertext (it is not PII, but the path is uniform — no special-casing).
- The server-side **placeholder in the retired `display_name` column** (§5.1, `Person <id-stub>`) is a *different* thing from the app's user-facing default; the two never need to agree. The app shows its decrypted name; the server's placeholder is just a non-null non-PII filler in the soon-to-be-dropped column.

So: the mint-name behaviour, the dashed-underline inline rename, and "no blank forms" all carry over with no change; the only difference is that the chosen name is sealed before it leaves the device.

### 5.5 Migration of existing rows

The server **cannot** encrypt existing plaintext names — it has no keys (that is the whole point). So re-encryption is **client-driven**. Existing rows have `display_name` (plaintext) populated and `display_name_ciphertext` NULL until a client that holds the content key rewrites them.

**Strategy: lazy re-encryption on next write, with an opportunistic backfill, never a server-side bulk job.**

1. **New column added nullable.** `display_name_ciphertext` starts NULL for every pre-existing row. `display_name` still holds the legacy plaintext during the window.
2. **Lazy on next write.** The next time a guardian's client touches a person it holds the content key for — a rename, a re-enrol, or simply loading the roster (which recovers the content key anyway, §5.3) — it backfills: seal the current name under the content key and call `update_person` with the ciphertext. After that call the row has ciphertext and the plaintext can be ignored.
3. **Opportunistic one-time backfill on roster decrypt.** Because the member/owner roster-decrypt path already recovers each person's content key, the client can, on first run of the new build, walk the persons it can decrypt and, for any whose `display_name_ciphertext` is NULL (server signals this — see below), seal the name it already has (from the local `RosterStore`, which still holds the plaintext name today) and push the ciphertext. This converts a guardian's whole roster the first time the app opens, without a special migration screen.
4. **What the server shows until a row is converted.** For an unconverted row, `display_name_ciphertext` is NULL and `display_name` holds the legacy plaintext. The read RPC returns the ciphertext column; when it is NULL the client falls back to the **local** plaintext name it already has (the local roster is the current source of truth for names on the enrolling device) and treats the row as "needs backfill". The server keeps the legacy plaintext readable only until the final-drop migration — this is the honest, stated cost of a client-driven migration: **the plaintext name remains server-visible for already-enrolled people until that person's owning client next runs the new build and backfills.** New enrolments are ciphertext-only from day one.
5. **Final drop.** Once telemetry/inspection shows all live rows have non-NULL `display_name_ciphertext` (or after a defined grace window), a final migration drops `person.display_name`. Until then the cutover is reversible.

A server-readable signal that a row is unconverted is just `display_name_ciphertext IS NULL`; the read RPC can expose a boolean `name_needs_backfill` (derived, not PII) so the client knows to backfill without shipping the legacy plaintext down unless it asks. (Whether the read RPC returns the legacy plaintext at all during the window, or whether the client relies solely on its local roster for legacy names, is an §8 question — the privacy-maximal choice is to **never** return the legacy plaintext over the wire and rely on the local roster for backfill.)

### 5.6 Error handling and fail-closed behaviour

Consistent with CLAUDE.md "no silent fallbacks" and the protocol's fail-closed stance:

- **Seal failure on write** (cannot produce ciphertext — content key unavailable, crypto error): the write **fails loud**. We do not fall back to sending a plaintext name to the server. `create_person` / `update_person` without a valid ciphertext is an error surfaced to the UI (via `AuthDiagnostics`, like the existing enrolment fail-loud path), not a degraded write.
- **Open failure on read** (cannot decrypt a name — caller not entitled, tampered/truncated ciphertext): **fail closed** — the name is not shown for that row. AES-GCM is authenticated, so a tampered ciphertext fails `open` rather than yielding attacker-chosen text. An entitled caller seeing a decrypt failure indicates corruption/version-mismatch and is logged privacy-safely (error case + byte length only, mirroring `GroupKeyService.log`), never the bytes.
- **NULL ciphertext on read** (unconverted legacy row): not an error — the client uses its local plaintext name and backfills (§5.5).
- **No exception-driven control flow across the RPC boundary** (data-model.md §7.1): the read RPC returns rows with possibly-NULL ciphertext and a backfill flag; the client branches on the data, not on a thrown error.

### 5.7 Testing approach

- **Crypto round-trip (unit, CI/sim):** seal a name under a content key, open it, assert equality; assert a wrong content key fails to open; assert a tampered ciphertext fails `open` (authenticated). Reuses the `BlobCryptoTests` style.
- **Writer (unit, with a `PersonProvisioningApi` test double):** `EnrolmentBackendWriter` sends a **ciphertext** param to `create_person` (assert the param is not the plaintext name; assert it decrypts back to the name under the session content key). Assert a seal failure makes the write throw (fail-loud), never a plaintext fallback.
- **Roster decrypt (unit):** extend `GroupKeyService.decryptRoster` coverage so a name sealed under the same content key as the templates decrypts in the same pass; assert a row whose content key the member does not hold yields **no name** (fail-closed), matching the existing skip behaviour.
- **Server (live Postgres, the bytea/base64 gotchas):** the param is `text` base64 + `decode()` in-SQL (assert stored bytes are not double-encoded base64 — stored size ≈ name length + 28, not ~4/3× that); the read RPC `encode(...,'base64')` round-trips through the client's `.ignoreUnknownCharacters` decode. These only reproduce on real Postgres (mocks never emit the newlines / never double-encode), so a live-backend test is mandatory, per the two memories.
- **Migration (live Postgres + sim):** a legacy plaintext row (`display_name_ciphertext` NULL) is read with the backfill flag set; a client backfill writes the ciphertext; a second read returns it; assert the final state has the real name only in ciphertext.
- **Two-user / multi-member (device-truth, deferred to the device rig):** member B, who holds the group key and content key for an opted-in person, decrypts the person's **name** as well as their face; a non-member receives no row. Per the two-user rig memory, true Enclave/Click behaviour is device-only.

## 6. The follow-on sweep — the remaining fields

After names ship, the same pattern extends mechanically. Each field is encrypted under the key whose audience already matches (the §3 principle); none introduces new key material.

- **`person.age_band` → the person's content key.** Identical mechanism to the name: a new `age_band_ciphertext bytea`, sealed under the same content key, decrypted in the same roster/owner pass. The legacy `age_band` enum column is retired the same way the name column is (placeholder `unknown` during the window, dropped last). One wrinkle: `age_band` currently drives a server-side re-enrolment-cadence concept (data-model.md §3.1 references PROTOCOL §4.5), but cadence is computed **on-device**, so the server does not need to read age band — confirm no RPC branches on it before encrypting (it appears server-structural only as a default, not a gate). Ships in the same family-2 sweep as the name; both `create_person`/`update_person` already touch both fields.

- **`click.name` → the Click group key.** New `click.name_ciphertext bytea`. Sealed by the admin (who holds the group key) at `create_click` and `update_click`; decrypted by any member from the held group key. The retired `click.name` text column gets a placeholder (`Click <id-stub>`). Group-key versioning: the Click name is sealed under the **current** group key version; on rotation it is **re-sealed under the new version** in the same `rotate_group_key` carry-over that re-wraps content keys (it is one more small ciphertext to carry — cheap, §6.4-style). Read path: members already fetch their group-key wraps; a `fetch_click(click_id)` / list-my-clicks read returns the name ciphertext + the version it is sealed under, and the member opens it with the held key of that version. RPC params follow the same `text`-base64 + `decode()` rule.

- **`premises.label` and `premises.polygon` → the Click group key.** New `label_ciphertext bytea` and `polygon_ciphertext bytea` on `premises`, sealed under the owning Click's group key by the admin at `add_premises` / `add_event_premises` / `update_premises`, decrypted by members. **This is the bigger change** because point-in-polygon currently runs on-device against a server-visible plaintext polygon (data-model.md §5.1), and premises-encryption is *already a named v2 deferral* (data-model.md §9.4; PROTOCOL §5.5) — so this part graduates the v2 premises-encryption item into the sweep. The geofence evaluation stays on-device; it simply runs against the **decrypted** polygon. The group-key rotation carry-over re-seals these too. Because this reverses a documented v2 deferral, it gets its own ADR-style note when the sweep is planned.

- **`optin.consent_ref` → content key (recommended) or group key.** Minor. The consent ref is a per-(person, Click) note; the **person's content key** is the natural choice (the audience that can recognise the person can read why they were opted in), and it avoids a group-version dependency. New `consent_ref_ciphertext bytea`, sealed under the content key at `opt_in_person`. One caveat: `export_click_consent_csv` (the school compliance artefact, data-model.md §7.9) currently assembles consent refs **server-side** into a CSV. If consent refs are encrypted, that CSV must be assembled **client-side** by an admin who can decrypt (or the export returns ciphertext the client decrypts and renders). This is the one place encrypting a field changes a server-side feature, and it must be designed with the consent-CSV in the same sweep (CLAUDE.md "the triggering feature ships its own protocol updates").

Sweep ordering recommendation: **age_band** (trivial, same family-2 touch as names) → **click.name** (group-key pattern, new read RPC) → **premises** (graduates the v2 deferral; biggest, own ADR) → **consent_ref** (touches the consent CSV; design with the export). Each is independently shippable.

## 7. PROTOCOL.md and data-model.md deltas

Per CLAUDE.md, the triggering feature owns these. `PROTOCOL.md` lives in the **separate public repo** `/Users/chm/dev/myclick-protocol/PROTOCOL.md` — this spec **proposes** the additions; it does **not** edit that repo. `data-model.md` lives in this repo and is edited when the slice lands (docs direct to main).

### 7.1 Proposed PROTOCOL.md additions (public repo — do not edit here)

- **New §: "App-domain PII at rest."** State the principle: human-readable PII (names, labels, polygons, consent refs) is sealed under the **same key whose audience already governs the associated biometric or Click** — person fields under the content key, Click/premises fields under the group key — introducing **no new key material**. The server holds only ciphertext for these fields.
- **§3 (key hierarchy):** add a sentence that the content key protects "the person's template set **and the person's app-domain PII (display name, age band)**," and the group key protects "the Click's roster wraps **and the Click's app-domain PII (name, premises label/polygon)**." This widens what each key locks without changing the hierarchy.
- **§4.x (the wrap chain):** note that the per-person content key now also seals the name/age-band ciphertext (one AEAD seal per field under the content key); no change to the wrap multiplicity (still "one embedding, many locks" — the PII rides the same content key).
- **§5 (what the server can/cannot see):** move display name (and the sweep fields) from the **can-see** list to the **cannot-see** list; explicitly keep `auth_ref` (login email) and the structural enums on the can-see list (the conceded metadata). Update §5.5 (premises-encryption) to reflect that premises labels/polygons graduate from v2-deferred into the sweep.
- **Name the AEAD:** the biometric hierarchy's AEAD mode is currently an inference (VaultCryptoService notes "GCM is named only for the device store/sidecars"). This slice seals PII with **AES-256-GCM** under the content/group key; fold a one-line statement that the content/group-key field seals use AES-256-GCM, closing the §4.8/§8.8 gap the code already flagged.

### 7.2 data-model.md additions (this repo — edited when the slice lands)

- **§3.1 (Person):** `displayName` is stored **encrypted** (`display_name_ciphertext`, sealed under the person's content key); the legacy `display_name` text column is a non-PII placeholder during migration and is dropped in a later migration. (Sweep: same note for `age_band`.)
- **§4 (Crypto-artifact storage):** add that the content key now seals the person's name/age-band PII in addition to templates; the group key seals Click/premises PII (sweep). The `ContentKeyWrap` mechanics are unchanged — the PII is extra ciphertext under the same key, not a new wrap.
- **§7.3 (Family 2 RPCs):** `create_person` / `update_person` take **base64 name ciphertext** (`text` param + `decode(...,'base64')` in-SQL), not plaintext. Add the name-returning read path (extended roster read or `fetch_person`), returning base64 ciphertext.
- **§8 (Access control):** note the read RPCs return ciphertext; entitlement to *decrypt* a name is identical to entitlement to recognise the person (content-key possession) — access-gated to membership/guardianship, secrecy-gated by the key, matching §8.3.
- **§9 (Open/parked):** record the migration window (plaintext name server-visible for an already-enrolled person until their client backfills), optional length-padding, and the consent-CSV client-side-assembly consequence (sweep).
- **§5.1 / §9.4:** update the premises-encryption note (graduates from v2 deferral into the sweep).

## 8. Open questions

1. **Read RPC shape for names.** Extend `fetch_roster_ciphertext` rows to carry `display_name_ciphertext` (decrypts in the same content-key pass — most efficient, no new RPC), or add a dedicated `fetch_person` / `list_my_persons` read RPC? The roster already member-gates and decrypts; folding the name in is attractive, but the **owner-side** people-card list is guardian-gated (not roster-scoped), so a `fetch_my_persons` read may still be needed for the owner who is not viewing a specific Click's roster. Likely answer: **both** — name ciphertext rides the roster rows for the Click view, and a small guardian-gated `fetch_my_persons` serves the owner's people list. Decide at build.
2. **Legacy plaintext over the wire during migration.** Does the read RPC ever return the legacy `display_name` plaintext during the migration window, or does the client rely **solely** on its local `RosterStore` plaintext for legacy names and never pull plaintext down? Privacy-maximal: never return plaintext; rely on local for backfill. Confirm the local roster always has the name for every server person the device enrolled (it does today, since enrolment writes both).
3. **Length padding.** Pad names to fixed buckets before sealing to hide approximate length? Cheap; deferred for the names slice; decide before the premises sweep (a polygon's length leaks more — vertex count).
4. **Co-guardian rename via group key.** v1 scopes rename to the owner (vault-recovered content key, matching the `update_person` `is_guardian` gate). Do co-guardians who are Click members get a group-key-recovered rename path? Follow-on; not in the names slice.
5. **consent_ref under content vs group key** (§6) and the **consent-CSV** server-to-client assembly consequence — design in the consent sweep, not now.
6. **age_band server-structural use.** Confirm no live RPC branches on `age_band` before encrypting it (cadence is on-device); if one does, that path moves on-device first.

## 9. Slice boundary and what ships when

- **This slice (Names First):** `person.display_name` only — storage (new ciphertext column + retired-to-placeholder text column), `create_person` / `update_person` taking base64 ciphertext, a name-returning read path, encrypt-on-write (enrolment + rename-via-vault-recover), decrypt-on-read (roster + owner), client-driven lazy migration, mint-name unchanged, fail-closed everywhere, the live-Postgres bytea/base64 tests, and the PROTOCOL.md (proposed) + data-model.md deltas for the name. A complete, demonstrable "the server can no longer read children's names" win.
- **Follow-on sweep (documented, separate slices):** `age_band` (with names' family-2 touch), `click.name`, `premises.label` + `polygon` (graduates the v2 premises-encryption deferral; own ADR), `optin.consent_ref` (with the consent-CSV redesign). Same key-reuse principle throughout; no new key material anywhere.

No app code is written in this design slice. Implementation is a separate, approved piece of work.
