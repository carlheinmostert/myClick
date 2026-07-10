# Recognition — Automatic Premises-Scoped Union (design)

**Status:** Approved design — 2026-06-20. Implemented for Mode A. **Amended 2026-07-10:** the Mode B deferral in this historical slice scope is superseded. Mode B now uses this same automatic premises-scoped union, resolved from the signed-in photographer's accepted `can_capture` grants (including unrestricted Clicks) and frozen at batch start. Normative mechanism: `myclick-protocol` §7.9, [PR #11](https://github.com/carlheinmostert/myclick-protocol/pull/11).

This spec replaces Mode A's single manually-stamped "active Click" recognition context with the model the founding brief and `PROTOCOL.md` already describe: **recognition is computed from photographer identity, automatically.** The recognition set is the *union* of every Click the photographer can capture under, each scoped by its *premises* (location), de-duplicated by person. There is no shutter-time Click picker; a viewfinder chip shows which Clicks are contributing right now, and post-shutter review allows per-capture Click exclusion.

The product model does not change here — it is locked in the founding brief (§4–§5), `CLAUDE.md` (key domain model), `docs/data-model.md` (§3, §5, §7), and `PROTOCOL.md` (§7). On the contrary, this spec brings the *code* into line with the *already-written* protocol: `PROTOCOL.md` §7.1/§7.4/§7.6/§7.8 already say recognition is "the union of the photographer's `can_capture` Clicks that are active at the current location." The single-active-Click mechanism (`clickStamp.activeClickID`) was always documented as a Slice-1 bridge to be removed; this is the removal.

## Table of contents

1. [Context: what exists today and the exact gap](#1-context)
2. [Scope of this slice](#2-scope)
3. [The target recognition-set computation](#3-computation)
4. [The crypto / data path: decrypt-and-merge across N Clicks](#4-crypto)
5. [Premises geofencing on-device](#5-geofencing)
6. [Performance: bounding the set, caching, refresh](#6-performance)
7. [The viewfinder chip + post-shutter per-Click exclusion](#7-ui)
8. [What replaces `clickStamp.activeClickID` (enrolment vs recognition)](#8-clickstamp)
9. [Error and edge handling](#9-errors)
10. [Testing approach](#10-testing)
11. [`PROTOCOL.md` deltas (separate repo — proposed, not edited here)](#11-protocol)
12. [`docs/data-model.md` deltas](#12-data-model)
13. [Decisions (the calls we locked)](#13-decisions)
14. [Non-goals (deliberately deferred)](#14-non-goals)
15. [Open follow-ups](#15-followups)
16. [References](#16-references)

---

## 1. Context: what exists today and the exact gap {#1-context}

Today, Mode A recognition decrypts exactly **one** Click's roster:

- `BackendRosterProvider.currentRoster()` (`ios/MyClick/Backend/BackendRosterProvider.swift`) reads `accountID` from the auth session, then `clickStamp.activeClickID(forAccount: accountID)` for the single stamped Click, then `crypto.decryptRoster(clickID:)` for *that one Click*. Anything else is a fail-closed empty roster (`.signedOut`, `.noActiveClick`, `.decryptFailed`, `.emptyRoster`).
- `clickStamp` is `AppSettingsClickStampStore`, backed by `UserDefaults` (`AppSettings.storedActiveClickID(forAccount:)`). The stored id is set exactly once, by `AccountProvisioner.ensureFirstClick`, to the auto-minted **family** Click — and its own docstring calls it "the Slice-1 idempotency bridge … To be replaced by a server-side list-my-clicks RPC (backlog)."
- `GroupKeyService.decryptRoster(clickID:identity:)` (`ios/MyClick/Crypto/GroupKeyService.swift`) does the real crypto for one Click: `fetchHeldGroupKeys` (unwrap each group-key version under the Enclave identity key), then `fetchRosterCiphertext`, then per-row unwrap-content-key → open-embedding, preferring the newest held version per `(person, templateIndex)` slot. Fail-closed throughout: a version not held, or a wrap that won't open, contributes nothing.
- `ViewfinderModel.refreshRoster()` (`ios/MyClick/Viewfinder/ViewfinderModel.swift`) calls `backendRoster.currentRoster()`, installs the snapshot under `rosterLock`, and publishes the outcome banner. It runs on launch (`start()`), on the teach hook (corrected templates), and is intended for foreground/sign-in/opt-in.

What is **missing** — and exactly what this spec fills:

1. **The membership read.** The staging client already has `ApiClient.listMyClicks() -> [MyClickRow]` (calling `list_my_clicks`), and `MyClickRow` already carries `clickID, category, canCapture, isAdmin, state, memberCount`. **`list_my_clicks` exists on the Supabase *staging* branch but not yet on production-main** — it rides the same staging→main promotion gate as the rest of Slice 2–4. This is the data we union over.
2. **A premises read.** The `premises` table exists (`id, click_id, kind {permanent|event}, label, polygon jsonb, start_at, end_at, created_at`) and has write RPCs (`add_premises`, `add_event_premises`, `update_premises`, `delete_premises`) — but **there is no read RPC** (`list_my_premises` / `list_premises` confirmed absent). The client cannot currently discover a Click's polygons. This slice adds that read.
3. **The on-device location check.** No `CoreLocation` usage gates recognition today.
4. **The union itself.** `BackendRosterProvider` decrypts one Click; nothing merges N rosters or de-dups people across Clicks.

The crypto is already multi-Click-capable: `decryptRoster` is *per-Click* and pure, so the union is "call it for each applicable Click and merge," not new cryptography.

## 2. Scope of this slice {#2-scope}

**In:**
- Recognition set = union of the photographer's `can_capture` Clicks, scoped by premises, de-duplicated by person.
- An on-device point-in-polygon location gate: a Click with premises contributes only inside its polygons; a Click with **no** premises contributes everywhere (the unrestricted "party of friends" case), behind the stark always-on warning.
- A premises **read** path (new RPC + client wrapper + on-device evaluator).
- The viewfinder chip listing the currently-contributing Clicks; post-shutter per-capture Click exclusion.
- Retiring `clickStamp.activeClickID` from *recognition*, while keeping enrolment's "home (family) Click" target intact under a clearer name.

**Out at the time of this slice (see §14):**
- Mode B was deferred from this implementation slice. **Superseded 2026-07-10:** it now uses the same automatic union, frozen at import-batch start; there is no manual picker.
- No event-premises `start_at/end_at` *scheduling* UI; the on-device evaluator already honours the window (the `event` kind is time-bounded), but authoring events stays as-is.
- No `EventExclusion` per-child opt-out enforcement in recognition (the roster already excludes a non-approved child; event-level exclusion is a later premises refinement).
- No background/always-on location, no geofence wake. Location is sampled only while the camera is foreground-active (§5).
- No premises-encryption (v2; `PROTOCOL.md` §5.5 / data-model §5.1 note premises are server-visible plaintext in v1).
- Progressive *visual* polish of the chip beyond "which Clicks are contributing"; ANN indexing (not needed at v1 scale, §6).

## 3. The target recognition-set computation {#3-computation}

The new `BackendRosterProvider.currentRoster()` becomes an N-Click union. The shape stays the same — it still returns a `RosterSnapshot` (a `[EnrolledPerson]` plus an outcome) and **never throws** — but the body changes from "one Click" to "the applicable subset of my Clicks." In plain terms:

1. **Am I signed in?** No account id → `.empty(.signedOut)`. (Unchanged.)
2. **List my Clicks.** Call the membership read (`listMyClicks`). Keep only rows where `canCapture == true` **and** `state == .active` — these are the Clicks I am entitled to take photos under right now. (A pending membership, or one where I have not accepted the photographer role, contributes nothing — the two-sided `can_capture` grant is the gate.)
   - If the entitled set is empty → `.empty(.noCaptureClick)` (replaces today's `.noActiveClick`).
3. **Resolve premises per Click.** For each entitled Click, fetch its premises (cached; §6). Partition the entitled Clicks into **applicable** vs **out-of-scope**:
   - **No premises** → *always applicable* (unrestricted scope — the warned, always-on case).
   - **Has premises** → applicable iff the current device location is inside **any** active polygon of that Click (union semantics across that Click's own polygons; data-model §5.1). An `event` polygon counts only within its `start_at…end_at` window.
   - If location is required by at least one Click but is **unavailable** (permission denied, no fix yet), those location-gated Clicks are treated as **not applicable** — fail-closed: we never assume "inside" without a fix. No-premises Clicks are unaffected (they need no location).
4. **Decrypt + union the applicable Clicks.** For each applicable Click, decrypt its roster (`crypto.decryptRoster(clickID:)`), fail-closed per Click (§4). Merge the per-Click `[UUID: [Data]]` results into one map, **de-duplicating by `personID`** (§4 describes the slot-level merge — a person opted into several applicable Clicks yields one template set, not duplicates).
5. **Reconstruct + outcome.** Rebuild `[EnrolledPerson]` exactly as today (names from the local id→name bridge, templates from the decrypted blobs, drop capture-less people). The outcome is:
   - `.ready(contributing: [ClickRef])` when at least one person was reconstructed, carrying *which Clicks contributed* (drives the chip, §7);
   - `.emptyRoster` when applicable Clicks decrypted but nobody is opted in;
   - `.outOfPremises` when I have entitled Clicks but none currently apply (all are premises-gated and I'm outside every polygon, or location is unavailable) — a distinct, honest banner: "Your Clicks only recognise at their places — everyone's blurred here";
   - `.decryptFailed` only when applicable Clicks existed and *every* decrypt failed (a genuine crypto/transport fault), distinct from "correctly empty."

The Matcher / threshold / `RecognitionPipeline` consume the unioned `[EnrolledPerson]` byte-for-byte unchanged — only the *source and breadth* of the roster moved, exactly as Slice 3 moved it from local-plaintext to single-Click-decrypted.

### 3.1 De-duplication by person

A person can be opted into several of my applicable Clicks (a child in both "My family" and "Greenfield 3B"). The union must yield **one** `EnrolledPerson` per `personID`, not one per Click — otherwise the Matcher scores the same face twice and the roster matrix bloats. De-dup happens at the **slot level** during the merge (§4.2): the same `(personID, templateIndex)` reached through two Clicks is one template, and we keep one copy. The reconstructed person carries the union of their distinct template slots across all contributing Clicks.

## 4. The crypto / data path: decrypt-and-merge across N Clicks {#4-crypto}

### 4.1 No new cryptography

`GroupKeyService.decryptRoster(clickID:identity:)` is already a pure, per-Click function: it fetches the held group keys for *that* Click, fetches *that* Click's roster ciphertext, and returns `[personID: [templates]]`, fail-closed. The union calls it once per applicable Click. Each call independently:
- unwraps only the group-key versions the member actually holds (a removed member holds nothing for the live version → contributes nothing — revocation still works per-Click, `PROTOCOL.md` §9.1);
- skips any row whose version it doesn't hold, or whose content-key/embedding wrap won't open;
- prefers the newest held version per slot.

This means **fail-closed is per-Click and compositional**: one Click failing to decrypt (transport error, no held key, simulator software-key unwrap failure) removes *that Click's* contribution and nothing else. The union of the survivors is still correct and safe. A wrong-key match is structurally impossible — a key that doesn't open a wrap yields no template, never a different template.

### 4.2 Where the merge lives

The per-Click decrypt boundary stays inside `GroupKeyService`/`CryptoCore` (unchanged). The **merge** is a new, thin, pure step in the recognition-set assembly (the natural home is `BackendRosterProvider`, or a small `RosterUnion` helper it owns). The merge is plaintext-template bookkeeping, not crypto:

- Input: an array of `(clickID, [personID: [Data]])` from the applicable Clicks (each already fail-closed).
- Keyed by `personID`, then by template slot. The same person reached through two Clicks contributes their templates once; identical slots collapse. (Because the phone owns the person id end-to-end — migration 0013 — the same child has the *same* `personID` in every Click, so de-dup is a plain id match, nothing to reconcile.)
- Output: one `[personID: [Data]]`, plus the set of `clickID`s that actually contributed at least one person (for the chip and the `.ready(contributing:)` outcome).

### 4.3 Zeroing and session lifetime (unchanged guarantee)

`PROTOCOL.md` §7.3 still holds: the decrypted plaintext lives only in memory, for the session, and is zeroed at session end. The union does not write any plaintext roster to disk; the only on-disk cache is the **encrypted** roster (server-side ciphertext, fetched per Click). §7.4's "recomposes within a session" clause is now literally what the code does: as premises boundaries are crossed, a Click's portion is decrypted-in or zeroed-out of the in-memory union (§6.3), and the session persists.

### 4.4 Held-key cost is per applicable Click

Each applicable Click pays one `fetch_my_group_key_wraps` + one `fetch_roster_ciphertext` round-trip and the Enclave unwraps for its versions. Premises scoping (§5) is precisely what keeps this bounded: an 800-person school Click's keys and roster are only fetched/decrypted **at the school**, never while you're at a friend's braai. This is the performance lever (§6), not just a UX nicety.

## 5. Premises geofencing on-device {#5-geofencing}

### 5.1 The check

Premises gating is a **point-in-polygon** test, evaluated **entirely on-device** (data-model §5.1: "Point-in-polygon evaluation runs on-device; there is no server-side geo engine"). The `premises.polygon` is GeoJSON (`{type:"Polygon", coordinates:[[[lon,lat],…]]}`, exterior ring first), matching the existing `GeoJSONPolygon` type. A Click is in-scope iff the current location is inside **any** of its active polygons (union across that Click's polygons; `event` polygons additionally require `now ∈ [start_at, end_at]`).

A small, pure, unit-testable evaluator (ray-casting / winding-number against the exterior ring; v1 ignores holes, which we don't author) takes `(coordinate, [Premises]) -> Bool`. It is deterministic and trivially testable on the simulator with seeded coordinates — the only part of this slice that *is* sim-testable truth (the crypto/Enclave half is device-only, §10).

### 5.2 Where location comes from, and how often

- **Source:** `CoreLocation` (`CLLocationManager`), **foreground-only**, requested **only when the camera is active** and **only if at least one entitled Click has premises** (a user whose Clicks are all unrestricted never triggers a location prompt — the all-friends case stays zero-permission).
- **Authorization:** request *When In Use* (never *Always*; no background location). If denied or restricted, premises-gated Clicks are simply never applicable (fail-closed §3 step 3), and the viewfinder shows an honest banner explaining that location is off so place-scoped Clicks can't contribute. No-premises Clicks are unaffected.
- **Cadence:** a coarse fix is enough (we're testing membership of a school-sized polygon, not navigating). Sample on camera-activation and on a low-frequency/`significant-change`-style update while foreground-active; debounce so we re-evaluate scope at most every few seconds, not per frame. Crossing a boundary triggers a roster recomposition (§6.3).
- **Lifetime:** location updates stop the instant the camera is no longer the active recognition surface (same boundary as the recognition session, `PROTOCOL.md` §7.4). No location is sampled in the background.

### 5.3 Privacy of location

Location **stays on the device.** It is used only as an input to the on-device point-in-polygon test; the resolved coordinate is never sent to the server, never logged with the photo, never persisted. The server already holds the polygons (plaintext, v1) but **never learns where the device is** — it cannot, because the geo test runs locally and only the *resulting* per-Click applicability (which never leaves the device either) drives decryption. This preserves the privacy posture: the server can infer a Click *has* a school polygon, but not that *you are at it*. (Recorded as a one-line privacy claim in the spec and the protocol delta, §11.)

### 5.4 The unrestricted-Click warning

A Click with **no premises** contributes **everywhere** — by design (the party-of-friends case: zero switching, the camera just recognises your friends wherever you are). This is powerful and must be honest: creating or having an unrestricted Click carries the **stark always-on warning** the founding brief and data-model call for ("This Click recognises its people anywhere, all the time, with no place limit"). The warning is surfaced at the Click level (where premises are configured), not at the shutter — the recognition path simply honours the absence of premises. This spec does not add the warning UI (it belongs to the premises-authoring surface, a sibling slice); it records the requirement so the union's "no premises ⇒ everywhere" rule is never silently powerful.

## 6. Performance: bounding the set, caching, refresh {#6-performance}

### 6.1 Premises is the cost bound

The single most important performance property: **we only decrypt the Clicks whose premises currently apply.** An out-of-scope Click pays *zero* decrypt cost — no `fetch_roster_ciphertext`, no Enclave unwraps, no matrix rows. This is what makes "one human in many Clicks, one of them an 800-person school" tractable: at home, only the small family (and any unrestricted) Clicks load; at school, the school Click loads and the family stays loaded. `PROTOCOL.md` §7.7 already commits to brute-force vectorised cosine matching being "more than fast enough for v1 scale … thousands of templates"; premises scoping keeps the *active* union inside that envelope.

### 6.2 Caching

Two caches, both honoring "encrypted-at-rest only on disk; plaintext in-memory per session":

- **Membership + premises (metadata, plaintext, cheap):** `listMyClicks` and the new premises read are small and change rarely. Cache them in-memory for the session with a short TTL and an explicit invalidation hook (re-fetch on app foreground, on a Click membership change, on opt-in, on the teach hook — the same triggers `refreshRoster` already responds to). These are app-domain metadata (not biometrics); they can be cached without weakening any guarantee.
- **Decrypted roster (plaintext templates, in-memory only):** keep the per-Click decrypted contribution keyed by `clickID` in the in-memory union, so crossing a boundary recomposes incrementally (drop one Click's slice / add another) rather than re-decrypting everything. Honors `PROTOCOL.md` §7.4's "recomposes within a session" and §7.6's progressive loading. Zeroed at session end and whenever a Click drops out of scope.

### 6.3 Refresh / recomposition triggers

`refreshRoster()` becomes the union refresh. It (or a scope-change variant) runs on:
- camera activation / app foreground / sign-in (full recompute);
- a **premises boundary crossing** (location update changes which Clicks apply → recompose: decrypt newly-applicable Clicks, zero newly-out-of-scope ones);
- an enrolment opt-in or a teach correction (existing triggers — refresh the affected Click's slice);
- a membership change (a Click gained/lost `can_capture`, or was joined/left → re-list + recompute).

Progressive loading (§7.6) is preserved: the family Click (and unrestricted small Clicks) decrypt first and fastest, behind the ~200–400 ms camera-hardware init; a large school roster fills in over tens of ms; until a Click's slice is ready, its people are briefly over-obscured — always the safe direction.

## 7. The viewfinder chip + post-shutter per-Click exclusion {#7-ui}

This is a **UI surface, not a full build** — the spec fixes the contract; the visual implementation is a build step.

### 7.1 The contributing-Clicks chip

A small viewfinder chip shows **which Clicks are contributing to recognition right now** — driven by the `.ready(contributing: [ClickRef])` outcome (§3). It answers "whose people will this camera recognise here?" at a glance, and it is how the automatic, no-manual-toggle model stays legible: instead of the user *choosing* a Click, the chip *reports* the live union. Examples: "My family" alone at home; "My family + Greenfield 3B" at the school; "My family + Braai crew" (unrestricted) at a friend's. It honours the monochrome/single-accent app rule (no colour-coding; per project design law). Tapping it can reveal the list and the reason a Click is/ isn't contributing (in-scope, out-of-scope, location-off), but the chip itself does not switch anything — there is nothing to switch.

### 7.2 Post-shutter per-capture Click exclusion

After the shutter, the review surface (the Light Table / post-shutter review) lets the user **exclude a contributing Click for that one capture** — e.g. "this shot was at the school but I don't want the school cohort recognised in it." Exclusion is **per-capture and forward** only: it re-runs the obscure decision for that photo with the excluded Click's people removed from the recognition set (so they become obscured), before the develop/commit step. It never changes the standing union or any other photo. This composes with the existing fail-closed review model — excluding a Click can only *add* obscuring, never reveal anyone. (The detailed Light Table wiring is a build step; the contract is: review carries the set of contributing Clicks, and toggling one off re-decides that capture.)

## 8. What replaces `clickStamp.activeClickID` (enrolment vs recognition) {#8-clickstamp}

`clickStamp.activeClickID` currently serves **three** roles. They must be cleanly separated, because two survive and one dies:

1. **Recognition context (DIES).** Recognition no longer reads a single active stamp at all — it computes the union (§3). Every `clickStamp.activeClickID` read on the recognition path (`BackendRosterProvider`) is removed.
2. **Enrolment target — the home (family) Click (SURVIVES, renamed).** `EnrolmentBackendWriter.write(...)` opts a freshly-enrolled person into a *specific* Click — and it must remain the account's **family** Click, not "whatever's active." Enrolment writes a *person* into the *family* Click; recognition *reads* the union of all `can_capture` Clicks. These are different concerns and must not share a name. Introduce an explicit **`homeClickID(forAccount:)`** (the account's family Click) and have enrolment use *that*, decoupled from any notion of an "active" recognition Click. Mechanically it can still resolve to the same stored id `AccountProvisioner.ensureFirstClick` persists, but the *name and intent* are "the family Click I enrol my own people into," not "the Click the camera is currently using."
3. **First-Click idempotency stamp (SURVIVES, unchanged).** `AccountProvisioner.ensureFirstClick` still uses a persisted family-Click id as its "did I already mint the family Click?" bridge (its own docstring's "v1 bridge," pending a server-side list-my-clicks read). This is orthogonal to recognition and keeps working. (With `list_my_clicks` now in the staging schema, a follow-up can replace this bridge with a server read — noted in §15, not done here.)

**Net:** rename the *concept* from "active Click" (a recognition idea) to "home / family Click" (an enrolment + provisioning idea). `BackendRosterProvider` stops depending on `ClickStampStore` entirely; `EnrolmentBackendWriter` and `AccountProvisioner` depend on a `HomeClickStore` (the same persisted id, clearer contract). No second family Click is ever minted; enrolment never writes into a non-family Click implicitly.

> **Cross-Click opt-in is unaffected.** Opting an *already-enrolled* child into a *different* Click (the Slice-1 cross-Click flow, ADR-0011) is an explicit, admin-mediated action that already names its target Click — it never used the active stamp. Only *self-enrolment's* default target is being clarified here.

## 9. Error and edge handling {#9-errors}

Every path is fail-closed (obscure everyone) and every degraded state is *loud, not silent* (`CLAUDE.md` no-silent-fallbacks). The union introduces a few new honest states:

- **Signed out** → empty roster, "sign in to recognise your Click."
- **No `can_capture` Click** → empty, "no Click yet — everyone's blurred."
- **Entitled Clicks exist, none in scope here** (`.outOfPremises`) → empty, "your Clicks only recognise at their places — everyone's blurred here." (New, honest about *why* — the place, not a failure.)
- **Location permission off, but premises-gated Clicks exist** → those Clicks can't contribute; banner explains location is off; any unrestricted Clicks still work. Fail-closed: never assume "inside."
- **Some Clicks decrypt, some fail** → the survivors form the roster; the failure is logged privately (no key/plaintext bytes, matching the existing `GroupKeyService` logger discipline) and, if a contributing Click was expected but failed, a soft banner notes a Click couldn't be reached. The camera is never *more* permissive because of a failure.
- **Every applicable Click fails to decrypt** (`.decryptFailed`) → empty, "can't reach your Clicks right now — everyone's blurred to be safe." (The simulator's software-key unwrap failure still lands here — expected, §10.)
- **A person in multiple Clicks** → de-duplicated to one `EnrolledPerson` (§3.1); never double-scored.
- **A Click's premises read fails** → treat that Click as *not applicable* (fail-closed: we can't prove you're inside, so we don't load it), logged; it re-applies when the read succeeds.
- **Malformed polygon / empty coordinates** → that polygon never matches (the evaluator returns false), so the Click is treated as out-of-scope, never as everywhere. (A Click with *zero* premises rows is unrestricted-everywhere; a Click with a *broken* premises row is fail-closed out — these must not be conflated, and the read must distinguish "no premises" from "premises that failed to load.")

## 10. Testing approach {#10-testing}

Recognition truth is **device-only** — the simulator has no Secure Enclave, so the software-key fallback cannot unwrap a device-Enclave-wrapped group key and every `decryptRoster` fails-closed there (this is *expected* and already how the current single-Click path behaves on the sim). The slice splits cleanly into sim-testable pure logic and device-only crypto:

**Sim / unit-testable (pure, no Enclave):**
- The **point-in-polygon evaluator** — seeded coordinates inside/outside/on-edge of seeded polygons; union across multiple polygons; the `event` time-window gate; malformed/empty polygons → false. This is the highest-value unit surface and fully deterministic.
- The **union + de-dup merge** — given mocked per-Click `[personID:[Data]]` results, assert: a person in two Clicks appears once; a failing Click drops out without affecting survivors; identical slots collapse; the contributing-Click set is correct.
- **Scope resolution** — given mocked memberships (`canCapture`/`state`), mocked premises, and a seeded location, assert which Clicks are applicable, and that location-unavailable ⇒ premises-gated Clicks are *not* applicable while no-premises Clicks still are.
- **Outcome mapping** — each input shape → the right `RosterOutcome` and banner string (the existing `banner(for:)` pattern), including the new `.outOfPremises`.
- The mocks follow the existing test doubles (`AccountIDProviding`, `RosterDecrypting`, `ClickStampStore`/the new `HomeClickStore`, plus new `MembershipListing` and `PremisesListing` seams).

**Device-only (real Enclave, real crypto):**
- The end-to-end union: an account in a small family Click + a second `can_capture` Click, both decrypting on a real device, unioning, de-duplicating a shared child, and the camera recognising people from both — verified in-app on an iPhone 17 Pro per the rig laws.
- Premises crossing on a real device (or a location-simulated device run) — at one seeded location only family applies; move the simulated location inside the second Click's polygon and confirm it recomposes in.
- Per the project's device-truth laws: report the build number, numbered test list scoped to what changed, real synthesized truth for verdicts.

(No recognition-bench change is required — the bench scores enrollment/recognition quality on fixtures and is orthogonal to *which Clicks* feed the roster. If a multi-Click fixture is wanted later, it's a separate bench task with `requires-bench-test`.)

## 11. `PROTOCOL.md` deltas (separate repo — proposed, not edited here) {#11-protocol}

`PROTOCOL.md` lives in the public `myclick-protocol` repo (`/Users/chm/dev/myclick-protocol/PROTOCOL.md`), excluded from `myClick/docs`. These are **proposed additions**, to land *with* the implementing feature (per "protocol spec first, code second; the triggering feature ships its own protocol updates"). They are mostly **precision and one new privacy claim** — the union model is *already* described in §7.1/§7.4/§7.6/§7.8; the code is what's catching up.

- **§7.1 (The flow), step 3 — keep, sharpen.** Already says "the union of the photographer's `can_capture` Clicks that are active at the current location." Add a sentence that *active at the current location* means: a Click with premises contributes iff the device is inside one of its active polygons; a Click with **no** premises contributes everywhere (the unrestricted case), and de-duplication is by person id (one template set per person across Clicks).
- **§7.4 (What an active recognition session is) — keep, make literal.** The "recomposes within a session … Clicks drop out of the in-memory roster (their portion zeroed) or join it (their portion decrypted)" clause is now the implemented behaviour; no wording change needed beyond confirming it.
- **§7 — NEW subsection "§7.9 Premises scoping and location privacy."** State plainly: (a) premises gating is an on-device point-in-polygon test against the Click's GeoJSON polygons; (b) the device location is sampled foreground-only, *When In Use*, only when the camera is active and only when an entitled Click has premises; (c) **the resolved location never leaves the device** — it is an input to the local geo test only, never sent to the server, never logged with a photo, never persisted; the server holds the polygons but cannot learn the device's position; (d) fail-closed: an unavailable/denied location makes premises-gated Clicks non-contributing (never assumed inside); (e) an unrestricted (no-premises) Click contributes everywhere and carries the stark always-on warning.
- **§7.6 (Progressive roster loading) — keep.** "Smallest-and-likeliest first … most-recently-used Clicks come next" already describes the union's incremental load; premises scoping is the bound that makes the large-school case load only at the school. Optionally add one line that out-of-scope Clicks pay zero decrypt cost.
- **§7.7 (Matching performance) — keep.** Premises scoping reinforces the "thousands of templates" envelope by keeping the *active* union small; no change to the matching claim.
- **§6.2 — no change.** Group-key distribution/rotation is per-Click and unchanged; the union composes existing per-Click crypto.

## 12. `docs/data-model.md` deltas {#12-data-model}

`docs/data-model.md` lives here (on `main`). Proposed edits, landing with the feature:

- **§5 (Premises) / §5.1 — add the read RPC.** §5.1 already states the on-device union point-in-polygon model. Add to **§7.6 (Family 5 — Premises)** a **read** RPC: `list_my_premises()` (or `list_premises(click_id)`) → returns, for the calling account's Clicks (or one Click), the `premises` rows (`id, click_id, kind, label, polygon, start_at, end_at`). This is the currently-missing read that lets the client evaluate scope on-device. Note: it returns plaintext polygons (v1; premises-encryption is v2, §5.1 / `PROTOCOL.md` §5.5). Confirm whether it scopes to `can_capture` Clicks server-side or returns all-my-Clicks and the client filters (recommend: return premises for all the caller's Clicks; the client already lists memberships and filters by `can_capture`).
- **§7.4 / §7.5 — note the recognition read shape.** The recognition path now composes existing reads: `list_my_clicks` (§ — the membership read, already added in the Slice-1 backend plan) + the new premises read + per-applicable-Click `fetch_my_group_key_wraps` + `fetch_roster_ciphertext` (§7.7, unchanged). Add a short note in §7 that the **camera roster is the client-side union** of `fetch_roster_ciphertext` across the in-scope `can_capture` Clicks — there is no server-side "give me my recognition roster" RPC, by design (the server must never compute the union; it can't decrypt anyway).
- **§3 / model note — "active Click" → "home Click."** Where the data-model or its prose refers to a single "active Click" for the camera, replace with: recognition has *no* single active Click (it's the premises-scoped union); the per-account persisted Click id is the **home (family) Click**, used as the self-enrolment target and the first-Click idempotency stamp (§8 of this spec), **not** as the camera's recognition context.
- **§5.2 (EventExclusion) — unchanged**, but cross-reference: the on-device evaluator honours `event` windows; per-child event exclusion enforcement in recognition is deferred (§14).

## 13. Decisions (the calls we locked) {#13-decisions}

1. **Recognition is the premises-scoped union of `can_capture` + `active` memberships.** No shutter-time picker. Matches `PROTOCOL.md` §7.1/§7.4 and `CLAUDE.md`.
2. **No-premises ⇒ everywhere, warned.** An unrestricted Click contributes globally (zero switching) behind the stark always-on warning. A *broken* premises row is fail-closed *out*, never treated as unrestricted.
3. **Location is on-device only, foreground-only, When-In-Use, camera-active-only, and only requested if a premises-gated Click exists.** The coordinate never leaves the device. Fail-closed on unavailable location.
4. **De-dup by person id** (the phone owns the id end-to-end), at the slot level during merge.
5. **Per-Click fail-closed composition.** One Click failing removes only its contribution; the union of survivors is correct and safe; a wrong-key match is structurally impossible.
6. **`clickStamp.activeClickID` is retired from recognition** and the surviving roles are renamed to **home (family) Click** (self-enrolment target) and the first-Click idempotency stamp. Enrolment writes into the family Click; recognition reads the union — separate concerns, separate names.
7. **No new cryptography.** The union composes the existing per-Click `decryptRoster`.
8. **The chip reports; it does not switch.** Post-shutter exclusion is per-capture, forward-only, and can only add obscuring.
9. **`list_my_premises` is a new read RPC** (premises currently have writes only). It returns plaintext polygons (v1).

## 14. Non-goals (deliberately deferred) {#14-non-goals}

- **Mode B (historical non-goal for this slice).** **Superseded 2026-07-10:** Mode B now uses the same automatic premises-scoped union and freezes it at batch start (`myclick-protocol` §7.9).
- **Background / always-on location, geofence wake** — not in v1; location is foreground/camera-active only.
- **Premises-encryption** — v2 (`PROTOCOL.md` §5.5).
- **`EventExclusion` enforcement in recognition** — deferred; the roster already gates on approved opt-in.
- **Event-premises authoring/scheduling UI** — separate slice; the evaluator already honours `start_at/end_at`.
- **The unrestricted-Click warning UI** — belongs to the premises-authoring surface; this spec records the requirement, not the screen.
- **ANN indexing** — not needed at v1 scale (`PROTOCOL.md` §7.7); premises scoping keeps the active union small.
- **Replacing the first-Click idempotency bridge with a `list_my_clicks` server read** — now possible (the RPC exists on staging), but a separate cleanup (§15).

## 15. Open follow-ups {#15-followups}

- **Promote `list_my_clicks` (and the new `list_my_premises`) from the Supabase staging branch to production-main** — rides the standing staging→main promotion gate (a HOLD-for-Carl, outward-facing step).
- **Retire the `AppSettings` family-Click idempotency bridge** in favour of a `list_my_clicks` server read for "do I already have a family Click?" (the `AccountProvisioner` docstring's named backlog item).
- **Decide the `list_my_premises` scope** (all-my-Clicks vs per-Click) at plan time; recommend all-my-Clicks for one round-trip.
- **Most-recently-used ordering** for progressive load when many Clicks apply at once (§7.6 mentions MRU; the bound is premises, but ordering within scope is a polish lever).
- **Per-child `EventExclusion`** enforcement in the on-device evaluator (a later premises refinement).

## 16. References {#16-references}

- Code: `ios/MyClick/Backend/BackendRosterProvider.swift`, `ios/MyClick/Crypto/GroupKeyService.swift`, `ios/MyClick/Crypto/CryptoCore.swift`, `ios/MyClick/Viewfinder/ViewfinderModel.swift`, `ios/MyClick/Backend/AccountProvisioner.swift`, `ios/MyClick/Backend/EnrolmentBackendWriter.swift`, `ios/MyClick/Backend/ApiClient.swift`, `ios/MyClick/Backend/ApiTypes.swift` (`MyClickRow`, `GeoJSONPolygon`).
- `docs/data-model.md` §3, §5, §7.4–§7.7.
- `PROTOCOL.md` (separate repo) §6.2, §7.1–§7.8, §9.1.
- `CLAUDE.md` — key domain model (Click, Member's three orthogonal attributes, Premises, Mode A capture), architecture principles (recognition from photographer identity, fail-closed, no silent fallbacks).
- ADR-0010 (enrolment write idempotency), ADR-0011 (membership key distribution rides on admin admission).
- Prior spec: `docs/superpowers/specs/2026-06-19-clicks-see-create-invite-design.md` (§1/§12 flag "multi-Click recognition … unbuilt" — this spec is that build's design).
