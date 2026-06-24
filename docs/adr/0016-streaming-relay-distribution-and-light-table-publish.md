# ADR 0016 — Streaming relay, distribution consent, and the Light Table publish-and-save model

*Status: Accepted (2026-06-23, conceptual — post-v1.0). Records the decisions from the myClick Streaming design sessions (2026-06-07 and a follow-up that resolved the open product questions and settled the publish/receive/browse models). Revised 2026-06-24 — §2.3 reworked: the bottom of the Light Table is the stream, sharing is a deliberate per-Click destination-chip dispatch that clears the work queue, delivery is instant, and recall is retraction across the whole retention window (the developing/fixed cool-off was dropped). Streaming returns the parent half of the deal — obscured photos of your child stream back into a private, end-to-end-encrypted in-app gallery — via a **blind relay** that holds ciphertext and never a key. This ADR fixes the cryptographic and product model so the protocol section and the data-model entities can be designed against it; the normative cryptography lands in PROTOCOL.md (the relay-and-distribution section) before any code. Numbered **0016**, not 0015: by the time this was written [ADR-0015](0015-duplicate-child-enrolment-consent.md) had been taken by the duplicate-child-enrolment decision, and [ADR-0014](https://github.com/carlheinmostert/myClick/issues) is reserved for Mode B — so the streaming ADR is 0016. Relates to [docs/myclick-streaming.md](../myclick-streaming.md), [data-model.md §4.4 / §7.10 / §9.2](../data-model.md), `PROTOCOL.md` (new relay-and-distribution section), [ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md) (the Light Table pocket the publish model builds on), [ADR-0007](0007-encrypted-face-crop-sidecar.md) (the known face region the withdrawal re-blur reuses), and [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md) (the group-key distribution this rides on).*

## Table of contents

1. [Context](#1-context)
2. [Decisions](#2-decisions)
   - [2.1 The blind relay and the per-blob-key crypto-shred indirection](#21-the-blind-relay-and-the-per-blob-key-crypto-shred-indirection)
   - [2.2 Mandatory distribution consent (no silent default)](#22-mandatory-distribution-consent-no-silent-default)
   - [2.3 The Light Table publish-and-save model](#23-the-light-table-publish-and-save-model)
   - [2.4 The receive model: scope gated by Click shape](#24-the-receive-model-scope-gated-by-click-shape)
   - [2.5 Decision A — group-key rotation re-seals in-flight blobs](#25-decision-a--group-key-rotation-re-seals-in-flight-blobs)
   - [2.6 Decision B — withdrawal re-publishes, never pulls the whole photo](#26-decision-b--withdrawal-re-publishes-never-pulls-the-whole-photo)
   - [2.7 The on-device-only seen-map](#27-the-on-device-only-seen-map)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Consequences](#4-consequences)
5. [References](#5-references)

## 1. Context

The v1.0 commercial model is deliberate: photographers and schools pay, subjects do not. That is right for adoption, but it leaves the largest population the product will ever have — parents — with nothing returned for enrolling and no reason to pay. myClick Streaming is the missing parent-side half: a photo taken of your child inside a Click you trust flows back to your phone, into a private in-app gallery, ready to save. The posture is **Responsible Convenience** — protect *and* receive, off the same enrolment.

The hard part is doing this without breaking the privacy posture. The product's central promise is "the company holding the servers cannot decrypt anything sensitive." A photo-return feature naively done — upload the photo, let the server fan it out — would be a cloud photo service holding readable images of children, the exact thing the brand must never be. The whole design problem is: relay obscured photos to the right families, gate access behind a paywall, forget on a clock, support real withdrawal — and keep the server **blind** throughout.

A second-order problem is the *browsing* experience. A naive feed (the WhatsApp class group, or any infinite scroll) disorients and never lets a parent feel done. The stream is bounded by construction — a Click's photos within a retention window — so it can be *completed*, and designing for completion rather than engagement is both the philosophical point and a differentiator a feed-driven competitor structurally cannot copy.

This ADR records the decisions that resolve both. The streaming doc carries the customer-facing narrative; this ADR is the decision record; the data-model and PROTOCOL.md carry the storage and cryptography.

## 2. Decisions

### 2.1 The blind relay and the per-blob-key crypto-shred indirection

Sharing produces a **second** obscured copy of a reviewed photo — the *shared copy* — distinct from the photographer's own copy. The photographer's own copy has only strangers blurred (recognised children clear). The shared copy additionally blurs every **sharing-off** recognised child, leaving only sharing-on children clear. The shared copy is built **lazily at Share time** from the reviewed copy by blurring the sharing-off subjects' *known* face regions (the same pixel operation the withdrawal re-blur uses — §2.6). At most two versions of any photo ever exist; **never a per-recipient version**.

The shared copy is sealed under a **fresh per-blob content key** (AES-256-GCM, PROTOCOL.md §3.3). That per-blob key is wrapped under the Click's **current** `GroupKeyVersion` — the identical ContentKeyWrap-under-group-key indirection embeddings already use. The device uploads the ciphertext blob to object storage (Supabase Storage, CDN-fronted) plus a metadata row: `click_id`, `group_key_version`, `uploaded_by`, `uploaded_at`, `expires_at` (= `uploaded_at` + the Click's TTL), `storage_path`, `wrapped_blob_key`, the subject `person_id` routing tags, and an encrypted `face_regions_ciphertext` sidecar (subject face bounding boxes, group-key-sealed, for the withdrawal re-blur).

**Crypto-shred = discard the wrap and delete the object.** The ciphertext becomes unrecoverable while the Click's group key lives on. This is the same crypto-shred discipline as the pocket store (ADR-0006/0008). At `expires_at` the relay does this automatically; a recipient who had not Downloaded the photo loses it; a Downloaded copy (now in their Apple Photos) survives, forward-only.

The relay is **blind**: it gates *which* encrypted blob it hands out (the caller is a Click member + holds an active entitlement + `receive_scope` matches + the blob is `fixed`), and returns ciphertext or a bare count — never a teaser image, never plaintext, never a key. The one new metadata leak is the subject tags (which person ids co-appear in a photo within a Click), noted for the DPIA and the v2 metadata-hiding scope.

### 2.2 Mandatory distribution consent (no silent default)

Recognition consent and distribution consent are **two separate dials**. Recognition (an approved `OptIn`) keeps a child visible in photos taken in the Click. Distribution (`optin.distribute`) lets other families receive copies. A parent may happily allow recognition in the official album yet refuse to have hundreds of other families hold copies of their child.

The decision: **adding a child to a Click forces an explicit yes/no on distribution before the membership/opt-in completes.** There is no silent default in either direction. The storage enforces this structurally — `optin.distribute` is `NOT NULL` **with no database default**, so a write that omits it fails. If the question is somehow left unanswered, the stored fallback is **off** (fail-closed, belt-and-braces), but the UX never lets it sit silently. The guardian can change the answer later (flipping to off triggers the withdrawal flow of §2.6).

### 2.3 The Light Table publish-and-save model

The **Light Table** is the encrypted on-device pocket (ADR-0006) — a photo there is *not* in Apple Photos or iCloud. It is both a **work surface** (fix, blur, get the photo right) and a **to-do list you clear**: dealing with a photo removes it from the list. Its bottom **is the stream** — a collage continuous with the full Stream surface (§2.7's seen-map is that surface expanded), not a private "drying line".

**Destinations are a property of the photo, not of the gesture.** Each photo carries **destination chips** — its **contributing Clicks** (the recognition-context Clicks the provenance stamp already records, ADR-0014) plus a **My Photos** chip (the Download destination). The user taps to arm a subset; **one downward flick dispatches** the photo to every armed destination at once and **removes it from the to-do list**. No spring-back, no re-drag — splitting "where it goes" (the chips) from "send-and-clear" (the flick) is what preserves the clearable queue.

This reuses the existing Light Table gesture grammar: **up = the laser-curtain Shred** (delete); **down = dispatch** (Share to the armed Clicks and/or Download to My Photos, then clear); **sideways = page/browse**; a **tap-in** opens the loupe to fix the photo and is also where chips are armed and a shared photo is **Retracted**.

**Arming defaults** keep the common case to one flick and the ambiguous case deliberate: one contributing Click → pre-armed; several → pre-arm the **most-coverage** Click (the one keeping the most sharing-on members clear), and on **no clear winner** (a top-count tie) arm **nothing** and block the flick until the user taps a chip; **My Photos off by default** (tunable — no model change to flip it). The four actions — Share, Download, Shred, Retract — are independent: any combination (one/several Clicks, My Photos only, both, or neither-then-Shred) is one flick.

**Routing is deliberate and per-Click** (the same reason §2.2's consent is per-Click): a photo Shares into the Click(s) the user picks from its contributing set — **one blob per Click** — never an auto-fan-out into every Click its subjects appear in. The target Click need not contain everyone; non-members are blurred by the §2.1 shared-copy build. A first Share into a given Click raises a one-time blast-radius confirm.

**Instant landing, window-long retraction.** There is **no developing/fixed two-state and no cool-off** (this supersedes the first design): a shared photo is downloadable the instant it is published. The photographer's safety margin is **Retraction for the whole retention window** — a deliberate tap-in (never a swipe) that stops serving the blob and crypto-shreds it, pulling it back from every recipient who has not Downloaded it; already-Downloaded copies are forward-only. A photo nobody acts on auto-crypto-shreds at the window. This drops the awkward "view-only while developing" trust concession entirely (see §4).

**Naming, locked** (exact labels final-tunable in the brand sprint): **Share** publishes to a Click's stream; **Download** saves to Apple Photos — this **renames** today's "Develop"-to-Photos action, and with the developing state gone **"develop" is retired from the product entirely** (it names no state or action); **Retract** pulls a shared photo back; **Shred** deletes the on-device copy. The photographer's own Light Table copy is **not** governed by the stream's retention window — it keeps its own longer local "bounded-with-a-nudge" leash (ADR-0006 pocket retention). Only what is on the stream lives on the relay's clock.

### 2.4 The receive model: scope gated by Click shape

**Receiving is decoupled from enrolment.** What a subscription buys is the right to *receive*, not "the right to receive my child." Any member holding the sub or trial may receive — grandparents, aunts, coaches included. This widens the paying audience.

Per-Click receive scope is **Off / Just-mine / Everything**, stored as `membership.receive_scope` (server-visible — the blind relay routes by it):

- No dependants opted in to the Click → only "Everything" is meaningful.
- Has dependants → "Just mine" is the **default**; "Everything" is available subject to the gate below.
- **"Everything" is gated by Click shape**, reusing the symmetric/asymmetric Capturer-ACL distinction: symmetric Clicks (family / peer / class) — any member may choose it; asymmetric Clicks (school) — "Everything" is staff/admins only, ordinary members get just-their-own. A single parent receiving every photo of every child in an 800-family school is exactly what the asymmetric shape exists to prevent.
- "Everything" still **blurs every sharing-off child** — it respects per-child distribution consent fully. "Everything" means every *photo*, never every *face*.

The money is **one global subscription** (a small monthly per parent + discounted annual, household via Family Sharing, unlimited within the window, no credits, no metering, no low-res teasers). Turning a Click's stream on and choosing scope are **free settings on top** — not pay-per-Click. The trial is an **app-managed 30-day window whose clock starts at first photo delivery** (not at sign-up, not at purchase; one per account), deliberately distinct from StoreKit's intro trial. School-sponsored streaming is kept open via a **source-agnostic entitlement** (a school can be the payer); source-agnosticism is baked in now, the school-facing billing UX deferred until a school asks.

A consequence for the consent copy: because any subscribing member can choose "Everything," a child whose distribution is on can appear in **any** subscribing member's stream of that Click — not only the families of children photographed alongside them. The blast-radius number shown at consent time is **"this Click's subscribing members."**

**`receive_scope` is a durable subscription parameter, set on the Click's surface — not a browse control.** The Stream-browsing UI (streaming doc §15) is a separate concern: the Stream is a top-level surface (peer to the camera, reached by an edge handle, with the Light Table's published collage as a second door); browsing is **one merged chronological timeline across all subscribed Clicks**, with **per-Click filter pills** that are a *pure display filter* (tap to show/hide; the pill set equals the subscribed Clicks; a multi-Click photo appears once). The pills change only what is *shown*; `receive_scope` changes what is *received*. The Stream holds **both directions** — outbound (photos the user published) and inbound (photos received) — with a top-level **Outbound | Inbound** toggle (the pills filter within whichever side is shown); the user's own sent photos appear **once under Outbound**, never duplicated as inbound. Per-photo affordances follow the direction: Download on either side, Retract only on outbound (one's own shares). The **Light Table's bottom strip shows outbound only**, capped to the screen real estate, and is a door into the full Stream. The merged-timeline seen-map honours the active pills.

### 2.5 Decision A — group-key rotation re-seals in-flight blobs

On a group-key rotation (member leave/remove), **re-wrap each unshredded stream blob's per-blob key under the new group-key version for the remaining members**, and re-seal each blob's `face_regions_ciphertext` too. This is **added to the existing `rotate_group_key` re-seal set** (which already re-wraps roster content keys and re-seals the group-key-sealed Click name and member names; the face-region sidecars are group-key-sealed and join the set). The removed member is **excluded** (forward-immediate revocation — they lose access at once). New members are **forward-only**: no backlog of pre-join blobs.

Rationale: a routine membership change must not silently empty remaining parents' pending galleries. Without this, every leave/remove would wipe the in-flight stream for everyone, which is both surprising and a data-loss footgun.

### 2.6 Decision B — withdrawal re-publishes, never pulls the whole photo

When a guardian withdraws distribution for a child, for every in-flight (unshredded) blob that child is a subject of: (1) the relay immediately **stops serving** that blob; (2) the **withdrawing guardian's own device** downloads it, re-blurs the child using the encrypted **face-region sidecar** (no re-detection — the exact known region, the ADR-0007 crop reused), re-seals it as a **new blob version**, and uploads it; (3) the old version is **crypto-shredded**; (4) honest clients purge the old unsaved copies; (5) already-saved copies are **forward-only** (unreachable — stated plainly). The withdrawing guardian's device may download its own child's blobs **regardless of subscription** — this is a privacy operation, not a convenience receive. **The relay never re-edits pixels — a device does; the server stays blind.**

This is kinder than the blunt alternatives: it does not punish co-subject families by yanking the whole photo, and it does not require the crypto-infeasible per-recipient versioning.

### 2.7 The on-device-only seen-map

The stream is **bounded** (a Click's photos within the window), so it can be **completed**. A per-photo **attention record** (whether and how long — dwell in ms — the user looked, bucketed into didn't-register / glanced / properly-looked, with a saturation cap) drives a **single-accent timeline scrubber** (faint = unseen; a fully-filled strip = "caught up"). New arrivals never shove the scroll — they collect in a "new since you looked" band the user chooses to visit.

Two load-bearing rules:

- **The attention record is on-device only.** Never sent to the server, never a read-receipt to the photographer or anyone ("X viewed your photo" is forbidden — the surveillance dark pattern we define ourselves against). It is documented as on-device review-UX metadata in data-model §9.2 (the class of `displayOrder`), **not** in PROTOCOL.md.
- **Gamify closure, not engagement.** The reward is the calm of "you're all caught up" (inbox-zero / closing a ring once) — **never** streaks, daily nudges, or points-for-returning, which would rebuild the FOMO machine we are rejecting. The map's only push is toward *finishing*, including a gentle "you haven't looked at these and they go soon" nudge so keepers are grabbed before the window crypto-shreds them.

## 3. Alternatives considered and rejected

- **Pull the whole photo from everyone on withdrawal.** Rejected as too blunt: it punishes every co-subject family for one family's choice, and it is hard to explain without sounding like a penalty. The blur-and-re-publish of §2.6 delivers more and is easier to say out loud.
- **Per-recipient blob versions.** Rejected: it is operational madness and crypto-infeasible cheaply (a distinct sealed copy per recipient defeats the single-blob, group-key-wrapped indirection). At most two versions of any photo exist.
- **Low-res / deliberately-degraded teasers to pressure a purchase.** Rejected on principle: there is no privacy discount for resolution, and a blurred "ransom" image of a child is exactly the manipulation this brand must not do. A non-subscriber sees an honest **count**, never a teaser.
- **A rainbow heat-map for the seen-map.** Rejected: the app UI is monochrome / single-accent. Intensity is a single-accent fill, not a multi-hue heat-map.
- **Engagement-style gamification (streaks, daily targets, points-for-returning).** Rejected: it would rebuild the FOMO machine the bounded stream exists to reject. We gamify *closure* instead.
- **A silent distribution default (on, or off).** Rejected: a silent default in either direction is wrong here — too-permissive leaks, too-restrictive is a quiet opt-out the parent never made. The consent is mandatory-to-answer, enforced by a `NOT NULL`-with-no-default column.
- **StoreKit's built-in intro free trial.** Rejected for the trial mechanic: StoreKit's trial starts at *purchase*, but ours must start at *first photo delivery* (the peak demonstrated-value moment). The window is therefore an app-managed entitlement, kept distinct from any StoreKit intro offer.
- **Letting the server hold a readable photo / a key.** Rejected — it is the whole thing the product refuses to be. The relay is blind by construction.
- **A developing→fixed two-state with a cool-off (the first publish model).** Superseded (§2.3). The cool-off bought a "guaranteed total recall" window only by making a freshly shared photo view-only — which a hostile client that had already decrypted it could defeat anyway, an honesty caveat we had to state. Instant landing plus retraction-for-the-whole-window is simpler, removes the caveat, and gives a far longer (if best-effort) recall.
- **Deferring delivery to the end of the retention window (download-as-intent).** Considered as the maximal-recall design — recipients signal intent, copies land only at expiry, so a recall before then is truly total. Rejected: it inverts the "see your child's day as it happens" promise (month-late delivery by default), forces one knob to serve both the browse window and delivery latency, breaks the trial's "first photo delivered" value moment, and the screenshot vector makes even its "guaranteed" recall leaky. The marginal gain over instant + window-long retraction did not justify gutting the feature's reason to exist.
- **A non-destructive Share that springs the photo back onto the strip.** Rejected: it never clears the photo from the Light Table to-do list, so the work queue never empties and progress is unreadable. Replaced by dispatch-and-clear (§2.3) — the chips hold "where it goes" and one flick sends to all armed destinations and removes the photo from the list.
- **Auto-routing a shared photo into every Click its subjects appear in.** Rejected: it explodes the blast radius silently, defeats the per-Click distribution consent and the per-Click first-share confirm, and contradicts the "be sure when you share" posture. Sharing is always a deliberate choice of one or more contributing Clicks (§2.3).

## 4. Consequences

- **The "nothing is retained on our servers" claim changes, honestly.** We now briefly hold encrypted, time-limited, undecryptable-by-us photos in transit. The honest replacement: "we never hold a photo we can read, and we delete what we hold within a set window." The "what we store" page grows by one line. This brand-spirit change is owned with the brand sprint but recorded here as a consequence of the feature, per the project's "triggering feature ships its own brand/protocol updates" rule.
- **"Free for parents" is repositioned to "free to enrol and protect."** Enrolment, recognition, and protection stay free; receiving is the paid convenience. The copy-guide preferred-phrase table is updated.
- **One verb rename across the app: "Develop" → "Download" for the save-to-Photos action**, and "develop" is otherwise **retired** — with the developing/fixed state gone it names no action or state at all. Two new verbs enter: **Share** (publish to a Click's stream) and **Retract** (pull a shared photo back). Touches existing UI copy and the copy guide, not just streaming.
- **The Light Table reworks into the publish surface.** Its bottom becomes the stream collage; the keep-and-hang gesture becomes a destination-chip dispatch that clears the to-do list. This is the post-v1.0 evolution of the v1.0 Light Table code (the drying line, the keep fly, the hand-carry steer all carry over), not a v1.0 change.
- **`rotate_group_key` gains work.** Every rotation now also re-wraps unshredded stream blob keys and re-seals their face-region sidecars for remaining members (Decision A) — more to do per rotation, but it preserves the in-flight gallery.
- **New entities and RPCs, designed but post-v1.0.** `StreamBlob`, `StreamBlobSubject`, `StreamEntitlement`; `optin.distribute`; `click.streaming_enabled` / `stream_ttl_days`; `membership.receive_scope`; a streaming RPC family (publish, set-distribution, set-receive-scope, list-stream, fetch-ciphertext, the withdrawal pair, sync-subscription). Recorded in data-model §4.4 / §7.10. They are not part of the v1.0 surface.
- **Source-agnostic entitlement is free to bake in now.** School-sponsored streaming needs no schema change later because the entitlement already carries `source` + `sponsoring_click_id`.
- **A new, small metadata leak.** Subject tags reveal which person ids co-appear in a photo within a Click — incremental co-appearance metadata on top of the conceded social graph. Flagged for the DPIA and the v2 metadata-hiding scope (PROTOCOL.md §10).
- **A trust concession removed.** With no developing/view-only state, the first design's "view-only is honest-clients-only" caveat is gone — there is no half-delivered state to caveat. The only residual limit is the universal one: anything a recipient can see, they can screenshot — true of any delivered photo, stated plainly, not special to streaming.
- **`StreamBlob` loses its `state` column** and the download gate loses its `state = 'fixed'` clause (data-model §4.4 / §7.10); the `revoke_stream_blob` RPC becomes `retract_stream_blob`, available for the whole window. Instant landing has no developing/fixed.
- **Protocol-spec-first still governs.** The normative cryptography (the relay-and-distribution section, the rotation re-seal, the withdrawal re-publish, the instant-landing publish + window-long retraction) lands in PROTOCOL.md before any code. This ADR and the data-model are the design inputs.

## 5. References

- **[docs/myclick-streaming.md](../myclick-streaming.md)** — the customer-facing feature doc (the locked decisions, the publish-and-save model, the receive model, the seen-map).
- **[data-model.md §4.4](../data-model.md)** — streaming relay storage (`StreamBlob`, `StreamBlobSubject`, `StreamEntitlement`, the `OptIn.distribute` flag, the `Click` / `Membership` additions); **§7.10** — Family 9, the streaming relay RPC surface; **§7.1 / §7.7** — the `rotate_group_key` re-seal extension (Decision A); **§9.2** — the on-device-only seen-map note.
- **`PROTOCOL.md`** (public [myclick-protocol](https://github.com/carlheinmostert/myclick-protocol) repo) — the relay-and-distribution section this ADR is the decision record for (to be authored before implementation, protocol-spec-first).
- **[ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md)** — the on-device encrypted store and the Light Table pocket the publish model and the photographer's longer-leash own copy build on.
- **[ADR-0007](0007-encrypted-face-crop-sidecar.md)** — the encrypted aligned face crop the withdrawal re-blur reuses to re-obscure a withdrawn child against the exact known region without re-detection.
- **[ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)** — the group-key distribution and membership-keying invariants the relay's per-blob group-key wraps ride on.
- **[ADR-0015](0015-duplicate-child-enrolment-consent.md)** — the ADR that already held the 0015 number (why this one is 0016); ADR-0014 is reserved for Mode B.
