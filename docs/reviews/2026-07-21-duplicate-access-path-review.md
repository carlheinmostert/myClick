# Duplicate-access-path review — light-table wave (2026-07-21)

## Table of Contents

- [Context](#context)
- [Already being fixed](#already-being-fixed)
- [High findings](#high-findings)
  - [DUPC-1 and DP1 — Decrypted original video stranded in tmp outside every cleanup regime](#dupc-1-and-dp1--decrypted-original-video-stranded-in-tmp-outside-every-cleanup-regime)
  - [UI2S-1 — Strip-band Live scrubber still silently commits the key photo](#ui2s-1--strip-band-live-scrubber-still-silently-commits-the-key-photo)
  - [UI2S-2 — Publish retry success never consumes the frame](#ui2s-2--publish-retry-success-never-consumes-the-frame)
  - [SB1 — Delivery narrowing evaluates the publisher identity, not the recipient](#sb1--delivery-narrowing-evaluates-the-publisher-identity-not-the-recipient)
  - [SB2 — The notification outbox keeps a wrap copy that crypto-shred never touches](#sb2--the-notification-outbox-keeps-a-wrap-copy-that-crypto-shred-never-touches)
  - [SB3 — delete_person destroys the rows the delivery gate depends on](#sb3--delete_person-destroys-the-rows-the-delivery-gate-depends-on)
- [Medium findings](#medium-findings)
  - [DUPC-2 — Pocket develop temps re-implement the playback-temp job without the doctrine](#dupc-2--pocket-develop-temps-re-implement-the-playback-temp-job-without-the-doctrine)
  - [DUPC-3 — Plate aperture geometry re-declared outside NegativeTrimFrame](#dupc-3--plate-aperture-geometry-re-declared-outside-negativetrimframe)
  - [DUPC-4 — APNs environment keys and derivation duplicated across the two token registrars](#dupc-4--apns-environment-keys-and-derivation-duplicated-across-the-two-token-registrars)
  - [DUPC-5 — Enrolment capture-quality default defined twice](#dupc-5--enrolment-capture-quality-default-defined-twice)
  - [DUPC-6 — Stream poke payload keys parsed by three independent literal sets](#dupc-6--stream-poke-payload-keys-parsed-by-three-independent-literal-sets)
  - [DUPC-7 — The match-threshold resolver triplicated across three files](#dupc-7--the-match-threshold-resolver-triplicated-across-three-files)
  - [DP3 — Fresh roster store constructions run the destructive reconciliation mid-session](#dp3--fresh-roster-store-constructions-run-the-destructive-reconciliation-mid-session)
  - [DP4 — Hub snapshot atomic write-throughs vs the sync load-await-save span](#dp4--hub-snapshot-atomic-write-throughs-vs-the-sync-load-await-save-span)
  - [DUP-1 — opt_in_person cleartext-PII guard reverted by a stale-base rebuild](#dup-1--opt_in_person-cleartext-pii-guard-reverted-by-a-stale-base-rebuild)
  - [DUP-2 — Two subscription upserts with opposite ownership semantics](#dup-2--two-subscription-upserts-with-opposite-ownership-semantics)
  - [UI2S-3 — Obscure style read at the shutter for stills but at render time for video](#ui2s-3--obscure-style-read-at-the-shutter-for-stills-but-at-render-time-for-video)
  - [UI2S-4 — Two live copies of the server roster heal](#ui2s-4--two-live-copies-of-the-server-roster-heal)
  - [CFG1 — Fastfile still models a single-target app](#cfg1--fastfile-still-models-a-single-target-app)
  - [CFG2 — Two URL-scheme selection rules in one router](#cfg2--two-url-scheme-selection-rules-in-one-router)
  - [CFG3 — Two independent ECIES implementations cross-used in one round trip](#cfg3--two-independent-ecies-implementations-cross-used-in-one-round-trip)
  - [CFG4 — Live Activity wire contract hand-mirrored in three places](#cfg4--live-activity-wire-contract-hand-mirrored-in-three-places)
  - [CFG5 — Provenance stamped with the rejected myclickapp.com namespace](#cfg5--provenance-stamped-with-the-rejected-myclickappcom-namespace)
  - [CFG8 — APNs environment decided by three unlinked knobs](#cfg8--apns-environment-decided-by-three-unlinked-knobs)
  - [SB4 — Two byte-plane signers for the same storage path across the R2 cutover](#sb4--two-byte-plane-signers-for-the-same-storage-path-across-the-r2-cutover)
  - [SB5 — publish_stream_blob never checks streaming_enabled](#sb5--publish_stream_blob-never-checks-streaming_enabled)
  - [SB6 — Poke decrypt surfaces still speak legacy BlobCrypto](#sb6--poke-decrypt-surfaces-still-speak-legacy-blobcrypto)
- [Low findings](#low-findings)
  - [DUPC-8 — The delete red defined independently in both design systems](#dupc-8--the-delete-red-defined-independently-in-both-design-systems)
  - [CFG6 — Three hand-rolled poke parsers with already-divergent required fields](#cfg6--three-hand-rolled-poke-parsers-with-already-divergent-required-fields)
  - [CFG7 — Provenance embed failure policy diverges by media type](#cfg7--provenance-embed-failure-policy-diverges-by-media-type)
  - [SB7 — stream-blobs deny policies are permissive no-ops](#sb7--stream-blobs-deny-policies-are-permissive-no-ops)
  - [SB8 — An uninventoried fifth reader of stream-blob wraps](#sb8--an-uninventoried-fifth-reader-of-stream-blob-wraps)
- [Patterns](#patterns)
- [The rejected finding](#the-rejected-finding)

## Context

Carl requested a focused review of the light-table wave (merge candidate `61d1c909`, 2026-07-21) for **duplicate access paths** to code and data — the repo's named defect class: the same data reachable via two code paths that can disagree, or the same value or definition maintained twice.

Method. Six dimension finders swept the wave, one per dimension:

1. duplicated constants
2. dual iOS data paths
3. DB definition paths
4. two-surface UI mutations
5. config/metadata duplication
6. server-boundary dual access

Every finding was then adversarially verified by two independent lenses — a **reality** lens (are both paths actually live and unsynchronised at this HEAD?) and a **consequence** lens (does divergence matter, and at what severity?). 74 agents ran in total. 34 findings came back; 33 were sustained and 1 was refuted. Severity follows the review rubric: **high** — wrong behaviour or a privacy/crypto/retention violation reachable today; **medium** — a latent divergence needing one plausible change to bite; **low** — hygiene or cosmetic. Where verification corrected the finder's severity or narrative, the correction is recorded in that finding's Verification paragraph.

Known instances of the class that were already fixed or tracked before the review ran were excluded as inputs: the band/loupe scrub divergence, the bucket axis, CFBundleVersion, the video threshold pin, receive_scope, ordinal 0065, the world_id placeholder, and OCD56/57.

This document is the durable record. It states what was found and what was verified; it makes no calls on priority or sequencing — those are made in conversation, not here.

## Already being fixed

Two findings are already in flight as of this writing (2026-07-21). Do not re-fix them; check the branches first.

- **UI2S-1** (band scrub auto-commit) — being fixed on branch `fix/band-scrub-keyphoto-autocommit`.
- **DUPC-1 / DP1** (videorender tmp reaper coverage) — being fixed on branch `fix/render-temp-reaper-coverage`. That fix also folds in **DUPC-2** (the pocket develop temps join the same reaper/protection doctrine).

## High findings

### DUPC-1 and DP1 — Decrypted original video stranded in tmp outside every cleanup regime

**One defect, found twice.** The duplicated-constants finder (DUPC-1) and the dual-iOS-data-paths finder (DP1) independently converged on the same defect from two directions — the reaper's prefix list missing a writer's namespace, and the render worker re-creating the exact on-disk state the scratch-journal regime exists to make safe. They are merged here as one entry. **Fix in flight:** branch `fix/render-temp-reaper-coverage` (see [Already being fixed](#already-being-fixed)).

Severity: high (both finders; both sustained high). Dimensions: duplicated constants + dual iOS data paths. Location: `ios/MyClick/Camera/VideoRenderWorker.swift:249`.

The duplicate paths:

- `ios/MyClick/Camera/VideoRenderWorker.swift:249-255` (writer: renderOne decrypts the sealed original via `store.decryptOriginalVideo(id)` at :230 and writes it cleartext to `temporaryDirectory/videorender-in-<id>.mov`; only cleanup is an in-process defer)
- `ios/MyClick/Review/LightTable/LightTablePlaybackTemp.swift:60-68` (the launch reaper's independent owned-namespace list: `sweptPrefixes = ["myclick-lt-playback-", ModeBImportTemp.filenamePrefix]` — `videorender-` is absent)
- `ios/MyClick/Store/CaptureScratchJournal.swift:123` + `ios/MyClick/MyClickApp.swift:208-213` (the sanctioned path for an on-disk unobscured original: dedicated `tmp/video-capture` directory, pre-registered journal record, launch reconciliation driven to empty before any media surface exists — ADR-0005/ADR-0034, PROTOCOL §8.4; the render worker's tmp write is outside all of it)

Why they can disagree: the set of "owned temp namespaces that must survive-a-crash-clean" is defined twice — each writer mints its own prefix literal, and LightTablePlaybackTemp holds an independent `sweptPrefixes` list whose doc claims it is "the app's ONE launch reaper for every owned temp namespace". Nothing synchronises a writer's new prefix into the reaper's list; the render worker's namespace was never registered, and it is also outside CaptureScratchJournal's `video-capture/` scope. Its only deletion is a defer — the mechanism the reaper's own doc (:37-41) says is exactly what does not run on crash or force-quit. The scratch-journal path guarantees any interrupted-capture cleartext movie is destroyed at next launch; the render-worker path re-creates the same on-disk state — a full cleartext unobscured original in tmp — with no journal record, no launch reconciliation, and no sweep prefix.

Failure scenario (as corrected by verification): user records a long clip; the async pocket render decrypts the unobscured original — strangers' faces included — to `tmp/videorender-in-<id>.mov` and is force-quit or jetsammed mid-render (video render is this codebase's documented memory-pressure hot path; the X63 stuck-bar symptom actively invites a force-quit). The defer never runs and the cleartext original persists: until a later relaunch's full re-render completes, indefinitely if the app is not relaunched or re-crashes on the same clip, and permanently in the shred race — if the item is shredded before its re-render runs, `renderOne` throws at `decryptOriginalVideo` (line 230, which precedes the tmp write and the defer), so the stranded file is never touched and outlives a crypto-shred that reported success. This violates ADR-0005's "no recoverable cleartext original ever persists" and the crypto-shred-on-discard guarantee. NSFileProtectionComplete plus backup exclusion soften at-rest exposure, but the guarantee is about persistence, not at-rest encryption.

Evidence: `VideoRenderWorker.swift:230` `let movie = try store.decryptOriginalVideo(id)`; :249 `let inURL = tmpDir.appendingPathComponent("videorender-in-\(id).mov")`; :252-255 `defer { try? FileManager.default.removeItem(at: inURL) ... }`. `LightTablePlaybackTemp.swift:3-5` "the app's ONE launch reaper for every owned temp namespace"; :68 `sweptPrefixes = [filenamePrefix, ModeBImportTemp.filenamePrefix]`. `decryptOriginalVideo`'s own doc (EncryptedPocketStore.swift:597-600): "held in memory only for the duration of the caller's use" — yet renderOne immediately lands it on disk. A repo-wide grep finds no other reference to `videorender-`.

Verification: all four verifier passes confirmed both paths live at `61d1c909` and found no synchroniser — no journal record, no sweep prefix, no test, and `setOnRenderFailed` never bound in production. The verifiers **corrected the finders' headline scenario**: the launch drain (ViewfinderModel.swift:698-703) re-enqueues `.rendering` items, and because the tmp path is deterministic per pocket id, a successful re-render overwrites and defer-deletes the stranded file — so the common single-crash case self-heals at the next full re-render; and the X62 guards make a `.rendering` item unshreddable from the UI while it is actively rendering, so "shred succeeds, file persists" is not reachable exactly as the finders wrote it. What survives, and carries the high severity, is the crash-strand path (hours-to-indefinite exposure vs the stated seconds), the repeat-crash loop on the same long clip, and the shred-before-re-render race above, where the strand is permanent. The verifiers also noted the repo's own CaptureScratchJournal header names precisely this artifact class ("the single most sensitive artifact the capture path ever writes") as requiring journal-before-bytes plus launch reconciliation — which this write has neither of.

### UI2S-1 — Strip-band Live scrubber still silently commits the key photo

**Fix in flight:** branch `fix/band-scrub-keyphoto-autocommit` (see [Already being fixed](#already-being-fixed)).

Severity: high (sustained high). Dimension: two-surface UI mutations. Location: `ios/MyClick/Review/LightTable/LightTableControlBand.swift:332`.

The duplicate paths:

- `ios/MyClick/Review/LightTable/LightTableControlBand.swift:332` — strip control band (BandLivePlaybackRow, mounted at LightTableView.swift:2576 for the centred Live frame): scrub-END commits `session.setKeyPhoto(id:timeSeconds:)` immediately, no prompt, no route back to the shutter still
- `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift:2637-2658` — loupe: scrub-end only PARKS and raises LoupeKeyPhotoPrompt (LightTableLayout.swift:648-761); setKeyPhoto fires solely from the prompt's "Make Key Photo" (2644) or "Reset" (2651) buttons

Why they can disagree: commit `3e7b9da2` (2026-07-21, merged in this wave as `fix/loupe-keyphoto-prompt`) implemented Carl's ruling that "scrubbing is LOOKING; committing is a separate deliberate act" — but only in the loupe. Nothing synchronises the two scrub surfaces: they are independent views calling the same session mutator under opposite confirmation rules. The strip band also has no restore affordance at all (its `isFullResShutter` parameter at :314 is now unused), while the loupe offers Reset.

Failure scenario: a user pages the filmstrip to a Live Photo and drags the band's scrubber just to watch the motion (the X34 WYSIWYG preview invites exactly this). On finger-lift, setKeyPhoto persists that movie time, flips `keyPhotoIsFullResShutter` to false, and rewrites the poster to a movie-res frame — silently, with no prompt and no undo on the strip. The next develop writes the movie-res scrubbed frame to Apple Photos instead of the full-res shutter still — the exact "merely LOOKING rewrote the stored key photo" defect the loupe fix's own doc names as wrong, still live on the second surface.

Evidence: `LightTableControlBand.swift:331-332` "// Live addition: commit the picked movie time as the key photo on scrub-END only. if !editing { _ = session.setKeyPhoto(id: frameID, timeSeconds: scrub) }". `LightTableLayout.swift:650-659` documents the 2026-07-21 model and names the silent commit as the defect. `git show 3e7b9da2 --stat` lists LightTableInspectEditor/LightTableLayout/LivePhotoKeyPhotoScrub only — LightTableControlBand.swift untouched.

Verification: both verifiers confirmed the two surfaces live and independent at this HEAD, confirmed no wave commit touched the band file (its last commit is X34, which had deliberately unified both surfaces on the old commit-on-scrub-end model before the ruling changed), and confirmed the ruling is stated as the general model with no strip-band carve-out. They established the consequence is data loss, not cosmetics: `setKeyPhoto` persists to the pocket sidecar, and after publish the pocket — including the preserved full-res render blob — is crypto-shredded, making the unintended pick irreversible. One overstatement trimmed: "permanently" is not quite right pre-publish, because the loupe's Reset flow can restore the shutter still; this does not lower severity, since the strip surface itself offers no undo and publish converts the silent rewrite into permanent loss. This is a post-fix instance of the shape, not a re-report of the excluded known band/loupe item.

### UI2S-2 — Publish retry success never consumes the frame

Severity: found medium, **verified high** — it bites today on every successful retry, with no code change needed. Dimension: two-surface UI mutations. Location: `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift:1239`.

The duplicate paths:

- `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift:713-723` — flick path: resolveDelivery tallies deliveryTallies and fires onPublishOutcome once; host LightTableView.swift:4182-4189 consumePublishedFrame acts only while consumingFrameIDs contains the frame (inserted at flick, LightTableView.swift:4132; removed on outcome, 4195)
- `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift:1232-1240` — retry path: maybeCompleteFrameAfterRetry scans glyph phases instead of tallies and fires onPublishOutcome(frameID, true); called at 1167 (stream retry, after markDelivered → phase .delivered → completes) but at 1213 (My Photos retry, after beginAck → phase .chasing → counted stillInFlight → never completes, and never re-checked)

Why they can disagree: two independent "when is the photo consumed after publish" mechanisms exist. The flick path uses per-frame delivery tallies plus a host-side `consumingFrameIDs` handshake; the retry path uses a glyph-phase scan. Nothing keeps them coherent: (a) the host guard `guard consumingFrameIDs.contains(frameID) else { return }` drops every retry-sourced outcome, because the id was removed when the original failure ran applyPublishOutcome; (b) the two near-identical retry twins additionally order the completion check differently — stream retry checks while the glyph is `.delivered`, My Photos retry checks while it is `.chasing`, so even the model-side completion never fires there.

Failure scenario: flick-publish a photo while offline; delivery fails, applyPublishOutcome(false) restores the frame (cancelShred) and clears consumingFrameIDs. Reconnect and tap Retry on the failure sheet; the retry succeeds — "Published → Click" / "Saved to My Photos" flashes and the glyph departs — but onPublishOutcome(true) is either never fired (My Photos, ordering) or silently dropped by the host guard (stream). The frame stays on the Light Table and its sealed original is never crypto-shredded on that publish, contradicting maybeCompleteFrameAfterRetry's own contract ("consume the frame only when every destination … has finished") and diverging user-visibly from first-attempt behaviour, where success consumes the photo and shreds the original (ADR-0008 gate at LightTableView.swift:4199).

Evidence: `LightTablePublishModel.swift:1230-1239` contract comment plus `onPublishOutcome(frameID, true)`; `LightTableView.swift:4183` host guard with the only insert at publishCurrentFromStrip (4132); retryMyPhotosSave orders beginAck (1210, sets `.chasing`) before the check (1213) and stillInFlight counts `.chasing` (1235-1237); retryStreamPublish orders markDelivered (1164) before its check (1167).

Verification: both verifiers traced the full chain and confirmed both failure legs deterministically: the My Photos retry can never fire the outcome (phase ordering; neither markDelivered nor depart re-checks), and the stream retry's outcome is always dropped by the host guard because the id was removed at the original failure and retry is dispatched model-only with no host re-insert. No alternate consumption path exists; the model's contract comment states the opposite of what executes. Both corrected the severity from medium to high: this is not latent — it bites on 100% of successful retries, with user-visible wrong behaviour (success flash, glyph departs, photo stays), the sealed original outliving its confirmed publish against the shred-on-publish retention contract (ADR-0005 / PROTOCOL §8), and an invitation to double-publish. The failure direction is safe — the original is retained E2EE, never wrongly shredded — which keeps it at the floor of high.

### SB1 — Delivery narrowing evaluates the publisher identity, not the recipient

Severity: high (sustained high). Dimension: server-boundary dual access. Location: `supabase/migrations/0086_membership_admitted_at_join_window.sql:262`.

The duplicate paths:

- `supabase/migrations/0086_membership_admitted_at_join_window.sql:262` — `public.is_admin(p_click_id := v_click_id)` inside _stream_blob_deliverable_to, which is parameterised by p_account_id
- `supabase/migrations/0005_predicates.sql:130` — is_admin resolves `m.account_id = auth.uid()`, ignoring the gate's p_account_id
- `supabase/migrations/0065_stream_notification_delivery.sql:296 + :193` — _enqueue_stream_notifications calls _stream_notification_recipient_eligible(m.account_id, ...) which delegates to _stream_blob_deliverable_to(p_account_id, ...) while auth.uid() is still the publisher (enqueue runs inside publish_stream_blob)

Why they can disagree: the helper takes `p_account_id` precisely so the notification path can evaluate deliverability for OTHER accounts, and every clause (membership, receive_scope, guardianship, join window) uses `p_account_id` — except the school-Click "all"-narrowing, which calls `is_admin` and therefore evaluates the SESSION identity. The two identities coincide only on the fetch/list paths where callers pass auth.uid(); nothing synchronises them on the enqueue path.

Failure scenario: school (asymmetric) Click; the publisher is a marketing officer with is_admin=true. A member holding receive_scope='all' is evaluated with the narrowing skipped — because the gate asked whether the PUBLISHER is an admin — so a delivery row is enqueued and the APNs poke carries signed_url + wrapped_blob_key for a photo the five-clause fetch gate (evaluated as that member) would deny; the NSE and StreamPokePrefetcher download and decrypt it with the group key the member holds. Reverse skew: a non-admin staff publisher makes genuinely-entitled school admins with scope 'all' fail the narrowing and silently lose pokes.

Evidence: 0086:262 `if v_category = 'school' and not public.is_admin(p_click_id := v_click_id) then`; 0005:129-130 `where m.click_id = p_click_id and m.account_id = auth.uid()`; 0065:296 and :193 wire the per-recipient evaluation; enqueue is `perform public._enqueue_stream_notifications(v_blob_id)` inside publish_stream_blob (0065:531), so auth.uid() = publisher.

Verification: both verifiers confirmed all three paths live, that the same branch's own fallback uses `g.account_id = p_account_id` (the trigger condition and its consequence consult different identities — accident, not design), that no account-parameterised is_admin overload exists, that eligibility is frozen at enqueue with no re-check at claim or in the edge function, and that zero school coverage exists in the 0065/0086 tests. **One scenario correction:** an ordinary school parent cannot set scope 'all' — set_receive_scope rejects it and school joins default to 'mine' — so the leak state arises residually, not directly: a can_capture staffer legitimately sets 'all', is later demoted, and nothing resets the scope; the narrowing is the only enforcement holding that account to 'mine', and it is skipped whenever the publisher is an admin (the canonical school publisher). The reverse skew — admins silently losing pokes when a non-admin staff photographer publishes, the domain model's standard asymmetric configuration — is reachable today with zero unusual state. Policy-violating decryptable-content push in a plausible residual state, plus wrong behaviour reachable today: high stands.

### SB2 — The notification outbox keeps a wrap copy that crypto-shred never touches

Severity: high (sustained high). Dimension: server-boundary dual access. Location: `supabase/migrations/0065_stream_notification_delivery.sql:287`.

The duplicate paths:

- `supabase/migrations/0065_stream_notification_delivery.sql:271-303` — enqueue snapshots `encode(v_blob.wrapped_blob_key, 'base64')` + storage_path into the outbox; :50-53 'sent/failed history is retained'
- `supabase/migrations/0075_shred_reroute_to_r2.sql:39-44` (also 0046:53-58, 0045:352, 0048:155) — every shred/retract/supersede path nulls ONLY stream_blob.wrapped_blob_key
- `supabase/migrations/0065_stream_notification_delivery.sql:315-376` — claim_stream_notification_deliveries dispatches pending rows with no re-check of stream_blob.state

Why they can disagree: 0074/0075 state the crypto-shred guarantee holds "the instant the wrap is gone" and "never depends on the async drain". That is only true if stream_blob.wrapped_blob_key is the sole persistence of the wrap. The enqueue path duplicates the wrap (and storage path) into stream_notification_delivery, where it survives shred indefinitely — no shred function, no cleanup job, and no cascade touches it (the FK cascades only on stream_blob row DELETE, and shred marks rather than deletes). Nothing synchronises the two copies.

Failure scenario: publish → pokes enqueued for N devices (wrap snapshot per row). The subject's guardian withdraws and the blob is retracted/shredded: stream_blob.wrapped_blob_key = null, but every outbox row (pending AND retained sent history) still holds the wrap b64. Post-R2-cutover the byte delete is an async drain capped at 10 attempts that stalls entirely if STREAM_SHRED_SECRET is absent — so group-key-wrapped content keys for shredded photos persist server-side alongside potentially-undeleted ciphertext. The "we cannot decrypt / it is unrecoverable" audit claim is falsified by a table the shred design never inventoried.

Evidence: 0065:287 `encode(v_blob.wrapped_blob_key, 'base64'),`; 0065:51-53 unique-index comment "sent/failed history is retained"; 0075:40 `set wrapped_blob_key = null` with comment "the ciphertext is unrecoverable the instant the wrap is gone"; 0065:334-343 claim CTE filters only delivery state/available_at, never stream_blob.state.

Verification: both verifiers confirmed the core duplicate persistence at every anchor — one wrap copy per recipient device, retained by design, with a whole-tree grep finding zero deletes or scrubs of the outbox from any shred path, no cleanup cron, no cascade (shred marks rather than deletes), no blob-state re-check in the true-latest claim function, and no inventory of the outbox in ADR-0030 or ADR-0041. **One leg was partially refuted:** "a poke claimed after the shred still delivers a withdrawn photo to devices" is NOT reachable in the committed pre-cutover code, because _shred_blob_object deletes the storage object synchronously in the same transaction, so mintSignedUrl fails and the poke is never dispatched; post-cutover delivery is likewise unproven at this HEAD. The refuted leg does not carry the severity: what is reachable today, on every poked blob, is the retention harm itself — indefinite, shred-proof server-side retention of wrap key material plus storage_path and Click routing, directly contradicting the documented crypto-shred/erasure posture (ADR-0041 §2.4, PROTOCOL §8) and the POPIA/GDPR erasure story after a guardian withdraws — and the already-committed 0075 removes the synchronous byte-delete that is currently the only thing standing between wrap-copy retention and actual shredded-photo recoverability by any group-key holder. High stands.

### SB3 — delete_person destroys the rows the delivery gate depends on

Severity: high (sustained high). Dimension: server-boundary dual access. Location: `supabase/migrations/0056_delete_person.sql:117`.

The duplicate paths:

- `supabase/migrations/0056_delete_person.sql:117-118` — `delete from public.distribution_revocation` and `delete from public.stream_blob_subject` for the person, with NO shred/retract of live stream_blob rows featuring them
- `supabase/migrations/0045_withdrawal_and_reblur_rpcs.sql:65-69` — withdraw_distribution upserts the revocation marker, documented as 'MONOTONE... can never LOWER it' and 'STOP is the load-bearing half'
- `supabase/migrations/0086_membership_admitted_at_join_window.sql:204-214 and :250-257` — gate clause 5 (withdrawal denial) and the 'mine' scope both resolve exclusively through stream_blob_subject joined to distribution_revocation/guardianship

Why they can disagree: two consent-removal paths mutate the same underlying "stop distributing this child" state through different rows. withdraw_distribution ADDS the row the gate honours; delete_person REMOVES that row plus the subject links, without touching the blobs themselves. The gate can only deny what the rows still describe, so the strongest removal action (full purge, ADR-0023 "delete must purge the server") produces the weakest distribution outcome. Nothing reconciles them: delete_person's own safety note reasons only about Photos copies being unreachable, but Stream blobs ARE server-served and stoppable (0086 argues this at length).

Failure scenario: guardian withdraws their child from a class Click (revocation epoch > every prior blob's consent_epoch — all live photos containing the child stop delivering to every member). Guardian then escalates to deleting the child entirely. delete_person removes the revocation row and all stream_blob_subject links; the blobs remain state='live' with intact wraps and ciphertext for up to the 30-day TTL. _stream_blob_deliverable_to now finds no subject carrying a revocation (clause 5 passes) — every previously-withheld photo of the deleted child re-lists and re-delivers to 'all'-scope members, and no future withdrawal is possible because the person row is gone.

Evidence: 0056:117-118 (the two deletes; no stream_blob statement anywhere in the function); 0045:73-74 "the withdrawal of the *marker* still stands (STOP is the load-bearing half)"; 0086:204-213 clause 5 joins stream_blob_subject to distribution_revocation.

Verification: both verifiers confirmed the end-to-end scenario against shipped code: the canonical delete_person is byte-identical to 0056 (single definition), no trigger shreds blobs on subject or person delete, the device delete flow (RosterAuthority.delete) calls delete_person with no prior withdrawal, and ADR-0023's forward-only rationale reasons only about Photos copies, never server-held live blobs — the re-open consequence is documented nowhere as deliberate. After the purge, clause 5 passes for every previously-withheld blob, clause 6 passes for pre-upload admittees, symmetric 'all' scope returns true, and the previously-withheld (possibly clear) photos re-list and re-serve for up to 30 days. The verifiers strengthened the irreversibility leg: the corrective machinery is destroyed with the rows — withdraw_distribution, fetch_for_reblur, and republish_stream_blob all gate on the guardianship/subject rows that delete_person just removed — so there is no remaining stop lever until TTL expiry. A child-photo privacy and consent violation reachable today through two ordinary guardian actions: high stands.

## Medium findings

### DUPC-2 — Pocket develop temps re-implement the playback-temp job without the doctrine

**Being folded into the DUPC-1/DP1 fix** on branch `fix/render-temp-reaper-coverage` (see [Already being fixed](#already-being-fixed)).

Severity: medium (sustained medium). Dimension: duplicated constants. Location: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift:630`.

The duplicate paths:

- `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift:629-632` (developRenderVideo writes the decrypted obscured render to `temporaryDirectory/<record.id>.mov` via plain `movie.write(options: .atomic)`, defer-only cleanup)
- `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift:660-669` (developLivePhoto: `<id>-raw.mov` / `<id>-live.heic` / `<id>-live.mov`, same plain write + defer)
- `ios/MyClick/Review/LightTable/LightTableSession.swift:758-759` + `ios/MyClick/Review/LightTable/LightTablePlaybackTemp.swift:58-83` (the parallel doctrine for the same artifact class: distinctive `myclick-lt-playback-` prefix, FileProtection.writeProtected, launch sweep backstop)

Why they can disagree: two independent implementations of "decrypt a pocket render movie to tmp for a system handoff" evolved side by side. The Light Table playback path got the full doctrine (distinctive prefix so the reaper can claim it, NSFileProtectionComplete + backup exclusion via writeProtected, launch-sweep backstop); the develop-to-Photos path uses bare record-UUID filenames — which structurally CANNOT be registered with the reaper, since isOurs() requires a prefix and the sweep "must never blindly empty" tmp — plus plain Data.write with no file protection. Nothing ties the two doctrines together; each new decrypt-to-tmp call site picks one by imitation.

Failure scenario: crash or force-quit between the temp write and the videoSaver.save / liveSaver.saveLivePhoto completion (Photos writes can stall on library locks) strands plaintext-of-recognised-faces movies in tmp — the exact artifact class LightTablePlaybackTemp exists to reap — with no owner, no prefix the launch sweep will match, and no NSFileProtectionComplete. They persist until iOS storage-pressure purge.

Evidence: `EncryptedPocketStore.swift:630-631` `.appendingPathComponent("\(record.id).mov"); try movie.write(to: tmp, options: .atomic)` (contrast `LightTableSession.swift:759` `try FileProtection.writeProtected(data, to: url)`). `LightTablePlaybackTemp.swift:18-19` documents the class as "plaintext-on-disk of recognised faces, written into temporaryDirectory with NSFileProtectionComplete + backup exclusion" — a description the develop path fails on both counts.

Verification: both verifiers confirmed both paths live (the develop temps are reached from the Light Table commit and Publish-to-Photos flows) and every refutation failed: the sweep's prefix match can never claim bare-UUID files; no data-protection entitlement exists in project.yml, so the plain writes land at CompleteUntilFirstUserAuthentication (readable while locked, after first unlock — the protection-gap claim mildly overstated only for the pre-first-unlock edge); the saver takes no ownership, and PhotoLibrarySaver.save(videoAt:) even mints a second unprotected, unswept temp via ProvenanceVideoWriter.embed; FileProtection's own doc says the primitive exists because exactly this posture omission recurred before (issue #442). Severity stays medium rather than high because the artifact is the obscured render — consented faces only, which the codebase itself classes as "disk hygiene and posture" — not a cleartext original; it needs a crash window to bite, but violates the repo's own written posture on both the prefix and the protection count.

### DUPC-3 — Plate aperture geometry re-declared outside NegativeTrimFrame

Severity: medium (sustained medium). Dimension: duplicated constants. Location: `ios/MyClick/Review/LightTable/LightTableView.swift:565`.

The duplicate paths:

- `ios/MyClick/Review/LightTable/NegativeTrimFrame.swift:52,54,63` (the drawing truth, all private: rebate = 26, holeSize = CGSize(11,14), gutter = 6)
- `ios/MyClick/Review/LightTable/LightTableView.swift:565,571` (independent re-declarations plateRebate = 26 / plateGutter = 6; consumed by the AH32 tap→picture un-projection at :2125-2126 and :2194-2196, the laser-cut aperture math at :1735/:3114, and the control-band width at :1730)
- `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift:2551` (frameHoleHeight = 14, 'mirrors NegativeTrimFrame.holeSize.height (private to that view)')

Why they can disagree: the values that bound a plate's picture aperture are drawn from NegativeTrimFrame's private constants but re-typed as fresh literals in two other files; the admitted synchroniser is a comment ("mirrors NegativeTrimFrame.rebate (which is private to that view)"). Any tune of the film look in NegativeTrimFrame — a "device-tunable" class of constant in this codebase — silently leaves the copies behind.

Failure scenario: Carl tunes NegativeTrimFrame.rebate from 26 to 30 for the film look. The strip renders with the new rebate, but the AH32 strip-tap un-projection still subtracts 26, so a tap to place a manual obscure mask lands ~4pt off the finger in picture space — a user-visible mis-place in the privacy affordance — and the laser cut's empty-band cutoff and control-band aperture reserve compute against the stale aperture.

Evidence: `LightTableView.swift:562-571` mirror comments plus the two private literals; `NegativeTrimFrame.swift:52` `private let rebate: CGFloat = 26`; `LightTableInspectEditor.swift:2551` `private let frameHoleHeight: CGFloat = 14` with the mirror comment at :2547.

Verification: both verifiers confirmed all three copies live and consumed by shipped code paths (tap un-projection, face-marker hit-testing, teleport picture rect, control band, laser cut), with no shared constant, no ADR, and a layout test that declares yet another independent literal 26 — it tests pure math against its own copy and cannot read either private app constant, so drift fails no test. NegativeTrimFrame carries no back-reference to its copies, so a tuner has no signpost. One nuance: the loupe zeroes its rebate/gutter for full-bleed, so the InspectEditor leg's drift impact is cosmetic; the LightTableView leg carries the finding alone. Medium is exactly right — everything agrees today, and the bite (mis-placed manual obscure masks, broken hit-tests) needs one explicitly invited change: the constants are labelled "Device-tunable" and feel-tuning is Carl's documented workflow.

### DUPC-4 — APNs environment keys and derivation duplicated across the two token registrars

Severity: medium (sustained medium). Dimension: duplicated constants. Location: `ios/MyClick/Notifications/LiveActivityTokenRegistrar.swift:10`.

The duplicate paths:

- `ios/MyClick/Notifications/AppNotificationRegistrar.swift:10-11` (writer's private copies of "notifications.apns.environment" / "notifications.apns.bundleID", written at :48-49) and :81-86 (environment derived via #if DEBUG sandbox/production)
- `ios/MyClick/Notifications/LiveActivityTokenRegistrar.swift:10-11` (reader's independent copies of the same two literals) and :67-77 (its own duplicate #if DEBUG sandbox/production fallback when the key is absent)

Why they can disagree: the same two UserDefaults keys are declared as separate private string literals in each file, and the APNs-environment computation itself exists twice. Nothing shared enforces agreement; the reader has a silent fallback (:72-76) that masks any divergence instead of failing loud, contra the project's no-silent-fallback rule.

Failure scenario: a later change versions the key in the writer (e.g. a `.v2` migration) or refines environment detection in one file only (e.g. TestFlight builds are Release yet use production APNs — a known subtlety that would be patched where the bug is noticed). LiveActivityTokenRegistrar then registers Live Activity push-to-start/update tokens under the wrong APNs environment: server pushes to the Live Activity silently never arrive, with no error anywhere because the fallback swallowed the miss.

Evidence: the two files declare identical private key literals at :10-11 each; the reader's :68-76 fallback is the writer's :81-86 derivation copied verbatim.

Verification: both verifiers confirmed the literals exist in exactly these two files (repo-wide grep), both private, with no shared constant, no test pinning either side, and ADR-0029 documenting token persistence but not the duplication. The reader's fallback plausibly serves a real bootstrap need (a push-to-start token can arrive before the device token writes the environment key), so its existence is defensible — but its implementation as a verbatim duplicate rather than a shared derivation is exactly the defect, and it masks future divergence silently. Both derivations agree today (same target, same DEBUG flag), so nothing is wrong now; one plausible single-file edit produces silent Live Activity push loss. Medium as filed.

### DUPC-5 — Enrolment capture-quality default defined twice

Severity: medium (sustained medium). Dimension: duplicated constants. Location: `ios/MyClick/Review/AppSettings.swift:70`.

The duplicate paths:

- `ios/MyClick/Enrolment/EnrolmentModel.swift:247` (static let defaultCaptureThreshold: Double = 0.5 — seeds the live gate at :539 'private var liveCaptureThreshold: Double = EnrolmentModel.defaultCaptureThreshold')
- `ios/MyClick/Review/AppSettings.swift:70` (static let captureThresholdDefault: Double = 0.5 — first-run seed at :702 and the Settings reset button at SettingsView.swift:502); synced onto the model only via EnrolmentView.swift:229/250

Why they can disagree: two independent 0.5 literals for the same biometric-quality gate, with AppSettings' own comment (:67-69) admitting "Mirrors the EnrolmentModel default". The model runs on ITS constant from construction until EnrolmentView's onAppear/onChange pushes the settings value; the Settings reset button and first-run seed use the OTHER constant. The comment is the only synchroniser, and the value is explicitly a tuning candidate ("0.5 is the working starting point").

Failure scenario: device tuning lowers EnrolmentModel.defaultCaptureThreshold to 0.4 (the documented plan for this constant). Fresh installs still seed UserDefaults from AppSettings' stale 0.5, and the dev reset button restores 0.5 — so the enrolment harvest gates at a different bar than the model's calibrated default. The divergence is silent: both paths look like "the default".

Evidence: `AppSettings.swift:67-70` mirror comment plus the literal; `EnrolmentModel.swift:247` the second literal; `EnrolmentView.swift:229` `model.setCaptureThreshold(settings.captureThreshold)` is the only bridge.

Verification: both verifiers confirmed the two constants live, comment-synchronised only, with tests pinning each side to its own literal but never to each other. Verification strengthened the scenario: because EnrolmentView always pushes the settings value at onAppear before capture can be armed, tuning the model constant would silently never take effect in the shipped app — every real run gates at the stale AppSettings-seeded value. One overclaim trimmed: the "frames judged at a third value before first sync" window is practically unreachable. The verifiers also noted the repo's own corrected single-constant pattern (AF73/AF84) is applied to the neighbouring slider one line above the offending reset, and flagged in passing a third independent copy of the same gate value at `RosterStore.swift:344` (correctionQualityGate = 0.5). Medium: no wrong behaviour today, one planned change to bite.

### DUPC-6 — Stream poke payload keys parsed by three independent literal sets

Severity: medium (sustained medium). Dimension: duplicated constants. Location: `ios/NotificationServiceExtension/NotificationService.swift:211`. Overlaps CFG6, which reports the same artifact from the config dimension with the margin divergences; both were sustained separately and cross-reference each other.

The duplicate paths:

- `ios/NotificationServiceExtension/NotificationService.swift:211-215` (NSE target: Poke.init parses "click_id"/"blob_id"/"signed_url"/"wrapped_blob_key"/"gkv_id", all required)
- `ios/MyClick/Notifications/StreamPokePrefetcher.swift:179-183` (app target: identical strict five-key parse, literals re-typed)
- `ios/MyClick/Notifications/StreamDeepLink.swift:46-51` (app target: a third, looser parse — blob_id OR gkv_id — of the same payload)

Why they can disagree: one server wire message (the APNs stream poke) has three hand-rolled parsers with independently duplicated key literals and no shared constants, despite NotificationCryptoKit existing precisely as the app/NSE shared module. Each parser also encodes its own required-key set, so an evolution of the payload must be applied three times to stay coherent. The NSE's designed degrade-to-generic path means a drifted parser fails silently rather than loudly.

Failure scenario: the edge function renames or restructures a key (e.g. wrapped_blob_key becomes wrapped_key during a crypto revision) and the app-side parsers are updated where the failure is noticed. The NSE's Poke.init, in a separate target that a grep-driven fix easily misses, keeps the old literal: every rich notification degrades to the generic "New photos" (no Click name, no thumbnail) — the exact behaviour a healthy no-cache launch also shows, so the regression reads as normal and ships.

Evidence: `NotificationService.swift:211-215` and `StreamPokePrefetcher.swift:179-183` are line-for-line duplicate guard blocks over the same five literals; `StreamDeepLink.swift:46` requires only blob_id OR gkv_id. No shared key definitions exist in NotificationCryptoKit or ios/Shared.

Verification: both verifiers confirmed all three parsers live and independent, with NotificationCryptoKit imported by BOTH targets (so target boundaries do not force the duplication) yet containing no payload key constants; tests pin only the app-side parsers, so the cross-target duplicate is also the untested one. The rename scenario is concretely plausible: the emitter already performs a rename translation at the wire boundary (wrapped_blob_key_b64 → wrapped_blob_key) and the server re-types the literal set twice itself. Mitigating nuance: StreamDeepLink's looser rule is deliberate — the Live Activity payload genuinely omits signed_url — so the third parser's laxness is design, not drift; the two strict parsers remain byte-identical unshared duplicates across two targets. All parsers fail closed, so drift produces silent, release-invisible degradation rather than a leak: medium.

### DUPC-7 — The match-threshold resolver triplicated across three files

Severity: found low, **verified medium**. Dimension: duplicated constants. Location: `ios/MyClick/RingNavShell.swift:664`.

The duplicate paths:

- `ios/MyClick/Viewfinder/ViewfinderModel.swift:958-964` (currentThreshold(): #if MYCLICK_DEVELOPER → stored override, else RecognitionConfig.default.matchThreshold)
- `ios/MyClick/Viewfinder/ViewfinderView.swift:658-664` (rosterMatchThreshold: same #if body re-typed)
- `ios/MyClick/RingNavShell.swift:664-670` (ringRosterMatchThreshold: third copy, comment admits 'mirroring ViewfinderView's ... rosterMatchThreshold')

Why they can disagree: three production sites each independently re-derive "the operating threshold right now" with an identical #if MYCLICK_DEVELOPER branch. The AF87 defect class was exactly one resolver drifting from the others; today the leaf values are shared, but the RESOLUTION RULE itself is copy-pasted, so any change to override semantics (a new gate, premises-scoped thresholds, dropping the flag) must be made three times.

Failure scenario: a future change adds a clamp or a second condition to the developer override in ViewfinderModel.currentThreshold() only. The camera obscures at the new rule while the enrolment-side roster (via ViewfinderView) and the Clicks-hub roster (via RingNavShell) match at the old one — a person who verifies as recognised in the roster UI is obscured by the camera, the user-facing symptom of AF87 reborn one level up.

Evidence: all three sites carry the same `#if MYCLICK_DEVELOPER / effectiveMatchThreshold / #else / RecognitionConfig.default.matchThreshold / #endif` body; `RingNavShell.swift:661` admits the mirroring and flags the untested #else path.

Verification: both verifiers confirmed the triplication and that all three copies provably agree today (value-level synchronisers exist: tests pin the leaves to Matcher.defaultThreshold, and both build configs define MYCLICK_DEVELOPER). The severity correction rests on what the finder missed: the three copies do NOT share a leaf accessor — the camera path reads the static UserDefaults reader while both roster sites read the instance property — so the natural central place to add future override semantics does not propagate to the camera resolver at all; the "a central fix would cover everyone" defence that would justify low does not hold. No test synchronises the resolution rule (the only parity test spans video↔still through currentThreshold() alone), the domain is under active churn, and the AF87 shape fired in this repo this same week. Not high: no disagreement is reachable today, and the most plausible drift leaves the camera fail-closed (UX mismatch, not privacy loss).

### DP3 — Fresh roster store constructions run the destructive reconciliation mid-session

Severity: medium (sustained medium). Dimension: dual iOS data paths. Location: `ios/MyClick/Backend/EnrolmentBackendWriter.swift:668`.

The duplicate paths:

- `ios/MyClick/MyClickApp.swift:214-226` — the intended single path: one RosterAuthority.production() at app init, whose RosterStore runs the launch reconciliation exactly once, single-threaded, before surfaces exist; recognition and every surface are handed authority.store
- `ios/MyClick/Backend/EnrolmentBackendWriter.swift:667-672`, `ios/MyClick/Backend/BackendRosterProvider.swift:247-254`, `ios/MyClick/Clicks/PeopleExposureModel.swift:71-76` — default closures that construct a FRESH RosterStore.production() per name lookup, at arbitrary mid-session moments (background name backfill 'off launch', every ServerBackedNameSource construction, Clicks exposure loads)
- `ios/MyClick/Store/RosterStore.swift:57-59,158` + `ios/MyClick/Store/CaptureSidecarStore.swift:131-141,238-279` — every such construction wires a SECOND CaptureSidecarStore instance (own NSLock, same on-disk journal + blobs) and runs `sidecars?.reconcile(liveCaptureIDs:)`, which crypto-shreds any journalled sidecar absent from that instant's roster.json snapshot

Why they can disagree: the reconcile is designed as a launch-time, single-threaded sweep ("§4.8 LAUNCH RECONCILIATION"); its safety depends on no sidecar write being in flight. The fresh-construction sites re-run it at arbitrary times against a private snapshot of roster.json while the shared store and the enrolment flow keep writing. Nothing synchronises the two: the fresh store's queue and lock are different objects from the shared instances', and enrolment persists the sidecar BEFORE the capture reaches roster.json — exactly the transient orphan state a concurrent reconcile treats as shreddable. RosterAuthority's header acknowledges the unmigrated read sites, but only as a staleness concern; the destructive-reconcile hazard is documented nowhere.

Failure scenario: a fresh store's init reconcile loads roster.json in the window after EnrolmentModel sealed a new capture's sidecar but before the roster save that includes that capture id, sees the sidecar as an orphan, and crypto-shreds it — the enrolment's audit crop is silently destroyed while the capture itself commits fine (the gallery shows the dashed "missing sidecar" placeholder). Separately, under the MYCLICK_DEVELOPER account switcher, a fresh production() store reconciles the shared device-wide sidecar journal against a bare roster.json — the precise hazard usePerAccountFile explicitly refuses to reconcile for.

Evidence: `RosterStore.swift:158` runs `sidecars?.reconcile(liveCaptureIDs:)` in EVERY init with sidecars wired, and production() always wires them; `CaptureSidecarStore.reconcile` (238-279) crypto-shreds orphans; `EnrolmentModel.swift:1996` seals the sidecar before the roster save lands; `RosterStore.swift:185-189` documents the multi-account variant as a known hazard.

Verification: both verifiers confirmed every anchor and that the orphan window is minutes wide, not instants — the sidecar journal is saved at each slot commit while the roster record lands only at leave/completion/Next — and that the model's own doc states in-session orphans are "caught by the §4.8 LAUNCH reconciliation", i.e. the design's safety explicitly assumes reconciliation is launch-only, which the scattered constructions break. They corrected the likeliest trigger: not the sign-in rehydrate (latched early, once per account) but RosterListView's own reload()/exposure load — ServerBackedNameSource eagerly snapshots via a fresh store on every My Family appearance. The account-switcher leg is deterministic but compiled out of Release (ADR-0047), so dev-rig-only. The repo has been bitten by this exact default-closure-fresh-store shape before (the fixed "THE FIX" comment in MyClickApp and RosterCloudBackfill). Medium: needs a timing collision, and the destroyed artefact is the audit/re-embedding crop sidecar — recognition and the photo are unaffected, the failure is visible, destruction is fail-closed (destroyed, never leaked), and server-mirror recovery may exist per ADR-0007.

### DP4 — Hub snapshot atomic write-throughs vs the sync load-await-save span

Severity: medium (sustained medium). Dimension: dual iOS data paths. Location: `ios/MyClick/Clicks/ClicksHubSyncCoordinator.swift:232`.

The duplicate paths:

- `ios/MyClick/Store/ClicksHubSnapshotStore.swift:87-88` — updateIfPresent mutates under the store queue ('a concurrent save/load can never interleave mid-mutation'); used by RosterAuthority.rehydrateFromServerIfNeeded (RosterAuthority.swift:491-493, personNames write-through) and DistributeConsentSnapshot.recordSuccessfulRead (DistributeConsentSnapshot.swift:43-49)
- `ios/MyClick/Clicks/ClicksHubSyncCoordinator.swift:232-243 → 147` (and the fast path 134-136) — fetchBundle loads `existing`, then AWAITS refreshedConsentEntries (network, per-Click), then save()s a snapshot whose personNames/distributeConsent were copied from the pre-await `existing`

Why they can disagree: the store queue makes each individual load/save/updateIfPresent atomic, but the sync coordinator rebuilds the whole snapshot from a stale read across an async network span and then whole-file save()s it. Any updateIfPresent that lands during that span — the roster heal's personNames write-through, or a Light Table consent write-through — is silently overwritten by the sync's save, because save() carries the field values read before the await. Same clobber shape as the known board update-row gotcha, here on the encrypted hub snapshot.

Failure scenario: a sync's load→await→save span overlaps the rehydrate's personNames write-through; the sync then saves the pre-await (empty) copy, erasing the heal, and the rehydrate's per-account latch means it never re-writes them this session. On the next cold OFFLINE launch, hydrateCloudPersonsFromSnapshot finds empty personNames and returns: people enrolled from the other parent's device vanish from the published roster and cannot be confirmed offline — the exact regression the 2026-07-08 offline-hardening write-through exists to prevent. The same span can drop a concurrently-recorded distribute-consent entry, aging a Click toward the 24h fail-closed obscure sooner than it should.

Evidence: `ClicksHubSyncCoordinator.swift:232-233` (load, then await) with line 242 `personNames: existing?.personNames ?? [:]` and the save at 147; the store's atomicity guarantee is per call only; `RosterAuthority.swift` write-through at 491-493 and the in-session latch.

Verification: both verifiers confirmed the two write disciplines are real and unsynchronised across the async span — isSyncing serialises only sync-vs-sync, the store queue only single ops, and the carry-forward of personNames is documented as load-bearing, not the race as deliberate. They **corrected the trigger**: performReconnect is strictly sequential (the rehydrate completes before the sync starts), and on a truly fresh install updateIfPresent no-ops — so the finder's exact scenario cannot fire. But live concurrent pairs exist at the same level: accountID is published early in refreshAndProvision, so the scenePhase-active handler's sync fires mid-provision on cold launch and races the still-running rehydrate write-through (from session 2 onward); the gate dismisses before the rehydrate, so a user hub refresh can overlap it; and the Light Table consent write-through can land inside any sync span whose per-Click fetch failed. Consequence: seconds-wide window recurring every cold launch; user-visible harm when a raced online launch is followed by an offline one; consent variant fails safe (over-obscure); self-heals on the next un-raced online launch. Medium.

### DUP-1 — opt_in_person cleartext-PII guard reverted by a stale-base rebuild

Severity: medium (sustained medium). Dimension: DB definition paths. Location: `supabase/schema/functions/opt_in_person.sql:66`.

The duplicate paths:

- `supabase/schema/functions/opt_in_person.sql:66` (canonical body, resolved from 0053) — inserts the caller-supplied consent_ref into optin.consent_ref cleartext with NO validation: `values (p_person_id, p_click_id, 'approved', p_consent_ref)`
- `supabase/migrations/0025_pii_age_band_ciphertext.sql:287` — the surviving contract for the same function: `raise exception 'opt_in_person: consent_ref is not yet supported (it would store free-text PII in the clear; encrypted-consent-record slice pending). Pass NULL.'`
- `ios/MyClick/Clicks/OptInChildModel.swift:308` + `ClickRecognisedPeopleSection.swift:933` — the live client passes a non-null value `inline-consent-v1:<ISO8601 timestamp>` into the opt_in_person RPC
- `supabase/tests/0042_consent_gating.test.sql:64` — the repo test still comments `consent_ref MUST be NULL (migration 0025 rejects free-text consent PII)` and only ever exercises the null path

Why they can disagree: migration 0025 closed the cleartext-PII door with a fail-loud guard rejecting any non-null p_consent_ref. Migration 0053 (immediate opt-in) then rewrote opt_in_person by CREATE OR REPLACE from the pre-0025 base (0007) — it kept 0007's unguarded insert and the 0025 guard silently vanished, exactly the stale-base rebuild trap that dropped join_click's receive_scope in 0063 (known/0088). The canonical file faithfully carries the 0053 body, so the deployed function has no guard. Nothing synchronises the three: 0025's guard lives only in an inert historical migration, the test only checks the null path so it stays green, and the iOS client was independently wired to send a non-null marker. optin.consent_ref is a plaintext `text` column.

Failure scenario: a guardian taps the inline Recognise consent flip; the app calls opt_in_person with a non-null consentRef and the deployed function accepts it, writing it verbatim into a cleartext server column — directly violating 0025's stated invariant that the migration and test still assert. Today's value is identity-free so no PII leaks yet, but the server-side stop that made cleartext PII structurally impossible is gone: one plausible change — enriching the marker with a name or note, or a school-import opt-in flow passing a real consent reference — lands free-text PII in a plaintext server column with nothing to reject it and no test to catch it.

Evidence: the canonical body goes straight from the rejected-state check to the insert with no consent_ref validation, and its on-conflict `coalesce(excluded.consent_ref, ...)` even retains a stored marker across later null calls; 0053's header discusses only the pending-to-approved change and never mentions consent_ref; the sibling writer enrol_person.sql:166 hardcodes null, so only this path is unguarded.

Verification: both verifiers confirmed every path live and the stale-base mechanism byte-for-byte (0053's insert shape is identical to 0007's pre-0025 body); only 0007/0025/0053 ever define the function, so no later migration restores the guard, and both apply paths (migration replay and ADR-0050 canonical files) yield the guard-less body. The dead invariant is still asserted by docs/data-model.md in three places as well as the test and 0025 itself, and no ADR or commit message mentions the removal — undocumented, not blessed. Notably, the shipped inline-consent feature works only because the guard is gone, which itself proves the deployed function accepts non-null. Medium: today's stored value is identity-free and no server-side reader exposes it, so nothing leaks now; the defect is a spec-and-test-asserted PII stop that no longer exists on a schools-bound consent path.

### DUP-2 — Two subscription upserts with opposite ownership semantics

Severity: found low, **verified medium**. Dimension: DB definition paths. Location: `supabase/schema/functions/sync_stream_subscription.sql:52`.

The duplicate paths:

- `supabase/schema/functions/sync_stream_subscription.sql:49-56` — upserts public.subscription `on conflict (provider, external_ref) do update set owner_id = excluded.owner_id, tier = ..., renews_at = ..., trial_ends_at = ...` — it REASSIGNS owner_id to the caller and never writes paid_seat_count
- `supabase/schema/functions/sync_subscription.sql:66-78` — upserts the same table on the same key `on conflict (provider, external_ref) do update set paid_seat_count = ..., tier = ..., renews_at = ..., trial_ends_at = ...` — it does NOT touch owner_id, then line 77 raises 'subscription % is not owned by caller' if the existing row belongs to someone else

Why they can disagree: two RPCs write the same subscription row keyed by the same unique (provider, external_ref) with opposite ownership semantics. sync_subscription treats an existing row's owner_id as immutable and fails loud when the caller is not the owner; sync_stream_subscription unconditionally overwrites owner_id with the caller's id on conflict — it will silently take ownership of a colliding row. They also write disjoint column sets, so each leaves the other's fields stale. They were authored in separate slices (0010 vs 0047) for two different StoreKit product families; only the expectation that the families mint different external_ref values keeps them apart.

Failure scenario: if a photographer-seat subscription and a parent stream-receive subscription ever share a (provider, external_ref) — e.g. the same StoreKit original-transaction-id reused as the ref across the two products — account B's sync_stream_subscription reassigns the row account A owns and funds seats from, links B's stream_entitlement, and leaves paid_seat_count stale; A's next sync_subscription then fails its owner check on a row A used to own.

Evidence: sync_stream_subscription.sql:52 `set owner_id = excluded.owner_id` inside the on-conflict update; sync_subscription.sql:70-78 updates without touching owner_id then raises — its own comment (:76, "Guard against cross-account ref reuse") names the exact hazard the sibling function defeats.

Verification: both verifiers confirmed the opposed semantics and that no key-space separation exists (the shared subscription_provider enum means both StoreKit families would pass apple_iap), no trigger or RLS backstop guards owner_id (SECURITY DEFINER bypasses RLS), and no ADR blesses the divergence — data-model.md mandates the table reuse but is silent on ownership-on-conflict. The severity correction rests on reachability: both RPCs are granted EXECUTE to authenticated, so the takeover path is directly callable via PostgREST today by any authenticated account with an arbitrary external_ref; only victim rows are missing (no production caller wires either Swift wrapper yet), and those appear the moment the planned StoreKit reconcile wiring lands. The finder's low rested on treating the unwired iOS client as the reachability gate, which contradicts the repo's own RPC-is-the-boundary architecture. A divergence that defeats an explicit cross-account billing guard at the trust boundary, one already-planned change from biting: medium.

### UI2S-3 — Obscure style read at the shutter for stills but at render time for video

Severity: medium (sustained medium). Dimension: two-surface UI mutations. Location: `ios/MyClick/Camera/VideoRenderWorker.swift:371`.

The duplicate paths:

- `ios/MyClick/Viewfinder/ViewfinderModel.swift:2071-2087` — stills: captureStyle = AppSettings.storedObscureStyle() read ONCE at the obscure pass and persisted as styleToken, with the explicit invariant 'so the render and the persisted styleToken can never disagree'
- `ios/MyClick/Camera/VideoRenderWorker.swift:371` — videos: 'let style = AppSettings.storedObscureStyle()' read at Pass-2 start, potentially long after the shutter (pending .rendering items are re-enqueued at relaunch, ViewfinderModel.swift:699-702, and failed renders offer a later Retry); EncryptedPocketStore.setVideoRender (Store/Pocket/EncryptedPocketStore.swift:576-594) then seals the render without recording any styleToken
- `ios/MyClick/Review/LightTable/LightTableSession.swift:1213` and `ios/MyClick/StreamingUI/Api/SupabaseStreamRelayApiClient.swift:331,439` — downstream consumers resolve a nil token to the CURRENT app default (styleOverrides[id] ?? stored default; styleToken.flatMap(...) ?? storedObscureStyle()), i.e. yet another read of the same dial at yet another time

Why they can disagree: the same dial (the stored default obscure style) is read at capture time for stills but at render time for videos, and the video record never captures which style was actually baked. Nothing synchronises the reads except the user not touching Settings between shutter and render. This is the same shape as the fixed AF87 divergence (VideoRenderWorker pinned a compile-time recognition threshold while stills used the live one) — the threshold was converged, the style dial was not.

Failure scenario: capture a video while the default style is A; the app is killed mid-render or the render fails and the user retries later, after switching the default to B. The re-enqueued render bakes B while stills from the same session are in A. Because setVideoRender stamped no styleToken, the Light Table's effectiveStyle, the provenance pill, and a later Stream publish re-obscure all resolve the video's style to whatever the dial says at THEIR moment — none of which need match the pixels actually baked.

Evidence: the stills path's read-once comment at ViewfinderModel.swift:2071-2073; VideoRenderWorker.swift:371's live read; setVideoRender writes no styleToken and appendRenderingVideo creates the item with `styleToken: nil`; the publish path falls back to `?? AppSettings.storedObscureStyle()`.

Verification: both verifiers confirmed all three path families and that the shutter-to-render window is unbounded (launch drain re-enqueues across restarts; failures are retryable), with no style travelling through the enqueue and no post-render stamping; the "legacy/nil tokens" comment covers pre-styleToken stills, not a decision for fresh videos. They added a finding the finder missed: ProvenanceStamp resolves a nil token to the legacy "gaussian" token, so every developed video and Live Photo today bakes a provenance stamp misreporting its style as "Blur (legacy)" regardless of any Settings change — and for Live Photos the still half's publish-time re-blur uses the dial value while the baked movie carries the Pass-2 value. Medium, not high: ObscureStyle is only the fill inside the obscure mask — mask, feather, and fail-closed machinery are style-independent — so no divergence here changes coverage, verdicts, crypto, or retention; the harms are cross-media style inconsistency, a silent whole-clip restyle on a correction re-render, and a wrong style field in a stamp documented as a marker, not court-proof.

### UI2S-4 — Two live copies of the server roster heal

Severity: found low, **verified medium**. Dimension: two-surface UI mutations. Location: `ios/MyClick/Roster/RosterListView.swift:499`.

The duplicate paths:

- `ios/MyClick/Roster/RosterListView.swift:499-535` — legacy display-only mergeServerPeople, re-run on every reload() (line 474), writing the view's own people/cloudOnlyIDs state
- `ios/MyClick/Store/RosterAuthority.swift:386-494` — rehydrateFromServerIfNeeded, documented as 'lifted VERBATIM' from the view copy, run once per sign-in (MyClickApp.swift:252); additionally PERSISTS rebuilt people (462-469) and PRUNES tombstones on the server's word (427-429)

Why they can disagree: the same server-roster merge exists twice, in two layers, with different extra duties (the authority persists and prunes; the view only displays) and different run cadences. They are only synchronised by hand: the tombstone resurrection guard had to be patched into BOTH independently — the view copy's comment explicitly calls itself "this LEGACY heal" that must respect the same tombstone the authority's rehydrate does. The next rule added to the heal — a filter, a guardianship gate, a name rule — can land in one copy only.

Failure scenario: a future change tightens the authority's rehydrate (e.g. excludes a class of server rows from display) but not the view's merge: My Family, which overwrites its own list from the legacy copy on every reload, shows rows the persisted heal excludes — the same one-copy-patched failure mode the tombstone bug already demonstrated on this exact pair.

Evidence: `RosterAuthority.swift:403` "// --- The #473 merge, lifted VERBATIM from RosterListView.mergeServerPeople ---"; `RosterListView.swift:515-518` the retrofitted tombstone guard comment; the authority copy alone prunes tombstones and persists.

Verification: both verifiers confirmed both copies live and independent — and, decisive for the severity correction, that two live display sources exist today: ClicksListView and ClickDetailView render the authority's published roster while My Family renders the view's independent merge, so the cadence difference (per-reload vs latched-per-sign-in) already produces a reachable cross-surface staleness split for a person enrolled from another device mid-session. The one-copy-patch failure mode has already fired on this exact pair (the tombstone retrofit), nothing structural synchronises the loop bodies (only the tombstone data store is shared), and the authority already carries guards the view lacks (hasUnreadableRoster). The first verifier kept low (convergent behaviour today, prominent cross-referencing comments, a planned migration); the second established the medium case — a latent divergence with a documented prior bite where one plausible change lands in one copy only — which stood as the final severity. Not high: the view copy never persists, so no privacy or data-loss path.

### CFG1 — Fastfile still models a single-target app

Severity: medium (sustained medium). Dimension: config/metadata duplication. Location: `ios/fastlane/Fastfile:159`.

The duplicate paths:

- `ios/fastlane/Fastfile:159` (build_only_dev xcargs 'PRODUCT_BUNDLE_IDENTIFIER=camera.myclick.ios.dev' — a command-line xcodebuild setting, which overrides EVERY target) and Fastfile:171 / Fastfile:100 (provisioningProfiles maps carry only the app id, no extension entries, both lanes)
- `ios/project.yml:394-404` (StreamLiveActivityExtension per-config ids camera.myclick.ios[.dev].StreamLiveActivity) and ios/project.yml:465-474 (NotificationServiceExtension camera.myclick.ios[.dev].NotificationService)
- `ios/project.yml:298-316` (the full Debug dev-flavour delta incl. ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon-Dev, which the Fastfile subset does not re-state)

Why they can disagree: the dev-flavour and target/bundle-id matrix is defined twice: project.yml declares it per-target per-config, and the Fastfile re-states it as a hand-maintained subset of xcargs plus a provisioningProfiles map. The Fastfile was written when MyClick was the only target, and the notifications work added two embedded extension targets without touching it. Command-line build settings sit above per-target settings, so the beta_dev override rewrites the extensions' bundle ids too.

Failure scenario: push a deploy-staging-* tag: xcodebuild archives app, NSE, and LA extension all as camera.myclick.ios.dev — three bundles, one CFBundleIdentifier — failing archive/export validation or App Store upload. The prod beta lane independently fails manual export because provisioningProfiles has no entry for the two extension ids. Even if export passed, the dev TestFlight app ships the un-badged prod icon while the Fastfile's own header claims a "DEV-badged icon".

Evidence: Fastfile:159-162 xcargs; Fastfile:171 single-entry profile map; project.yml:401 per-config extension id; project.yml:324-326 MyClick embeds both extension targets.

Verification: both verifiers confirmed the full chain end to end: both ship lanes are wired in `.github/workflows/ios-deploy.yml` (deploy-staging-* tags → beta_dev; main pushes touching ios/** → beta), command-line settings apply build-wide (the Fastfile itself depends on that semantics, and the repo has a commit fixing exactly such a clobber of swift-crypto's defines), the extensions landed 2026-07-05 without any Fastfile update, and no lane code, NOTES entry, or ADR covers extension signing. One refinement: because appex ids must be the host id plus a suffix, App Store Connect hard-rejects the collision at validation, and the single-entry profile map incidentally covers three identical ids — so failure lands at upload validation rather than export for the dev lane. Both TestFlight ship lanes of this merge candidate are actually broken at this HEAD — but every failure mode is fail-loud at export or Apple validation, nothing ships with wrong identity, so medium, not high.

### CFG2 — Two URL-scheme selection rules in one router

Severity: medium (sustained medium). Dimension: config/metadata duplication. Location: `ios/MyClick/Notifications/StreamDeepLink.swift:26`.

The duplicate paths:

- `ios/MyClick/Support/AppURLScheme.swift:18-28` (reads CFBundleURLTypes; resolves myclickdev in the .dev flavour per ios/project.yml:309/316 URL_SCHEME) — used by InviteLinks.swift:55,113 and AuthService.swift:40
- `ios/MyClick/Notifications/StreamDeepLink.swift:26` and `ios/MyClick/Notifications/ApprovalDeepLink.swift:36` (guard url.scheme == "myclick" — hardcoded prod scheme)
- `ios/StreamLiveActivityExtension/StreamLiveActivityWidget.swift:45` (mints URL(string: "myclick://stream?...") — hardcoded) and `supabase/functions/_shared/app-notifications-core.mjs:20,86` (server mints myclick:// deep_link strings for BOTH flavours)

Why they can disagree: two subsystems in the same MyClickApp.onOpenURL chain answer "what is our scheme?" differently: invites/auth ask the running bundle (flavour-isolated by design — project.yml says dev and prod MUST NOT share a scheme), while approvals/stream/LA pin the prod literal. Today it holds only because every minter of approval/stream URLs ALSO hardcodes the prod scheme and those URLs never traverse the OS scheme registry (APNs userInfo and LA widgetURL are delivered in-process). The moment any minter adopts the documented Bundle.appURLScheme pattern, the parsers reject them.

Failure scenario: a .dev build receives a myclickdev:// approval or stream URL (e.g. after someone "fixes" the LA widget or server to use the flavour scheme, exactly as InviteLinks already does): both parsers return nil and onOpenURL falls through to Backend.auth.handle(url:), which tries to exchange an approvals route as a magic-link callback and logs an auth error — the tap silently lands nowhere. InviteLinksTests meanwhile assert other-scheme rejection for invites, cementing two contradictory scheme contracts in one router.

Evidence: StreamDeepLink.swift:26's hardcoded guard; AppURLScheme.swift:8-13's own doc: "a hardcoded myclick would make the .dev build mint links that open the production app — exactly the flavour collision we set out to fix"; the widget and server literals.

Verification: both verifiers confirmed five independent scheme literals with no shared constant, no codegen, and no ADR, all in one dispatch chain, with the AppURLScheme doc and project.yml condemning exactly the hardcoded pattern the parsers use. Two of the three drift vectors are accidentally cushioned — the appex bundle lacks CFBundleURLTypes so its appURLScheme would fall back to "myclick", and the APNs parse(userInfo:) overloads fall back to raw payload fields — but one uncushioned, highly plausible change remains: flavour-aware-ifying the parsers, the precise cleanup AppURLScheme's own doc advocates, after which the LA tile tap (URL-only, no field fallback) fails both parsers in the .dev build and falls silently into the auth handler — a silent fallback in a fail-loud codebase, in the daily QA flavour. Medium: nothing wrong today, one plausible change to bite.

### CFG3 — Two independent ECIES implementations cross-used in one round trip

Severity: medium (sustained medium). Dimension: config/metadata duplication. Location: `ios/NotificationCryptoKit/Sources/NotificationCryptoKit/KeyWrap.swift:15`.

The duplicate paths:

- `ios/MyClick/Crypto/KeyWrap.swift:43-44` (hkdfSalt "camera.myclick.identity-key-wrap.v1", hkdfInfo "ContentKeyWrap/GroupKeyWrap under identity key") — the post-#522/#548 single-implementation refactor with #610 zeroization
- `ios/NotificationCryptoKit/Sources/NotificationCryptoKit/KeyWrap.swift:15-16` (same two strings re-declared) — the pre-refactor 'extension-safe twin', no zeroization
- `ios/MyClick/Notifications/NotifKeyCacheRefresher.swift:487` (unqualified KeyWrap.wrap — resolves to the MyClick module's KeyWrap) vs NotifKeyCacheRefresher.swift:537 and ios/NotificationServiceExtension/NotificationService.swift:75 (NotificationCryptoKit.KeyWrap.unwrap)

Why they can disagree: the wrap side of the notification group-key cache uses the app module's KeyWrap (Swift name resolution: a module-local type shadows the imported one), while the unwrap side — in the same file, and in the NSE — uses NotificationCryptoKit's copy. The wire format and HKDF domain-separation inputs exist twice with no shared source and no cross-implementation round-trip test; the app copy's own comment promises parameters "can never diverge between the two entry points" — a guarantee scoped to one file while the real second path lives in the package. The #610 heap-zeroization fix also landed only on the app copy.

Failure scenario: a future protocol tweak lands where the comment says the single place is (app KeyWrap.swift — e.g. new hkdfInfo, or the HPKE revision its own note anticipates): every wrapped group key written into the NotifCache becomes un-openable by NotificationCryptoKit.KeyWrap.unwrap in the NSE — Stream notifications silently degrade to the generic "New photos" fallback with no build-time or test signal. Meanwhile cleartext group-key bytes linger unzeroed on the NSE heap via the un-fixed twin.

Evidence: NCK KeyWrap.swift:6 "Extension-safe twin of the app's identity-key KeyWrap"; the unqualified wrap at NotifKeyCacheRefresher.swift:487 vs the qualified unwrap at :537; app KeyWrap.swift:58-62's false "can never diverge" comment.

Verification: both verifiers confirmed the cross-module round trip via target membership and shadowing (identical signatures make the shadowing invisible at the call site; the NSE target compiles only NCK's copy), that each module's tests round-trip only within themselves — both stay green after a one-sided divergence — and that ADR-0030 documents NCK as the extension-safe bridge with no byte-compat mechanism. The app copy's comments ("this is the single place to change") actively direct a future format change to the wrong single place, and the resulting failure is silent (try? → generic banner). Zeroization asymmetry confirmed: NCK's wrap and unwrap — the latter executed in the NSE on every enriched notification — leave key plaintext unscrubbed. Medium, not high: the twins are byte-identical today, the divergence failure mode is fail-closed (a generic notification shows less, not more), and the missing zeroization is defense-in-depth hardening rather than an exploitable leak on its own.

### CFG4 — Live Activity wire contract hand-mirrored in three places

Severity: medium (sustained medium). Dimension: config/metadata duplication. Location: `supabase/functions/_shared/app-notifications-core.mjs:169`.

The duplicate paths:

- `ios/Shared/StreamLiveActivityAttributes.swift:13-24` (ContentState fields photoCount/clickName/showThumbnail/recentBlobIDs; attributes clickID) and :27-33 (burstThreshold = 3, quietGapSeconds = 15*60 — 'Server and client share this default')
- `supabase/functions/_shared/app-notifications-core.mjs:166-183` (content-state keys, attributes, and the literal "attributes-type": "StreamLiveActivityAttributes") and :218-221 (LIVE_ACTIVITY_BURST_THRESHOLD = 3, LIVE_ACTIVITY_QUIET_GAP_SECONDS = 15*60 'matches iOS StreamLiveActivityConstants')
- `supabase/migrations/0090_restore_live_activity_token_burst_hygiene.sql:110-123` (resolve_live_activity_push_event p_quiet_gap_seconds integer default 900 — a third definition of the same gap, live only when a caller omits the param)

Why they can disagree: ActivityKit decodes the push's content-state with the Swift Codable and matches attributes-type by the Swift type's NAME; the server builds both by string literals in JS. Nothing ties them together but comments — no generated schema, no shared fixture test across the language boundary. The burst threshold additionally gates two different decisions on the two sides (server-side start/update routing vs client-side local-start refusal), and the quiet gap drives the server session window AND an independent client-side wind-down timer.

Failure scenario: rename StreamLiveActivityAttributes or add a non-optional ContentState field in Swift: push-to-start events are silently dropped by iOS (wrong attributes-type) or every LA update fails to decode — the tile never lights, no error anywhere. Or tune LIVE_ACTIVITY_BURST_THRESHOLD to 2 server-side only: LA pushes fire at 2 photos while the client still refuses to start locally below 3, so foreground and locked behaviour diverge for the same burst. Or change the JS quiet gap while the SQL default 900 stays: any future caller relying on the SQL default reopens the old window length.

Evidence: mjs:180 `aps["attributes-type"] = "StreamLiveActivityAttributes"`; mjs:169-174 content-state literals; the Swift constants' "Server and client share this default" comment; 0090:113 `p_quiet_gap_seconds integer default 900`.

Verification: both verifiers confirmed all three definitions live and that the only candidate synchroniser — the JS test suite — pins every value against literals in the test file itself (even the test named "matches iOS client default" checks only the JS constant), so a Swift-side rename, field addition, or constant change trips nothing in CI. The ActivityKit silent-drop behaviour is genuine, the threshold genuinely gates different decisions per side (plus a strict-equality re-start special case server-side), and the SQL default is currently dormant because the sole caller always passes the param. The change is explicitly invited — both sides call the threshold a "tunable dial, ADR-0029 §13 OPEN" — and the repo has a confirmed prior bite of the shape (AF87). Medium: all values agree today; one one-sided change bites silently.

### CFG5 — Provenance stamped with the rejected myclickapp.com namespace

Severity: medium (sustained medium). Dimension: config/metadata duplication. Location: `ios/MyClick/Provenance/ProvenanceNamespace.swift:8`.

The duplicate paths:

- `ios/MyClick/Provenance/ProvenanceNamespace.swift:8` (xmpURI "https://myclickapp.com/ns/provenance/1.0/") and :26 (quickTimeKey "com.myclickapp.provenance"), specified the same way in docs/adr/0014-unified-photo-provenance.md line 83/164 (origin/main)
- `ios/project.yml:262-264` (associated-domains webcredentials:/applinks:myclick.camera — 'the FOREVER RP id'), web/.well-known/apple-app-site-association, and CLAUDE.md Brand section ('myclick.camera — registered and live... myclickapp.com... is not [the primary], and that recommendation should not be reinstated')

Why they can disagree: the "which domain is ours" fact has two live answers: the entitlements/AASA/brand docs settled on myclick.camera, while the provenance containers (code AND ADR-0014) still carry the myclickapp.com identifier from the earlier draft that recommended it. The ADR was written before the domain ruling and the code faithfully matches the ADR. Unlike other literals, this one is baked into the metadata of every photo and movie myClick has ever developed, so each day of drift raises the cost of converging — a namespace change orphans already-stamped photos or forces dual-namespace readers forever.

Failure scenario: the provenance stamp is a public, marketed artifact. A school's DPO or auditor inspects a developed photo's XMP, finds the namespace URI, and resolves https://myclickapp.com — a domain the project decided against and, per the brief, may not own; a squatter or unrelated business there inherits the trust surface of every shipped photo's provenance claim. Meanwhile the attorney-led naming track can still rename the product, and the longer the wrong-domain URI ships, the larger the already-stamped corpus that can never be migrated.

Evidence: ProvenanceNamespace.swift:8 and :26; ADR-0014:83 specifying the same URI; project.yml:246 "webcredentials:myclick.camera ... the FOREVER RP id"; the CLAUDE.md domain ruling.

Verification: both verifiers confirmed both paths live — the namespace is wired into the real publish seam for stills and movies — and reconstructed the timeline: the ADR was accepted 2026-06-23 under the draft that named myclickapp.com the recommended primary; the CLAUDE.md domain fix landed 2026-07-21 without touching ADR-0014, ADR-0040, or the code. The opaque-URI defence fails against the repo's own conventions: the bundle prefix camera.myclick is reverse-DNS of the real domain while the QuickTime key uses com.myclickapp — two contradictory reverse-DNS identities in one app — and ProvenanceReader looks movies up BY the reverse-DNS key, so a later rename orphans every shipped movie's stamp or forces dual-key readers forever. The project apparently never registered myclickapp.com, leaving the trust surface claimable. Medium: no functional breakage today (writer and reader share the constant, and the stamp stays identity-free regardless of the domain string), but the divergence compounds daily — the ADR designates this namespace the "no-migration home" for a future signature, and photos are already in the field.

### CFG8 — APNs environment decided by three unlinked knobs

Severity: found low, **verified medium**. Dimension: config/metadata duplication. Location: `ios/MyClick/Notifications/AppNotificationRegistrar.swift:80`.

The duplicate paths:

- `ios/project.yml:300` (Debug APS_ENVIRONMENT: development) and :312 (Release: production) — resolved into the aps-environment entitlement (project.yml:261) that actually determines which APNs environment issued the device token
- `ios/MyClick/Notifications/AppNotificationRegistrar.swift:80-86` (environment: #if DEBUG → .sandbox else .production — re-derives the same fact at compile time and uploads it to push_tokens)
- `ios/MyClick/Notifications/LiveActivityTokenRegistrar.swift:72-76` (a second, independent #if DEBUG copy of the same guess); consumed by supabase/functions/_shared/app-notifications-core.mjs:44-48 apnsHost(delivery.environment) to pick api.push.apple.com vs sandbox

Why they can disagree: the server routes every push to the APNs host named by the environment string the app self-reported, but the app derives that string from the DEBUG compile flag, not from the entitlement that actually governs the token. Today they align only by convention (Debug config ⇒ DEBUG define AND development entitlement). The repo already demonstrates how the pairing splits: the beta_dev lane grafts extra compilation conditions onto a Release build via xcargs for exactly this kind of flavour split.

Failure scenario: a build variant pairs the DEBUG define with a production-entitled profile (or vice versa): the device token is minted by one APNs environment while push_tokens records the other; send-stream-notifications posts to the wrong host, gets 400 BadDeviceToken, and the server purges the routing row — the device is silently unsubscribed from Stream pokes and Live Activities, with nothing user-visible except notifications that never arrive.

Evidence: the two #if DEBUG blocks; project.yml:261 `aps-environment: $(APS_ENVIRONMENT)`; mjs:44-47 host selection by the self-reported string; mjs:329 the BadDeviceToken purge.

Verification: both verifiers confirmed the full chain live, that no runtime read of the entitlement or embedded.mobileprovision exists anywhere in the Swift tree, that no shared constant links APS_ENVIRONMENT to the DEBUG condition, and that no test pins the pairing — alignment is purely conventional. They corrected one framing: the two Swift copies are partially synchronised with each other (the LA registrar reads the UserDefaults value the app registrar wrote; same target, same conditions), so the real unguarded axis is entitlement vs compile flag — the finding's central claim. The severity was corrected low → medium by the second verifier on two grounds the first under-weighted: the failure does not self-heal (every re-registration re-uploads the deterministic wrong string; every send re-purges — the flavour's push is permanently, silently dead), and a transient real mismatch window exists today on Carl's own workflow, because Debug and the beta_dev TestFlight build share the .dev bundle id and the UserDefaults environment stamp survives the swap. Apple's signing chain blocks one desync direction loudly but never the DEBUG↔APS_ENVIRONMENT pairing itself. Consequence class is missed notifications, not privacy or crypto.

### SB4 — Two byte-plane signers for the same storage path across the R2 cutover

Severity: medium (sustained medium). Dimension: server-boundary dual access. Location: `supabase/functions/send-stream-notifications/index.ts:431`.

The duplicate paths:

- `supabase/functions/send-stream-notifications/index.ts:35-36 and :429-435` — `svc.storage.from("stream-blobs").createSignedUrl(storagePath, 300)`, service-role, no per-dispatch gate re-check
- `supabase/functions/stream-blob-url/index.ts:53-75` — the SAME storage_path is presigned against Cloudflare R2 (`presignR2`, 60s TTL), behind the caller-identity gating RPC (ADR-0041)
- `supabase/migrations/0075_shred_reroute_to_r2.sql:6-12` — the cutover runbook set is 'the v8 stream-blob-url deploy + the stream-blob-shred deploy + the STREAM_SHRED_SECRET'; the notifications dispatcher is not in the list

Why they can disagree: ADR-0041 moved "the signed-URL fetch" to R2 but only the fetch/reblur/upload plane was migrated; the poke dispatcher is a forgotten second signer against the old Supabase bucket. Today they agree only because 0075 is deliberately held and staging bytes still live in the Supabase bucket. The cutover that this very merge candidate stages breaks the agreement, and neither the ADR nor the 0075 runbook names send-stream-notifications.

Failure scenario: cutover day: uploads PUT directly to R2; the Supabase stream-blobs bucket receives no new objects. Every poke for a new blob hits mintSignedUrl → createSignedUrl against a nonexistent Supabase object → null → marked pending, retried, then failed. All Stream push thumbnails, prefetch, and Live-Activity-driven silent pokes go dark fleet-wide with only dispatcher summary counters as evidence. Until cutover, the divergence also means poke URLs (300s TTL, minted with no gate at dispatch time) are a laxer parallel access route than the gated 60s R2 URLs.

Evidence: the dispatcher's bucket constant and createSignedUrl call; stream-blob-url v8's header ("the object store is Cloudflare R2, not Supabase Storage"); 0075:9-11 listing the cutover-deploy set without the dispatcher.

Verification: both verifiers confirmed the dispatcher is the only createSignedUrl left in the edge functions, with zero R2 awareness, and that the claim RPC returns storage_path verbatim — one column, two signers, two stores. The synchronising artifacts genuinely omit the dispatcher (ADR-0041 names "the blob upload, the signed-URL fetch, and the lifecycle"; the 0075 runbook lists three deploys), and the retry-then-fail mechanics match the delivery table's attempt cap, so the post-cutover failure is fleet-wide and quiet. Severity stays medium: the break is not reachable today (0075 held; bytes still in the Supabase bucket), and the pre-cutover 300s-ungated-vs-60s-gated asymmetry is not a privacy hole under the project's own accepted model — the payload is E2EE ciphertext, and mint-time auth with TTL-bounded freshness is explicitly accepted in ADR-0041 §2.2. Textbook medium: a latent divergence where exactly one planned change — the cutover this merge itself stages — bites.

### SB5 — publish_stream_blob never checks streaming_enabled

Severity: medium (sustained medium). Dimension: server-boundary dual access. Location: `supabase/schema/functions/publish_stream_blob.sql:41`.

The duplicate paths:

- `supabase/migrations/0051_authorize_stream_upload.sql:60-68` — upload authorization requires `click.streaming_enabled`, self-described as publish's gate-1 sibling 'additionally' requiring it
- `supabase/schema/functions/publish_stream_blob.sql:41-53` (latest body, = migration 0077) — publish gates only active membership + can_capture + group-key currency; no streaming_enabled read; EXECUTE granted to authenticated

Why they can disagree: one publish flow, two RPC gates that are documented as a matched pair but enforce different predicates. Only client call-ordering (upload-URL first, then publish) synchronises them; the publish RPC is directly callable and accepts any client-supplied p_storage_path, so the metadata/notification plane has no streaming_enabled enforcement at all.

Failure scenario: admin disables streaming on a Click. A member with can_capture calls publish_stream_blob directly (or an app retry drains a stale queued publish, or reuses an upload URL minted seconds before the toggle): the blob row lands state='live', notifications poke every eligible member, and list_stream serves it — Stream distribution occurring in a Click whose admin turned streaming off. The admin-facing control governs only the upload-URL half.

Evidence: 0051:17-22 the "boolean sibling" declaration; 0051:62-68 the streaming_enabled check; the publish body contains no occurrence of streaming_enabled (grep verified) and enqueues notifications at :119.

Verification: both verifiers confirmed both paths and — decisive — that the entire downstream plane is blind to the dial: _stream_blob_deliverable_to, list_stream, and the notification eligibility helpers never read streaming_enabled (repo-wide grep), so nothing downstream catches a landed blob. The honest-client path is real, not just the direct-RPC path: the publish_batch_id retry machinery lets a queued publish drain after the admin flips the toggle, and the R2 pre-signed PUT TTL gives the URL-reuse race. A direct caller can also land live rows in a never-enabled Click (streaming_enabled defaults false) or even a family Click, which set_streaming_enabled itself rejects as a category error. Medium, not high: no crypto or key-material exposure and no leak beyond active members who already hold the group key — real ciphertext can only reach storage while the dial was on, and consent revocation is handled by the epoch/withdrawal machinery, not this dial. A genuine authorization gap at the repo's declared RPC security boundary, with bounded blast radius.

### SB6 — Poke decrypt surfaces still speak legacy BlobCrypto

Severity: medium (sustained medium). Dimension: server-boundary dual access. Location: `ios/NotificationServiceExtension/NotificationService.swift:155`.

The duplicate paths:

- `ios/NotificationServiceExtension/NotificationService.swift:155-156` and `ios/MyClick/Notifications/StreamPokePrefetcher.swift:101-102` — `BlobCrypto.unwrap` + `BlobCrypto.open` only; no envelope branch, and the poke payload carries no face-regions sidecar
- `ios/MyClick/StreamingUI/Api/SupabaseStreamRelayApiClient.swift:708-713` — the deliver path branches on `StreamEnvelopeCrypto.looksLikeEnvelope` and opens via `openPublication`, which REQUIRES the sidecar; :336/:380 'Fail loud — no silent BlobCrypto ... for new still/video publishes'
- `supabase/migrations/0073_deliver_stream_blob_sidecar.sql:1-9` — records that the sidecar is required to open every envelope blob and extended ONLY the deliver RPC; the 0065 outbox schema was never extended with face_regions

Why they can disagree: two client decrypt paths for the same published bytes. The primary path was upgraded to stream-envelope-v1 (sealing is now mandatory for new publishes) and the RPC was patched to carry the sidecar; the notification path still speaks the pre-envelope protocol and its server-side outbox cannot even transport the sidecar. Nothing ties the two format expectations together. This is the exact defect 0073 fixed on the deliver path, unfixed on the poke path.

Failure scenario: any still published by a current build is envelope-sealed. The poke arrives; the NSE calls BlobCrypto.open on envelope bytes → throws → banner ships without the photo; StreamPokePrefetcher fails the same way, so the poke prefetch cache never populates. Both fail silently (log-and-nil), a silent-fallback posture the house rules prohibit — the poke-thumbnail feature is dead for every new publish while old legacy blobs still work, masking the regression.

Evidence: the two BlobCrypto-only call sites; the deliver path's envelope branch and fail-loud comments; 0073's header ("the client's sidecar guard threw malformedTransport for EVERY envelope blob").

Verification: both verifiers confirmed the failure is mechanical, not speculative: the envelope transportWrap is a CBOR map that BlobCrypto.unwrap parses as an AES-GCM combined box — authentication fails deterministically — and the enqueue path copies the envelope-era storage_path and wrap into the outbox, so the poke serves envelope bytes to pre-envelope parsers on every new publish. NotificationCryptoKit contains zero envelope code; the outbox and claim RPC structurally cannot transport the sidecar the opener requires, so a client-only fix cannot close it. Not documented as deliberate: ADR-0038 enumerates its named bridges and the NSE is not among them; ADR-0030 §2.3 specifies the NSE decrypt "exactly as the in-app Stream does" — written pre-envelope, never amended. Medium, not high: AES-GCM is authenticated, so the wrong-path open can only fail closed — the banner still arrives with correct Click name and count, the deliver path shows the photo on open, and ADR-0038 gates Stream as pre-production — degraded enrichment and a dead prefetch feature, silently, rather than wrong or leaked content.

## Low findings

### DUPC-8 — The delete red defined independently in both design systems

Severity: low (sustained low). Dimension: duplicated constants. Location: `ios/MyClick/StreamingUI/DesignSystem/StreamingTheme.swift:34`.

The duplicate paths:

- `ios/MyClick/Theme.swift:26` (chinagraph = Color(red: 225/255, green: 29/255, blue: 42/255) // #E11D2A — the Light Table's delete red)
- `ios/MyClick/StreamingUI/DesignSystem/StreamingTheme.swift:34` (shred = Color(red: 225/255, green: 29/255, blue: 42/255) // #E11D2A — the Stream's delete red, alias alert at :41)

Why they can disagree: under the app's monochrome-plus-status-colour rule, red-means-delete is one of exactly two sanctioned status colours — and its value is typed twice, once per design system, with nothing but the matching hex comment linking them.

Failure scenario: a tune of the shred red in one theme (contrast pass, dark-glass adjustment) leaves the other behind: the laser shred on the Light Table and the destructive chips in the Stream then show two different "delete" reds, diluting the one status colour whose consistency is the point of the rule.

Evidence: the two identical Color literals with matching #E11D2A comments; StreamingTheme's comment even says it "Reuses the Light Table laser red (Theme.swift .chinagraph)" while not referencing the symbol.

Verification: both verifiers confirmed both constants live and consumed (LaserCurtain; PublishView and the alert alias), no shared constant, no test, no ADR. The duplication is unforced: StreamingUI compiles into the same app target, so `shred = Color.chinagraph` would compile — namespace separation does not require duplicating the value. One aggravating detail: the two files disagree about the colour's semantics (Theme.swift calls chinagraph descriptive of the laser object, not a verdict colour; StreamingTheme uses the same value explicitly as the destructive-status colour), which raises drift likelihood. Cosmetic worst case pins severity at low.

### CFG6 — Three hand-rolled poke parsers with already-divergent required fields

Severity: low (sustained low). Dimension: config/metadata duplication. Location: `ios/NotificationServiceExtension/NotificationService.swift:209`. Same artifact as [DUPC-6](#dupc-6--stream-poke-payload-keys-parsed-by-three-independent-literal-sets), found independently by the config dimension; this entry carries the margin-divergence detail.

The duplicate paths:

- `ios/NotificationServiceExtension/NotificationService.swift:209-225` (private struct Poke — requires click_id, blob_id, signed_url, wrapped_blob_key, gkv_id)
- `ios/MyClick/Notifications/StreamPokePrefetcher.swift:175-192` (StreamPokePayload — same five keys, but ALSO rejects anything ApprovalDeepLink can parse at line 176)
- `ios/MyClick/Notifications/StreamDeepLink.swift:37-54` (parse(userInfo:) — a third partial parser: deep_link-URL first, else click_id plus blob_id OR gkv_id, and it alone reads 'arrivals')

Why they can disagree: one wire schema (built in app-notifications-core.mjs buildStreamPokePayload) has three consumers that each re-declare the key names and required-field sets by hand, even though NotificationCryptoKit is linked by both the app and the NSE and could host one shared parser. They already disagree at the margins: the NSE accepts payloads the prefetcher rejects (approval-shaped guards), and StreamDeepLink accepts payloads the other two reject. Nothing but parallel editing keeps the five key strings aligned.

Failure scenario: a payload field is renamed or added on the server (e.g. wrapped_blob_key → wrapped_blob_key_b64 to match the RPC spelling): whichever Swift parser is updated first diverges from the other two — the NSE still enriches the banner while the app-side prefetcher silently stops staging bytes (or vice versa), invisible until a device-side notification test.

Evidence: the line-for-line duplicate guard blocks; StreamPokePrefetcher.swift:162's comment admitting the duplication ("same keys the NSE and edge function emit").

Verification: both verifiers confirmed the three parsers and no synchroniser (no shared constants, no codegen, no cross-fixture test; ADR-0030 documents the payload but does not bless triple parsing), and found the duplication is worse than claimed — the server itself re-declares the key set a second time in buildSilentStreamPokePayload. Trimmed: the margin divergences are deliberate partial consumption (the Live Activity payload genuinely lacks signed_url; the approval guards are intentional filtering), and all three parsers fail closed, so drift can never touch privacy, crypto, retention, or consent — only silent UX degradation. That benign failure direction is what holds this entry at low while DUPC-6 (the cross-target byte-identical strict pair) carries the medium.

### CFG7 — Provenance embed failure policy diverges by media type

Severity: low (sustained low). Dimension: config/metadata duplication. Location: `ios/MyClick/Review/PhotoLibrarySaver.swift:102`.

The duplicate paths:

- `ios/MyClick/Review/PhotoLibrarySaver.swift:102` (still path: finalData = (try? ProvenanceWriter.embed(stamp, into:)) ?? (data as Data) — embed failure silently saves an unstamped JPEG)
- `ios/MyClick/Review/PhotoLibrarySaver.swift:128-130` (video path: finalURL = try await ProvenanceVideoWriter.embed(...) — comment: 'Unlike the still path, this FAILS LOUD') and ios/MyClick/Review/LivePhotoPairing.swift:56 (Live Photo still half: try ProvenanceWriter.imageMetadata — propagates)
- `ios/MyClick/Provenance/ProvenanceStamp.swift:105-115` (the codec's contract: 'a serialization failure MUST propagate — ProvenanceWriter.embed(_:into:) already throws, so the failure surfaces up the develop chain rather than writing an absent stamp (CLAUDE.md no silent fallbacks)')

Why they can disagree: three develop routes to the same guarantee ("every photo myClick develops carries the stamp") apply three failure rules: plain-still swallows, video throws, Live Photo throws. The codec was deliberately hardened (#550) so an embed failure would propagate — and the plain-still call site converts that back into exactly the silent-absent-stamp outcome the hardening exists to prevent. Both comments are self-aware of the divergence but resolve it in opposite directions, so whichever policy is right, one path is wrong — and the cover-all-media-types rule says they must match.

Failure scenario: a CGImageDestination/XMP write failure on the plain-still path: the obscured JPEG lands in Apple Photos with no EXIF/XMP token and no distinguishable log; the school's read-back report shows "no stamp" on a photo myClick provably developed. The identical failure on a video refuses the develop — inconsistent user-facing behaviour for the same fault.

Evidence: the try?/?? swallow at :102 with its endorsing comment; the video path's "FAILS LOUD" comment; the codec contract at ProvenanceStamp.swift:110.

Verification: both verifiers confirmed all three routes live and found the divergence is worse than filed: ADR-0014's video amendment specifies the OPPOSITE of the video code ("a stamp embed failure falls back to the unstamped obscured movie — fail-open on the stamp, never on obscuring"), so the video code violates the ADR while the still code violates the codec's own contract — four artefacts, two irreconcilable policies. The still swallow site is also the ONLY production call site of the throwing embed, nullifying the #550 hardening exactly where it is used most. Severity stays low: the trigger is a rare ImageIO/remux fault, the stamp is documented as "marker, not court-proof / gracefully absent", and no privacy, crypto, or data loss follows — a spec-vs-code and code-vs-code consistency defect.

### SB7 — stream-blobs deny policies are permissive no-ops

Severity: low (sustained low). Dimension: server-boundary dual access. Location: `supabase/migrations/0043_stream_blobs_storage_bucket.sql:44`.

The duplicate paths:

- `supabase/migrations/0043_stream_blobs_storage_bucket.sql:44-77` — four PERMISSIVE policies `USING (false)` with no bucket_id predicate, commented as bucket-scoped defense-in-depth
- `supabase/migrations/0043_stream_blobs_storage_bucket.sql:31-36` — the claimed guarantee: 'even if some other bucket later adds permissive object policies ... none can widen access to a stream-blobs object'

Why they can disagree: Postgres permissive policies OR together: a policy that matches no rows (USING false) contributes nothing and cannot block a future permissive policy from matching stream-blobs objects. Only RESTRICTIVE policies with a `bucket_id <> 'stream-blobs'` shape could deliver the documented guarantee. The comment and the mechanism are two disagreeing descriptions of the same access control; a future reader trusting the comment will believe a second gate exists.

Failure scenario: a later feature adds a permissive storage.objects policy for its own bucket but scopes it loosely (e.g. `USING (owner = auth.uid())`). Client roles can now read stream-blobs objects they "own" — the deny policies do nothing, the documented backstop silently never existed, and review passes because 0043's comment asserts the bucket is protected.

Evidence: 0043:44-46 `CREATE POLICY stream_blobs_deny_select ... USING (false);` — no `AS RESTRICTIVE`, no bucket_id filter — under the comment claiming "none can widen access to a stream-blobs object".

Verification: both verifiers confirmed the Postgres semantics (on an RLS-enabled zero-policy table the statements have no mechanical effect at all) and that these are the only CREATE POLICY statements in the migrations tree, so default-deny holds today for reasons unrelated to the policies. The comment is wrong twice over — the blocking claim and the "bucket-scoped" label. Harm requires a future loosely-scoped permissive policy (itself an independent bug), the finder's owner-based instance is weak (uploads are service-role pre-signed, so object owner will likely never match a client uid), and even a full breach of the layer exposes E2EE ciphertext plus path metadata, not plaintext. A documented-gate-does-not-exist hygiene defect in a security-load-bearing file: low.

### SB8 — An uninventoried fifth reader of stream-blob wraps

Severity: low (sustained low). Dimension: server-boundary dual access. Location: `supabase/migrations/0049_rotation_reseal_stream_blobs.sql:66`.

The duplicate paths:

- `supabase/migrations/0049_rotation_reseal_stream_blobs.sql:40-71` — is_admin-only SELECT returning wrapped_blob_key + face_regions_ciphertext for EVERY live blob of the Click, keyset-paged, with no active-rotation precondition (p_old_group_key_version_id is caller-supplied and can be the CURRENT gkv)
- `supabase/migrations/0086_membership_admitted_at_join_window.sql:62-82` — the gate audit claims the clause set reaches all consumers via 'ONE GATE, FOUR CALLERS' and enumerates deliberate exemptions (fetch_for_reblur, list_my_published_stream, own-blob bypass) without listing the reseal reader

Why they can disagree: the join-window and withdrawal clauses were installed in the single helper on the stated premise that every stream-blob wrap reader consults it or is a named exemption. The rotation read family predates that audit and was neither gated nor named, so the inventory that future changes will rely on ("the clause is deliberately NOT duplicated at any call site") is incomplete: an admin-facing API hands out per-blob key wraps and sealed face-region sidecars for blobs the delivery gate denies that same admin.

Failure scenario: a newly admitted school admin (join window excludes all back catalogue) calls fetch_rotation_reseal_blobs with the current group-key-version id, no rotation in progress: they receive every live blob's wrapped content key and face-regions sidecar, both unwrappable with the group key they legitimately hold — the sidecar decrypts immediately (subject geometry of photos outside their window), and the content keys reduce the remaining protection for gate-denied blobs to URL possession alone.

Evidence: 0049:56-66 the SELECT with `public.is_admin(p_click_id)` and GRANT to authenticated at :71; 0086:62 "ONE GATE, FOUR CALLERS. The clause lands in _stream_blob_deliverable_to and nowhere else." with the :76-82 NOT-TOUCHED list omitting the reseal family.

Verification: both verifiers confirmed the RPC live and reachable today by any admin JWT (the migration header marks it deployed machinery, though the iOS app currently calls only the inputs variant), and the inventory genuinely incomplete — ADR-0038's amended four-caller list omits it too. The escalated leak legs were trimmed: the RPC returns no storage_path, the ciphertext bucket is deny-all with signed URLs minted only inside the gated fetch RPC, and the sidecar decrypts to face bounding-box geometry only, not image bytes or person ids. Capability-wise the reader grants nothing beyond the admin role's design — any admin can invoke rotate_group_key at will, and rotation architecturally requires receiving every live blob's wrap and sidecar, withdrawal-denied blobs included, so gating this reader would break rotation. What survives is exactly the filed claim: a real fifth reader missing from the inventory future gate changes will rely on, in a repo where an incomplete inventory has already bitten (0088). The remedy shape is naming the exemption, not gating. Low.

## Patterns

What the duplicate-access-path class looks like in this codebase, as evidenced by this batch:

**Writer-mints-namespace vs reaper-holds-list.** The temp-file regime splits the one fact "which tmp namespaces do we own" between each writer (which mints its own prefix or filename shape) and the reaper (which holds an independent allowlist). DUPC-1/DP1 and DUPC-2 are both this shape: a new writer landed without registering with the reaper, and nothing — no type, no test, no registration step — forces the two lists to meet. The same split-registry shape appears at other scales: the reaper's prefix list vs the scratch journal's directory scope, and SB8's gate-audit inventory vs the actual reader population.

**Stale-base SQL rebuilds.** A CREATE OR REPLACE written from an old copy of a function silently reverts every fix applied since. DUP-1 is the batch's instance (0053 rebuilt opt_in_person from the pre-0025 body, dropping the cleartext-PII guard), and it is the same trap that dropped join_click's receive_scope in 0063 — a known, pre-excluded instance. The tell is that the migration ledger, the canonical file, the tests, and the docs each keep asserting a different generation of the function's contract.

**Hand-mirrored wire contracts across targets and languages.** Where a payload or crypto construction crosses a compile boundary — app to NSE, Swift to edge-function JS, JS to SQL default — the contract is re-typed by hand on each side and synchronised by comments ("matches iOS...", "Server and client share this default"). DUPC-4, DUPC-6/CFG6, CFG3, CFG4, CFG8, and SB6 are all this shape. Two aggravators recur: the shared module that exists precisely to host the single definition (NotificationCryptoKit) hosts none of them, and each side's tests pin only that side's copy, so every one-sided change ships green. The failure direction is usually fail-closed silent degradation, which is why these cluster at medium — and why they persist.

**Two design systems, two surfaces, one mutator.** The UI carries pairs of surfaces that mutate the same state under different rules: strip band vs loupe on the key-photo commit (UI2S-1), flick vs retry on publish consumption (UI2S-2), view-layer vs authority-layer roster heal (UI2S-4), the two theme namespaces (DUPC-8), stills vs video on the style dial (UI2S-3). The repeated mechanism is a ruling or fix implemented on the surface where it was noticed, while the sibling surface keeps the old rule.

Two standing disciplines already exist for exactly this class, and this batch shows new code escaping both:

- **The one-reaper doctrine.** LightTablePlaybackTemp declares itself "the app's ONE launch reaper for every owned temp namespace" — the right idea, but membership is by hand-edited list, and both DUPC-1/DP1 and DUPC-2 shipped writers the reaper cannot claim (an unregistered prefix; bare-UUID names that structurally cannot be registered).
- **ADR-0050 canonical function files.** One canonical file per database function, edited in place, exists to kill the stale-base rebuild. DUP-1 predates strict observance and the canonical file now faithfully carries the reverted body — the discipline preserves whatever generation it was seeded from, so it inherits rather than catches a revert that happened in the ledger. SB1's is_admin cross-identity call and SB8's missing inventory entry similarly passed through the canonical files unflagged.

## The rejected finding

**DP2 — re-blur version bump: stale in-memory video cache (REFUTED).** The finder claimed that when a re-blur bumps a blob's version, the disk display cache is invalidated but an in-memory video cache keeps serving stale pre-re-blur frames — a second, unsynchronised access path to the same bytes. Verification confirmed the disk display cache invalidation but the in-memory video cache claim did not survive: the asserted stale-serving path could not be demonstrated against the code at this HEAD. The finding was refuted and is recorded here so a future sweep does not re-find it; if a later change introduces a real in-memory cache on that path, this entry is evidence that the invalidation contract was checked and held as of `61d1c909`.

