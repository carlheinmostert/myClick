# ADR 0040 — The provenance stamp records the photographer's account email as an accountability field

*Status: Accepted (2026-07-12). Extends the [ADR-0014](0014-unified-photo-provenance.md) provenance stamp with one new field: the **email of the account that developed the photo**. This is a deliberate, named exception to ADR-0014's "identity-free, names no person in plaintext" absolute — and it applies to the **photographer only**. The identity-free guarantee that protects the **subjects** of a photo (children's and bystanders' names never in the file) is **unchanged**. The two are different people under different rules: the photographer made an affirmative opt-in ([ADR-0025](0025-photographer-role-request-and-approve.md) request → admin-approve) and holds a licence to pull the roster and run recognition, so recording who took the photo is **accountability**, fully consistent with the posture, and does not weaken subject protection. The identifier is the **real account email** (the email spine of [ADR-0017](0017-passwordless-passkey-authentication.md)), not the editable in-app display name. It is written on **every developed copy, everywhere** (own copy, published/streamed copies, institutional exports — Decision A). Because this writes PII into files we lose control of once they leave the app, two things are load-bearing: (1) photographers **must** be told at the ADR-0025 opt-in moment that their account email is stamped into every photo they take — it can never be silent; (2) it is flagged for the DPIA (POPIA / GDPR). Mechanism ships now as metadata (EXIF `UserComment` + the XMP provenance namespace, the same containers as the rest of the stamp), with the honest limit that metadata-stripping platforms drop it; a durable-survival mechanism that survives stripping is a flagged future design. Supersedes, in part, the "names no person" absolute of [ADR-0014](0014-unified-photo-provenance.md) (a superseded-in-part note is added there). The stamp schema gains a `photographer` field — an owed `PROTOCOL.md` §8 update (separate public `myclick-protocol` repo; not edited here). **Amended (2026-07-13, Carl-approved) — provenance rides sealed in the stream:** for photos distributed through a Click's stream ([ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)) the **complete** stamp — the `photographer` email plus the full ADR-0014 identity-free set — is assembled by the **photographer's** device **at publish time** and **sealed inside the group-key-encrypted (E2EE) stream payload**; a recipient bakes it into their Download **verbatim** and never re-stamps, so the accountable **photographer's** email rides the file, not the recipient's. This **supersedes** the interim seam in which the stamp was assembled at each device's own Download (which, on a recipient's device, would have written the *recipient's* email into `photographer`). The blind relay stores only ciphertext and never reads the stamp, so the email travels **E2EE to Click members only** — exactly the accountability audience (the photographed children's families) — and to no one else (§2.4). This owes a **second** protocol change alongside the §8 schema field: the relay-and-distribution payload schema (`PROTOCOL.md` §11) must carry the sealed provenance field **inside** the encrypted blob — also in the separate public repo, not edited here. Relates to [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) (the stream this seals into), [ADR-0012](0012-capture-eligibility-vs-billing-licence.md) (eligibility vs the billing licence) and [ADR-0008](0008-pocket-metadata-per-item-sidecars.md) (the on-device sidecar the field rides on).*

## Table of contents

1. [Context — two people, two rules](#1-context--two-people-two-rules)
2. [Decision](#2-decision)
   - [2.1 The identifier is the account email, not the friendly name](#21-the-identifier-is-the-account-email-not-the-friendly-name)
   - [2.2 Decision A — on every developed copy, everywhere](#22-decision-a--on-every-developed-copy-everywhere)
   - [2.3 Mandatory opt-in disclosure (load-bearing)](#23-mandatory-opt-in-disclosure-load-bearing)
   - [2.4 Streamed copies — the full stamp is sealed at publish, inherited verbatim](#24-streamed-copies--the-full-stamp-is-sealed-at-publish-inherited-verbatim)
3. [Relationship to ADR-0014's identity-free guarantee](#3-relationship-to-adr-0014s-identity-free-guarantee)
4. [Mechanism — metadata now, durable survival later](#4-mechanism--metadata-now-durable-survival-later)
5. [The field](#5-the-field)
6. [POPIA / GDPR note for the DPIA](#6-popia--gdpr-note-for-the-dpia)
7. [Consequences](#7-consequences)
8. [Alternatives considered](#8-alternatives-considered)
9. [Relates to](#9-relates-to)

## 1. Context — two people, two rules

Every photo myClick develops carries an identity-free provenance stamp ([ADR-0014](0014-unified-photo-provenance.md)): obscuring mode, the opaque Click UUIDs that set the recognition context, kept / obscured face counts, develop time, app version, obscure style. That stamp's founding rule is that it **names no one** — because a photo leaves our hands the moment it reaches Apple Photos and a school's CMS, and a name written inline on the file is identity we can no longer control. That rule exists to protect the **subjects** in the frame: children and bystanders. It is unchanged by this ADR and it stays absolute.

The **photographer** is the opposite case, and conflating the two is the mistake this ADR avoids. A photographer is not a passer-by whose face happened to be in shot. To develop a photo under a Click, the account:

- made an **affirmative opt-in** — under [ADR-0025](0025-photographer-role-request-and-approve.md), the photographer role is request-and-approve: the member asks, an admin grants. It is never a silent side effect of being admitted. The person chose to be a photographer.
- **holds a licence** to pull the Click's recognition roster and run the biometric recognition pipeline on other people's children. That is a position of responsibility, not passive presence.

Carl's framing, plainly: *if you're taking a photo you should be paying; if you're a subject you shouldn't be.* The photographer is the accountable party; the subject is the protected party. Recording **who took the photo** is therefore an **accountability** field, not a privacy leak. It is fully consistent with the identity-free posture — that posture was always about protecting subjects — and it does **not** weaken subject protection one bit. Nothing about naming the photographer puts a single child's name into a file.

The gap this closes: today a developed photo can travel anywhere — into a school CMS, onto a hard drive, forwarded onward — with no durable record of which accountable account produced it. When a photo turns up where it should not be, the honest question is "who developed this?", and until now the file could not answer. Accountability matters most **once the photo is outside the app**, which is exactly where an in-file marker is the only record that can still speak.

## 2. Decision

**The provenance stamp records the developing account's email as a `photographer` accountability field, on every developed copy, disclosed at opt-in.**

### 2.1 The identifier is the account email, not the friendly name

The recorded identifier is the **real account email** — the account spine established in [ADR-0017](0017-passwordless-passkey-authentication.md) ("the account is identified by email; email is the durable human identifier"). For a school this is the shared account address (typically `marketing@<school>`); for a parent it is their personal account email.

Not the in-app friendly / display name, for two reasons:

- **Spoof-resistant.** The display name is user-editable inline (the house "editable name" convention) — someone could rename themselves to anything before a shoot. The account email is the credential the person authenticates against and is reachable at; it is the identity they actually stand behind, not a label they can rewrite at will.
- **Resolvable to a real accountable party.** An email points at an account that can be contacted and held responsible. A friendly name resolves to nothing off-device.

### 2.2 Decision A — on every developed copy, everywhere

The photographer email is written on **every developed copy**, without exception:

- the photographer's **own** downloaded / saved copy,
- every **published / streamed** copy (one per destination Click), and
- every **institutional export** (the Mode B school-import output).

Personal emails are included, on personal copies too. This is accepted deliberately as **the price of the opt-in**: a photographer chose the role and its licence, and accountability that only attached to some copies would fail exactly where it is needed. Accountability matters most once a photo is outside the app, so the field must ride on the copies that leave — which, for a distribution product, is potentially all of them. There is no "omit on my own copy" or "omit on exports" carve-out; a single uniform rule is both simpler and harder to defeat.

This mirrors the [ADR-0014](0014-unified-photo-provenance.md) published-copy seam: the stamp is baked into the JPEG (or movie) bytes only at the **Download / develop-to-Photos** moment, never onto the relay ciphertext. For the photographer's **own** copy and the Mode B institutional export the `photographer` field is assembled at that same **local** seam alongside the existing identity-free fields (the developing account *is* the photographer). For a **streamed** copy it is assembled once, upstream — by the photographer's device **at publish time** — and sealed inside the E2EE payload, then baked **verbatim** on the recipient's Download (never re-derived on the recipient's device, where it would resolve to the recipient's email); see [§2.4](#24-streamed-copies--the-full-stamp-is-sealed-at-publish-inherited-verbatim).

### 2.3 Mandatory opt-in disclosure (load-bearing)

Because this writes personally-identifying information into files that leave our control, the disclosure is **not optional and not deferrable**. A photographer **must** be told — clearly, in plain founder-voice language — **at the [ADR-0025](0025-photographer-role-request-and-approve.md) request/approve moment** that their account email is stamped into every photo they develop under that role. The request-photographer-role surface is the anchor: opting into the role and being told "your account email is written into every photo you take" are the same step.

This can **never be silent**. Stamping PII into portable files without the person having been told is the failure mode this rule exists to prevent; it is the consent anchor the compliance posture (§6) rests on. If the disclosure copy is not present at the opt-in surface, the field must not be written — the disclosure and the field ship together (the "triggering feature ships its own brand and protocol updates" rule).

### 2.4 Streamed copies — the full stamp is sealed at publish, inherited verbatim

Decision A (§2.2) puts the `photographer` field on **every** developed copy, the published / streamed ones included. This subsection fixes, for a streamed copy, **where** the stamp is assembled and **whose** email it carries — a correction to the interim behaviour.

**The problem with assembling at the recipient's Download seam.** §2.2 originally mirrored the [ADR-0014](0014-unified-photo-provenance.md) seam literally: bake the stamp "at the Download / develop-to-Photos moment." On the photographer's **own** copy that is right — the developing account *is* the photographer. But a **recipient** who Downloads a streamed photo ([ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)) is developing on **their** device, so deriving `photographer` from the signed-in account there would write the **recipient's** email — precisely the wrong party. The accountable person is whoever **took and published** the photo, not whoever received it.

**The decision: seal the complete stamp at publish, inherit it verbatim.** When a photographer **publishes** a photo into a Click's stream (the [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) §2.1 lazy published-copy build), their device assembles the **complete** provenance stamp for that published copy — the `photographer` account email, the obscure mode and style, the opaque Click UUIDs (for a published copy, the single target Click UUID per ADR-0016 §2.1), the kept / obscured / removed counts (recomputed against the published copy's own face set), the develop timestamp, and the app version — and includes it **inside the group-key-encrypted (E2EE) stream payload**, sealed under the same per-blob content key as the pixels (ADR-0016 §2.1). The blind relay stores only ciphertext; it **never** reads the stamp.

When a recipient Downloads that photo, their device **writes the sealed stamp into the developed copy verbatim** — decrypted from the payload with the Click's group key, baked into the JPEG / movie bytes at the Download seam exactly as ADR-0014 bakes any stamp, but **not re-assembled**. The recipient's own account never touches the `photographer` field; the original photographer's email is what lands in the file.

**This supersedes** the interim "assemble at each device's Download seam" reading of §2.2 for **streamed** copies. The photographer's own copy is unchanged (assembled locally at its own Download; developing account = photographer). The Mode B institutional export is likewise assembled locally by the developing account (the same account that ran the import). Only the **stream** path moves its assembly upstream to **publish time**, because only there does the accountable photographer's identity exist to seal. This refines the ADR-0016 §2.1 published-copy stamp seam (the stamp's *contents* — single target Click UUID, recomputed counts — are unchanged; what moves is that they are computed and sealed at **publish**, and inherited verbatim, rather than re-derived at the recipient's Download); the relay stays blind throughout.

**Audience — E2EE to Click members only.** Because the stamp is sealed inside the group-key-encrypted payload, the only parties who can read the `photographer` email **in transit** are holders of that Click's group key — its **members**. That is exactly the accountability audience: the families of the children in the frame. The photographer's email travels E2EE to them and to no one else; the relay, the CDN, and any non-member never see it. Once a recipient bakes it into a Downloaded copy and that copy leaves the app, the ADR-0014 / §4 metadata-survival reality takes over — the same honest limit as the rest of the stamp.

## 3. Relationship to ADR-0014's identity-free guarantee

This ADR **supersedes in part** one specific claim of [ADR-0014](0014-unified-photo-provenance.md): the absolute wording that the stamp is "identity-free by construction: even a fully recovered, off-device file names no person, child, or Click in plaintext."

After this ADR, that absolute carries **exactly one named exception**: the **photographer**, by their own affirmative consent. Precisely:

- **Subjects are still never named.** Children, bystanders, every face in the frame — no name, no roster, no biometric, no location in the file. The reason ADR-0014's rule exists is untouched and remains absolute.
- **Clicks are still opaque.** The `clicks` field remains name-free opaque UUIDs; ADR-0014's honesty note about the per-Click correlator is unchanged.
- **The one plaintext name now permitted is the developing account's email** — a person who opted in, was disclosed to, and holds the photographer licence. This is a consented accountability record, categorically different from naming a subject who never chose to be in the file.

So the stamp is no longer "identity-free" in the unqualified sense; it is **"identity-free for subjects; accountable for the photographer."** Everything else in ADR-0014 — the two containers, the bake-before-Photos rule, marker-not-court-proof, no server data-flow, fail-open-on-stamp / fail-closed-on-obscuring — stands unchanged and now carries this one field alongside the rest.

## 4. Mechanism — metadata now, durable survival later

**(i) Ship the established metadata mechanism now.** The photographer email goes into the **same two containers as the rest of the stamp** ([ADR-0014](0014-unified-photo-provenance.md)):

- **EXIF `UserComment` (tag 0x9286)** — the best-surviving universal in-file string on iOS, and
- the **custom XMP provenance namespace** (`https://myclickapp.com/ns/provenance/1.0/`).

It is baked into the developed file's bytes with a metadata-only rewrite (no re-encode), before `PHAssetCreationRequest`, at the same shared develop seam — and, for developed video, into the QuickTime `mdta` / `XMP_` containers per the ADR-0014 video amendment. No new container, no new seam, no new infrastructure.

**Honest limit, stated plainly.** Metadata is fragile downstream. Many of the platforms photos most often travel to — **Instagram, Facebook, WhatsApp**, and other social platforms — **strip metadata on upload**, so the photographer field (like the rest of the stamp) **does not survive** there. It **does** survive email, AirDrop (with All Photos Data on), cloud drives (Dropbox / Google Drive / Files), and typical school CMS / DAM pipelines. We **always write it**; we never oversell where it lands. A stripped file reads as "no stamp found", never "tampered" — the same absent-not-corrupted posture as ADR-0014.

**Durable survival is a flagged future design.** A mechanism that survives metadata-stripping — a **visible watermark** or a **robust pixel-domain embed** (steganographic / frequency-domain) carrying the accountability marker into the image content itself — is explicitly **out of scope here** and flagged as **future work needing founder design**. It carries real tradeoffs that must be decided deliberately, not defaulted into: the **aesthetic** cost of a visible mark on a family photo, and the **fragility / detectability** tradeoffs of an invisible embed (robustness vs. how much it perturbs the image, and how it behaves under re-compression and cropping). Shipping metadata now earns the accountability value immediately on the paths that keep metadata; the durable layer is added when its design is decided.

## 5. The field

The stamp gains one field, alongside the ADR-0014 identity-free set:

| Field | Value |
|---|---|
| `photographer` | the developing account's real email (the ADR-0017 account email); UTF-8 string |

- It sits in both containers next to `v` / `mode` / `clicks` / `kept` / `obscured` / `ts` / `app` / `style`, assembled at the same develop seam.
- **Streamed copies carry the *photographer's* email, sealed at publish (§2.4).** On a photo distributed through a Click's stream, the whole stamp — `photographer` included — is assembled by the photographer's device at **publish** time and sealed inside the E2EE payload ([ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) §2.1); the recipient bakes it **verbatim** and never substitutes their own signed-in email. On the photographer's own copy and the Mode B export it is the local signed-in account, as below.
- The email is already known on-device at develop time (it is the signed-in account); **no new server call, no new persisted server field, nothing crosses a server boundary**. Where the develop seam needs it persisted for a deferred / async render, it rides the existing on-device per-item sealed sidecar ([ADR-0008](0008-pocket-metadata-per-item-sidecars.md)) as an additive, defaulted field, under the same key / sealing / crypto-shred guarantees — the same pattern ADR-0014 used for `mode` and the Click-ref set.
- **Reader.** The on-device provenance report surfaces `photographer` directly (it is already human-readable — no local resolution step, unlike the opaque Click ids). A stamp with no `photographer` key (a pre-0040 develop, or a develop by a role that predates the field) reads as "photographer not recorded", gracefully, never as tampered.
- **Schema version.** Whether adding `photographer` bumps the ADR-0014 schema `v` is settled in the normative `PROTOCOL.md` §8 update; the ADR-0014 codec is forward/backward tolerant (a missing key decodes to absent), so readers must not require the field.

## 6. POPIA / GDPR note for the DPIA

This is the first place myClick **deliberately writes personally-identifying information into a portable file it loses control of once the file leaves the app.** It must be in scope for the DPIA. The salient points:

- **What PII, whose.** One data subject — the **photographer** (an adult account holder, or a school's shared account) — identified by their account email. **No subject PII** (no child, no bystander) is added; subject protection is unchanged.
- **Lawful basis.** The photographer's **affirmative opt-in** to the role ([ADR-0025](0025-photographer-role-request-and-approve.md)) plus the **mandatory disclosure at that moment** (§2.3) is the consent anchor. The field must not be written where that disclosure was not given — which is why §2.3 is load-bearing, not merely UX polish.
- **In-stream, the email travels only E2EE to the entitled audience.** For a streamed copy the `photographer` email is sealed inside the group-key-encrypted payload (§2.4), so **in transit** it is readable only by that Click's members — the accountability audience (the photographed children's families) — and never by the relay, the CDN, or any non-member. This is the strongest minimisation available for a distributed accountability field: while the data is under our transport, the PII reaches exactly the entitled parties and no one else. The loss-of-control reality (next) still applies once a recipient bakes it into a copy that then leaves the app.
- **Loss of control, stated honestly.** Once a developed copy leaves the device (Apple Photos → iCloud, a CMS upload, a forward), we **cannot recall or redact** the email from copies already distributed — the same forward-only reality as group-key revocation. This is a limit to state plainly to photographers, not to paper over.
- **Data minimisation.** Exactly one identifier (the email), no more; no location, no device id, no timestamp beyond the develop time already in the stamp.
- **Retention.** There is no server-side store of this data to retain or delete — it exists only inside files the user chose to develop. The retention conversation is about the **distributed copies**, which we do not control (above).
- **Survival honesty.** Because metadata is stripped by some platforms (§4), the field's presence downstream is **best-effort, not guaranteed** — relevant to any claim made about it in the DPIA and in user-facing copy.

## 7. Consequences

- **(+)** A developed photo can answer "which accountable account produced this?" wherever its metadata survives — the accountability gap is closed on the paths that keep metadata.
- **(+)** Subject protection is entirely unchanged; the identity-free guarantee for children and bystanders remains absolute. The change is surgical and one-directional.
- **(+)** No new infrastructure, no server data-flow, no new container or seam — the field rides the existing ADR-0014 / ADR-0008 machinery.
- **(+)** Spoof-resistant by choosing the account email over the editable display name.
- **(−)** myClick now writes PII into portable files it cannot recall once distributed — a real, named compliance surface (§6) resting entirely on the opt-in disclosure being present.
- **(−)** The marker is stripped by social platforms exactly where mis-shared photos most often go, so metadata-only accountability is partial until the durable-survival layer (§4) is designed and shipped.
- **(−)** Personal emails ride on every copy, including published ones — accepted as the price of the opt-in, but it is real personal-data exposure a photographer must understand at opt-in.
- **(+)** For streamed copies the accountability email is sealed E2EE at publish and reaches **only** Click members — the entitled audience — never the blind relay; and it names the **photographer**, not the recipient, closing the interim gap where a recipient's Download would have stamped their own email (§2.4).
- **(−)** The stream payload schema must carry the sealed provenance field, and the recipient's Download path must bake the sealed stamp **verbatim** rather than re-deriving it — a coordinated `PROTOCOL.md` §8 + §11 change owed before any streaming code (§9).

## 8. Alternatives considered

1. **Record the in-app friendly name instead of the email.** Rejected: user-editable inline, so trivially spoofable before a shoot, and it resolves to no accountable party off-device. The whole value is a spoof-resistant pointer to an account that can be held responsible (§2.1).
2. **Record only the opaque account UUID, resolve to email via a server lookup.** Rejected: a UUID names no one to a downstream reader without a server call we refuse to build, defeating an in-file accountability marker whose entire job is to be self-contained and readable off-device. The point is accountability that survives leaving the app.
3. **Stamp the photographer only on the photographer's own copy (omit on published copies / exports).** Rejected: accountability matters **most** once the photo is outside the app; a field that vanishes on the copies that travel would be absent exactly where it is needed. Decision A writes it everywhere (§2.2).
4. **Stamp silently, no opt-in disclosure.** Rejected outright: writing PII into portable files without telling the person is the exact failure this ADR guards against; the disclosure is the consent anchor and ships with the field (§2.3).
5. **Build the durable, strip-surviving watermark / pixel-embed now.** Deferred, not rejected: it carries aesthetic and fragility tradeoffs that need deliberate founder design; the metadata mechanism earns accountability value immediately on metadata-preserving paths, and the durable layer is a clean forward addition (§4).
6. **Do nothing — leave the stamp fully identity-free.** Rejected: it leaves the accountability gap open (no developed photo can name its producer) and conflates the photographer with the subjects, when they are different people under different rules (§1).
7. **Let each recipient re-stamp the `photographer` field at their own Download (the interim behaviour).** Rejected (§2.4): the recipient's signed-in account is **not** the photographer, so re-deriving `photographer` at the recipient's Download seam writes the **recipient's** email — naming the wrong, non-accountable party. The complete stamp is assembled once by the photographer at publish and sealed in the E2EE payload; the recipient bakes it verbatim.
8. **Send the photographer email as a plaintext relay metadata field (outside the sealed blob).** Rejected: it would expose PII to the blind relay and to anyone with metadata access, breaking the "the company holding the servers cannot read anything sensitive" posture. The field rides **inside** the group-key-encrypted payload, so only Click members — the entitled accountability audience — can read it (§2.4, §6).

## 9. Relates to

- **[ADR-0014](0014-unified-photo-provenance.md)** — the unified provenance stamp this extends. This ADR **supersedes in part** its "names no person in plaintext" absolute, carving the photographer as a single consented exception while leaving subject identity-freedom absolute; a superseded-in-part note is added to ADR-0014. All other ADR-0014 mechanics (two containers, bake-before-Photos, marker-not-court-proof, no server data-flow, fail-open-on-stamp) are unchanged.
- **[ADR-0025](0025-photographer-role-request-and-approve.md)** — the photographer role is request-and-approve (affirmative opt-in). That opt-in is what makes recording the photographer accountability rather than a leak, and its request/approve surface is where the mandatory disclosure (§2.3) lives.
- **[ADR-0017](0017-passwordless-passkey-authentication.md)** — the email-anchored account. The recorded identifier is this account email, the durable human identifier of the account model.
- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md)** — eligibility vs the deferred billing licence. Grounds the "if you're taking a photo you should be paying; if you're a subject you shouldn't be" framing: the photographer is the licensed, accountable party.
- **[ADR-0008](0008-pocket-metadata-per-item-sidecars.md)** — the on-device sealed sidecar the `photographer` field rides on where the develop seam needs it persisted, additive + defaulted, no new key material.
- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the streaming relay and the Light Table publish model. For a streamed copy the **complete** provenance stamp is assembled by the photographer at **publish** time and sealed inside the ADR-0016 §2.1 group-key-encrypted payload (not re-derived at the recipient's Download), so the accountable **photographer's** email — not the recipient's — rides the file, readable in transit only by Click members (§2.4). This refines the ADR-0016 §2.1 published-copy stamp seam; the blind relay stays blind.
- **`PROTOCOL.md` §8 + §11 (public `myclick-protocol`)** — **two owed, coordinated changes in the separate public repo, not edited here** (protocol-spec-first, recorded per the "decisions logged as ADRs" rule): **(a) §8, the provenance schema** gains the `photographer` field, its container placement, the "written on every developed copy" rule, and the PII / survival note; **(b) §11, the relay-and-distribution payload schema** ([ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)) gains a **sealed provenance field** — the complete stamp (`photographer` email + the full ADR-0014 identity-free set) placed **inside the group-key-encrypted blob**, alongside the pixels and the face-region sidecar, assembled by the photographer at publish so the **blind relay never sees the stamp in plaintext**, and baked by the recipient into their Download **verbatim** from the sealed payload (§2.4).
- **CLAUDE.md** — the "Provenance stamp" domain-model entry (identity-free) gains the photographer accountability exception; the copy guide / "what we store" posture gains the honest survival limit and the opt-in disclosure. Those surface updates ship with this feature per "the triggering feature ships its own brand and protocol updates."
