import Foundation
import CryptoKit
import RecognitionKit
import os

/// The crypto seam the cross-Click opt-in depends on — the three `CryptoCore` operations a guardian
/// performs to bring an already-enrolled child into a DIFFERENT Click (PROTOCOL.md §6.3). Named as a
/// narrow protocol so `OptInChildModel` is unit-testable with a fake instead of a live `CryptoCore` +
/// Secure Enclave. `CryptoCore` implements all three, so the production conformance adds nothing.
///
/// Not `Sendable` for the same reason as the other crypto seams: `CryptoCore` (the production
/// conformer) is a reference type holding mutable key handles and is intentionally not `Sendable`.
protocol CrossClickOptInCrypto {
    /// The newest group-key version the guardian holds for the TARGET Click, or `nil` when they hold
    /// none (they are not yet a member). `nil` MUST abort the opt-in — without the target key there is
    /// nothing to wrap the child's content key under (§6.2 / §7.3).
    func heldGroupKeyVersion(forClick clickID: UUID) async throws -> GroupKeyVersionRef?

    /// Recover the child's CONTENT KEY from the SOURCE (family) Click's roster group-wrap — the same
    /// content key already protecting the child's embedding ("one embedding, many locks", §6.3). Never
    /// re-minted. Fails loud if the child isn't in the source roster under any held version.
    func recoverOwnedContentKey(personID: UUID, fromFamilyClick familyClickID: UUID) async throws -> SymmetricKey

    /// Add the `.group` wrap of the recovered content key under the TARGET Click's group-key version
    /// (§6.3). The embedding and content key are unchanged; only the outer wrap (under the target key)
    /// is added, so a member of the TARGET Click can now decrypt the child.
    func wrapRecoveredContentKey(
        personID: UUID, contentKey: SymmetricKey, intoGroupKeyVersion groupKeyVersion: GroupKeyVersionRef
    ) async throws

    /// EAGER HEAL (issue #496/#507, condition C4): re-wrap the child's content key across EVERY Click they
    /// are opted into — the vault wrap AND each Click's CURRENT group-key version — in ONE atomic call. Run
    /// right after a cross-Click opt-in so any peer / school wrap previously stranded on an old content key
    /// is corrected within seconds, not on the owner's next cold launch. All-or-nothing: fails loud if any
    /// enumerated Click cannot be re-wrapped (a subset re-wrap IS the #496 defect).
    func reWrapContentKeyAcrossAllClicks(personID: UUID, homeClick homeClickID: UUID) async throws
}

extension CryptoCore: CrossClickOptInCrypto {}

/// The guardian-side opt-in surface the cross-Click opt-in depends on — EXACTLY the guardian half
/// (`opt_in_person`), and DELIBERATELY NOT `approve_optin`. Under the immediate-opt-in consent model
/// (migration 0053 / ADR-0018) a guardian opting their OWN child in is authoritative — `opt_in_person`
/// now mints state='approved' directly, so there is no admin pre-approval step and `approve_optin` is
/// vestigial. Keeping approve OFF this seam preserves the structural guarantee that the model can never
/// touch another roster's curation: the admin's only lever is REMOVAL (`admin_remove_person`), not
/// gatekeeping. `ApiClient` already implements `optInPerson`, so the conformance adds nothing.
protocol GuardianOptInApi: Sendable {
    /// Opt `personID` into `clickID` (guardian-gated). Returns the opt-in id. IMMEDIATE: the opt-in lands
    /// APPROVED (migration 0053), so the child is recognised the moment the orchestration's writes land —
    /// no pending state, no admin approval. Raises if an admin previously REMOVED the child (state
    /// 'rejected'): the admin's removal stands until an admin re-admits (the model surfaces this fail-loud).
    @discardableResult
    func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID
}

extension ApiClient: GuardianOptInApi {}

/// The co-guardianship-request surface the duplicate-child nudge depends on — EXACTLY the one
/// `request_guardianship` RPC it fires when the guardian chooses "Join as co-guardian" instead of
/// minting a duplicate (#339). Splitting it onto its own narrow seam keeps the model unit-testable
/// with a fake, and keeps the request DELIBERATELY separate from the opt-in seam — choosing to
/// co-guardian an existing record is a different consent act from opting your own record in.
/// `ApiClient` already implements `requestGuardianship`, so the conformance adds nothing.
protocol GuardianRequestApi: Sendable {
    /// Ask to co-guardian the EXISTING `personID` already enrolled in `clickID` (gated server-side:
    /// member of the Click + child opted into it). Returns the request id, or `nil` when the caller is
    /// already a guardian (the server no-op short-circuit).
    @discardableResult
    func requestGuardianship(personID: UUID, clickID: UUID) async throws -> UUID?
}

extension ApiClient: GuardianRequestApi {}

/// The Click-scoped duplicate-check seam the model depends on (#339) — decrypt THIS Click's roster and
/// score the child being opted in against the already-enrolled persons, returning a likely-duplicate
/// match (a DIFFERENT person id whose face matches at >= 0.55) or `nil`. Named as a one-method protocol
/// so the model is unit-testable with a fake (a match triggers the nudge; `nil` proceeds normally)
/// without a live `CryptoCore`. `DuplicateChildDetector` is the production conformer.
///
/// NOT `Sendable` — it wraps the `RosterDecrypting` seam, whose production conformer (`CryptoCore`) is a
/// reference type holding mutable key handles and is intentionally not `Sendable` (same reason as
/// `CrossClickOptInCrypto`). Held as `Backend.crypto` and called across `await` on the `@MainActor`
/// model, which the project's Swift 5 concurrency mode allows.
protocol DuplicateChildChecking {
    func findDuplicate(of child: EnrolledPerson,
                       inClick clickID: UUID,
                       knownNames: [UUID: String]) async throws -> DuplicateChildDetector.Match?
}

extension DuplicateChildDetector: DuplicateChildChecking {}

/// The model behind `OptInChildView`: a guardian brings ONE of their already-enrolled children into a
/// Click they are an active member of — the cross-Click opt-in (PROTOCOL.md §6.3, corrected by
/// ADR-0011). It is the privacy core of "sharing a child into a Click": after this lands, the child's
/// face becomes recognisable to every member of that Click. Under the immediate-opt-in consent model
/// (migration 0053 / ADR-0018) the opt-in is APPROVED on landing — there is NO admin pre-approval; the
/// guardian's opt-in IS the consent, and an admin curates afterwards by REMOVAL.
///
/// ## The orchestration (fail-loud at every step, in order)
///
/// On Accept (gated behind the consent read-back), with the selected child + target Click:
///   a. **held target key** — `heldGroupKeyVersion(forTargetClick)`. `nil` ⇒ FAIL LOUD: the guardian
///      isn't in this Click yet (they must be admitted first, so they hold its group key). Nothing is
///      written.
///   b. **recover the child's content key** from the family (source) Click's roster group-wrap — the
///      SAME content key, never re-minted ("one embedding, many locks").
///   c. **wrap** the recovered content key under the TARGET Click's group-key version (the `.group`
///      content-key wrap, §6.3) — so a member of the target Click can decrypt the child. Written
///      BEFORE the opt-in (see below).
///   d. **opt_in_person(target, child)** — opt the child in; the row lands APPROVED immediately
///      (migration 0053), so the child is recognised at once (no pending, no admin approval step).
///   e. **NO approve call.** `approve_optin` is vestigial under immediate opt-in. The admin's lever is
///      `admin_remove_person` (removal), never approval — kept off this seam by construction.
///
/// The wrap (c) is written BEFORE the opt-in (d) so that no opt-in can ever exist without its
/// decryptable group wrap already in place — a CLIENT-SIDE invariant, rather than one we rely on the
/// server's `fetch_roster_ciphertext` inner-join to enforce after the fact. Both writes are idempotent
/// (the wrap upserts on (person, group-key version); `opt_in_person` upserts the row), so the reorder is
/// safe to retry.
///
/// Any recovered key material is dropped after use (CryptoKit zeroes `SymmetricKey` on deallocation;
/// the orchestration holds it only across steps c–d and lets it go in a `defer`).
///
/// Reached only through the narrow `CrossClickOptInCrypto` + `GuardianOptInApi` seams, so the whole
/// recover → opt-in → wrap (NO approve) order is unit-tested with fakes.
@MainActor
final class OptInChildModel: ObservableObject {
    /// Privacy-safe logger for the best-effort eager content-key heal (#496/#507) — records that a heal
    /// failed after a landed opt-in (person id + error description only, never key/name bytes), so a missed
    /// convergence pass leaves a trace rather than vanishing. Follows the `Logger(subsystem:category:)`
    /// convention used across the app.
    static let log = Logger(subsystem: "camera.myclick", category: "OptInChildModel")

    /// The guardian's enrolled children — the pick list (from the local roster). A child with no name
    /// is shown by their short id (no blank rows), but every roster person carries a name.
    @Published private(set) var children: [EnrolledPerson]
    /// The currently-selected child (defaults to the first, so there is never a blank selection to
    /// "fill in" — the house rule). Changing it RESETS the consent gate (the view wires that).
    @Published var selectedChildID: UUID?
    /// A fail-loud message for a failed opt-in (surfaced as an alert), cleared on dismiss.
    @Published var failure: String?
    /// True while the opt-in round-trip is in flight (drives the spinner + disables Accept).
    @Published private(set) var isWorking = false
    /// True once the opt-in landed — the child is recognised in the target Click immediately (migration
    /// 0053: the opt-in is APPROVED on landing, no separate approval step). The view shows the honest
    /// "they're recognised now" confirmation.
    @Published private(set) var didOptIn = false

    /// A likely-duplicate match found in THIS Click's roster (#339): the same face is already enrolled
    /// here by ANOTHER guardian. Non-nil drives the co-guardian NUDGE — "this child looks already
    /// enrolled; join as a co-guardian instead?" — rather than silently minting a duplicate. Cleared by
    /// "Different child" (which then proceeds with the normal opt-in).
    @Published private(set) var duplicateMatch: DuplicateChildDetector.Match?
    /// True once the co-guardian request landed (`request_guardianship`) — the view shows the honest
    /// "request sent, awaiting the other guardian" state. The child is NOT co-guardianed until the
    /// canonical guardian accepts; this only records the ask.
    @Published private(set) var didRequestCoGuardian = false

    /// The TARGET Click the child is being brought into.
    let targetClickID: UUID
    let targetClickName: String

    private let accountID: UUID
    private let crypto: CrossClickOptInCrypto
    private let optInApi: GuardianOptInApi
    private let homeClick: HomeClickStore
    /// The Click-scoped duplicate-child check run before opt-in (#339). Default wires the production
    /// `DuplicateChildDetector` (decrypts THIS Click's roster via `CryptoCore`).
    private let duplicateCheck: DuplicateChildChecking
    /// The co-guardianship-request API fired by "Join as co-guardian" (#339).
    private let requestApi: GuardianRequestApi
    /// True once "Different child" has dismissed the nudge for the current selection, so the next
    /// Accept skips the duplicate check and proceeds with the normal opt-in (the guardian has asserted
    /// it is a genuinely different child).
    private var duplicateOverridden = false
    /// ITEM 3: the consent marker carried into `optInPerson` (`p_consent_ref`), captured from the first
    /// `optInSelectedChild(consentRef:)` call and preserved across a duplicate-override re-entry so the
    /// eventual write still records it. Reset on a new selection. `nil` for the legacy modal path.
    private var lastConsentRef: String?

    /// - Parameters:
    ///   - targetClickID/Name: the Click the child is brought into.
    ///   - accountID: the signed-in guardian (whose family Click is the recovery source, and who must
    ///     already hold the target Click's group key).
    ///   - children: the guardian's enrolled children (the local roster).
    init(targetClickID: UUID,
         targetClickName: String,
         accountID: UUID,
         children: [EnrolledPerson],
         crypto: CrossClickOptInCrypto = Backend.crypto,
         optInApi: GuardianOptInApi = Backend.api,
         homeClick: HomeClickStore = AppSettingsHomeClickStore(),
         duplicateCheck: DuplicateChildChecking = DuplicateChildDetector(),
         requestApi: GuardianRequestApi = Backend.api) {
        self.targetClickID = targetClickID
        self.targetClickName = targetClickName
        self.accountID = accountID
        self.children = children
        self.selectedChildID = children.first?.id
        self.crypto = crypto
        self.optInApi = optInApi
        self.homeClick = homeClick
        self.duplicateCheck = duplicateCheck
        self.requestApi = requestApi
    }

    /// The selected child (the pick the consent copy + Accept act on).
    var selectedChild: EnrolledPerson? {
        guard let selectedChildID else { return children.first }
        return children.first { $0.id == selectedChildID } ?? children.first
    }

    /// Raised when the guardian holds no group key for the target Click — they must be admitted first.
    /// Fail-loud (never write a wrap under a key we don't hold).
    struct NotInTargetClickError: Error { let clickID: UUID }
    /// Raised when there is no home (family/source) Click stamped for the account — there is no
    /// roster to recover the child's content key from. Should not happen in the running app (Slice 1
    /// mints a family Click on first sign-in); surfaced loudly rather than silently.
    struct NoSourceClickError: Error { let accountID: UUID }

    /// Reset the duplicate-nudge state when the selection changes (the view wires this to
    /// `selectedChildID`). The check + any prior override are for the OLD child; the new selection must
    /// be checked afresh on its next Accept.
    func resetForNewSelection() {
        duplicateMatch = nil
        duplicateOverridden = false
        didRequestCoGuardian = false
        lastConsentRef = nil
    }

    /// Run the cross-Click opt-in for the selected child. Before opting in, run the CLICK-SCOPED
    /// duplicate check (#339): if the same face is already enrolled in THIS Click by another guardian,
    /// surface the co-guardian nudge instead of silently minting a duplicate. The guardian then either
    /// joins as a co-guardian (`requestCoGuardian`) or asserts it's a different child (`proceedAsDifferentChild`),
    /// which re-enters here with the override set.
    ///
    /// Fail-loud at every step; nothing partial is left that recognises the child until both the group
    /// wrap and the opt-in have landed. Idempotent enough to retry: a repeated `opt_in_person` returns the
    /// existing opt-in, and the `.group` wrap upserts in place.
    ///
    /// ITEM 3: `consentRef` stamps the on-device consent marker the opt-in carries (`opt_in_person`'s
    /// `p_consent_ref`) so the guardian's act of consent is recorded with the opt-in. The modal sheet
    /// passed `nil` (its consent was the timed read-back gate); the new INLINE gated-consent toggle passes
    /// a real marker when the guardian flips after checking the four statements. Defaults to `nil` so every
    /// existing caller is unchanged.
    func optInSelectedChild(consentRef: String? = nil) async {
        guard !isWorking, let child = selectedChild else { return }
        isWorking = true
        defer { isWorking = false }
        // Carry the consent marker through any re-entry from the duplicate-override path so the eventual
        // write still stamps it.
        lastConsentRef = consentRef ?? lastConsentRef

        // #339: Click-scoped duplicate detection FIRST (unless the guardian already overrode it for this
        // selection by choosing "Different child"). A match surfaces the nudge and stops here — no opt-in
        // is written until the guardian decides. A check that THROWS fails loud rather than silently
        // proceeding past a check we couldn't run (we won't blindly risk minting a duplicate).
        if !duplicateOverridden {
            do {
                if let match = try await duplicateCheck.findDuplicate(
                    of: child, inClick: targetClickID, knownNames: knownNames()) {
                    duplicateMatch = match
                    return
                }
            } catch {
                failure = "Couldn't check whether \(child.name) is already in \(targetClickName). Nothing changed — try again in a moment."
                return
            }
        }

        do {
            // a. The guardian must already hold the TARGET Click's group key (be an admitted member).
            //    No held key ⇒ abort BEFORE any write — there is nothing to wrap the content key under.
            guard let targetVersion = try await crypto.heldGroupKeyVersion(forClick: targetClickID) else {
                throw NotInTargetClickError(clickID: targetClickID)
            }

            // The SOURCE Click whose roster holds the child's content-key group-wrap — the guardian's
            // HOME (family) Click. No source Click ⇒ nothing to recover from. (This names its target
            // Click explicitly — the cross-Click opt-in never used the camera's recognition context.)
            guard let sourceClickID = homeClick.homeClickID(forAccount: accountID) else {
                throw NoSourceClickError(accountID: accountID)
            }

            // b. Recover the child's content key from the SOURCE roster (never re-minted, §6.3). Held in
            //    a local so it is dropped (and CryptoKit-zeroed) at the end of this scope.
            var recovered: SymmetricKey? = try await crypto.recoverOwnedContentKey(
                personID: child.id, fromFamilyClick: sourceClickID)
            defer { recovered = nil }   // drop the key material after the wrap — CryptoKit zeroes SymmetricKey's backing store on deallocation; we hold no extra long-lived copy
            guard let contentKey = recovered else {
                // recoverOwnedContentKey throws on no-key, so this is belt-and-braces.
                throw GroupKeyService.RecoveryError.contentKeyNotRecovered(personID: child.id, clickID: sourceClickID)
            }

            // c. Add the `.group` wrap of the SAME content key under the TARGET Click's group key (§6.3),
            //    so a member of the target Click decrypts the child. Written BEFORE the opt-in so no opt-in
            //    can exist without its decryptable group wrap — a CLIENT-SIDE invariant, not one we lean on
            //    the server's roster inner-join to enforce. Both writes are idempotent, so the order is
            //    safe to retry: the wrap upserts on (person, group-key version), and opt_in_person upserts
            //    the row.
            try await crypto.wrapRecoveredContentKey(
                personID: child.id, contentKey: contentKey, intoGroupKeyVersion: targetVersion)

            // d. Opt the child in. Under migration 0053 this lands APPROVED immediately — no admin pre-
            //    approval. NO approve call (vestigial); the admin's lever is removal, not gatekeeping.
            //    ITEM 3: stamp the on-device consent marker (nil for the legacy modal path).
            try await optInApi.optInPerson(clickID: targetClickID, personID: child.id, consentRef: lastConsentRef)

            // e. Done — and recognised NOW. The opt-in is approved on landing, so the wrapped child is in
            //    the Click's recognition roster immediately. Mark success BEFORE the eager heal: the opt-in
            //    has genuinely landed, so a heal hiccup must NOT misreport it as a failed opt-in.
            didOptIn = true
            Haptics.keepLanded()

            // d′. EAGER HEAL (#496/#507, C4), BEST-EFFORT: re-wrap the child's content key across every Click
            //    they are now opted into — vault + each Click's current group version — so any peer / school
            //    wrap stranded by an earlier re-mint is corrected NOW, not on the owner's next cold launch.
            //    The opt-in already landed (the target wrap was written in step c), so this is a CONVERGENCE
            //    pass, not part of the opt-in's success contract: a transport hiccup here must not flip the
            //    landed opt-in to a "Nothing changed" failure (the review caught that lie). Caught + logged;
            //    the next provisioning reconcile / re-import retries it. Clicks the owner is off are skipped
            //    inside the re-wrap (forward-only limit), so they never surface here either.
            do {
                try await crypto.reWrapContentKeyAcrossAllClicks(personID: child.id, homeClick: sourceClickID)
            } catch {
                OptInChildModel.log.error(
                    "cross-Click opt-in landed for person \(child.id, privacy: .public) but the eager content-key heal failed (will retry on next reconcile): \(error.localizedDescription, privacy: .private)")
            }
        } catch is NotInTargetClickError {
            failure = "You're not in this Click yet — ask the admin to let you in first."
        } catch {
            // Any other failure (recovery, opt-in RPC, the wrap) fails loud. Nothing recognises the
            // child: the roster is gated on the approved opt-in, which never happened.
            failure = "Couldn't bring \(selectedChild?.name ?? "them") into \(targetClickName) right now. Nothing changed — try again in a moment."
        }
    }

    // MARK: - Co-guardian nudge actions (#339)

    /// "Join as co-guardian" — the guardian agrees the matched record is the same child, so instead of
    /// minting a duplicate they ask to co-guardian the EXISTING record (`request_guardianship`). On
    /// success the view shows the honest "request sent, awaiting the other guardian" state; the child is
    /// NOT co-guardianed until the canonical guardian accepts. Fail-loud — a failed request shows a
    /// message and leaves the nudge in place so the guardian can retry or choose "Different child".
    func requestCoGuardian() async {
        guard !isWorking, let match = duplicateMatch else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await requestApi.requestGuardianship(personID: match.personID, clickID: targetClickID)
            didRequestCoGuardian = true
            Haptics.keepLanded()
        } catch {
            failure = "Couldn't send the co-guardian request right now. Nothing changed — try again in a moment."
        }
    }

    /// "Different child" — the guardian asserts the matched record is NOT the same child, so dismiss the
    /// nudge and proceed with the normal opt-in (minting a separate record is the correct outcome here).
    /// Sets the per-selection override so the re-run skips the duplicate check and goes straight to the
    /// cross-Click opt-in orchestration.
    func proceedAsDifferentChild() async {
        duplicateOverridden = true
        duplicateMatch = nil
        await optInSelectedChild()
    }

    /// The local roster's id -> name map, so the duplicate nudge can name the matched record when the
    /// guardian's device already knows it (it usually won't, across accounts — then the nudge stays
    /// honestly nameless). NEVER required: a `nil` name yields neutral copy, never a leaked stub.
    private func knownNames() -> [UUID: String] {
        Dictionary(children.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}
