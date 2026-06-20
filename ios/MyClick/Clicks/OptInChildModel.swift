import Foundation
import CryptoKit
import RecognitionKit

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
}

extension CryptoCore: CrossClickOptInCrypto {}

/// The guardian-side opt-in surface the cross-Click opt-in depends on — EXACTLY the guardian half of
/// the two-sided grant (`opt_in_person`), and DELIBERATELY NOT `approve_optin`. Splitting the guardian
/// half onto its own seam makes the "guardian never auto-approves" guarantee STRUCTURAL: the model
/// literally cannot call approve, because approve is not on the surface it holds. A separate admin
/// (the approvals queue on `ClickDetailView`) approves later. `ApiClient` already implements
/// `optInPerson`, so the conformance adds nothing.
protocol GuardianOptInApi: Sendable {
    /// Mint a PENDING opt-in for `personID` in `clickID` (guardian-gated). Returns the opt-in id. The
    /// roster stays gated on the APPROVED opt-in, so the pending child is invisible to recognition
    /// until a Click admin approves — which is correct for a cross-Click opt-in (the guardian is not
    /// the target Click's admin).
    @discardableResult
    func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID
}

extension ApiClient: GuardianOptInApi {}

/// The model behind `OptInChildView`: a guardian brings ONE of their already-enrolled children into a
/// Click they are an active member of — the cross-Click opt-in (PROTOCOL.md §6.3, corrected by
/// ADR-0011). It is the privacy core of "sharing a child into a Click": after this lands (and a Click
/// admin approves), the child's face becomes recognisable to every member of that Click.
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
///      content-key wrap, §6.3) — so a member of the target Click can decrypt the child ONCE the
///      opt-in is approved. Written BEFORE the opt-in (see below).
///   d. **opt_in_person(target, child)** — mint a PENDING opt-in (the guardian half).
///   e. **NO approve.** The guardian is not the target Click's admin; a different admin approves via
///      the approvals queue. The roster is gated on the APPROVED opt-in, so the pending + wrapped
///      child is invisible to recognition until then (correct — no recognition before human approval).
///
/// The wrap (c) is written BEFORE the opt-in (d) so that no approvable opt-in can ever exist without
/// its decryptable group wrap already in place — a CLIENT-SIDE invariant, rather than one we rely on
/// the server's `fetch_roster_ciphertext` inner-join to enforce after the fact. Both writes are
/// idempotent (the wrap upserts on (person, group-key version); `opt_in_person` upserts the pending
/// row), so the reorder is safe to retry.
///
/// Any recovered key material is dropped after use (CryptoKit zeroes `SymmetricKey` on deallocation;
/// the orchestration holds it only across steps c–d and lets it go in a `defer`).
///
/// Reached only through the narrow `CrossClickOptInCrypto` + `GuardianOptInApi` seams, so the whole
/// recover → opt-in → wrap (NO approve) order is unit-tested with fakes.
@MainActor
final class OptInChildModel: ObservableObject {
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
    /// True once the opt-in landed — the view shows the honest "waiting for an admin to approve"
    /// confirmation (the child is NOT yet recognised; approval is a separate human step).
    @Published private(set) var didOptIn = false

    /// The TARGET Click the child is being brought into.
    let targetClickID: UUID
    let targetClickName: String

    private let accountID: UUID
    private let crypto: CrossClickOptInCrypto
    private let optInApi: GuardianOptInApi
    private let homeClick: HomeClickStore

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
         homeClick: HomeClickStore = AppSettingsHomeClickStore()) {
        self.targetClickID = targetClickID
        self.targetClickName = targetClickName
        self.accountID = accountID
        self.children = children
        self.selectedChildID = children.first?.id
        self.crypto = crypto
        self.optInApi = optInApi
        self.homeClick = homeClick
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

    /// Run the cross-Click opt-in for the selected child. Fail-loud at every step; nothing partial is
    /// left that recognises the child before an admin approves. Idempotent enough to retry: a repeated
    /// `opt_in_person` returns the existing pending opt-in, and the `.group` wrap upserts in place.
    func optInSelectedChild() async {
        guard !isWorking, let child = selectedChild else { return }
        isWorking = true
        defer { isWorking = false }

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
            //    so a member of the target Click decrypts the child ONCE the opt-in is approved. Written
            //    BEFORE the opt-in so no approvable opt-in can exist without its decryptable group wrap —
            //    a CLIENT-SIDE invariant, not one we lean on the server's roster inner-join to enforce.
            //    Both writes are idempotent, so the order is safe to retry: the wrap upserts on
            //    (person, group-key version), and opt_in_person upserts the pending row.
            try await crypto.wrapRecoveredContentKey(
                personID: child.id, contentKey: contentKey, intoGroupKeyVersion: targetVersion)

            // d. Mint the PENDING opt-in (guardian half). NO approve — a different admin approves later.
            try await optInApi.optInPerson(clickID: targetClickID, personID: child.id, consentRef: nil)

            // e. Done — but NOT recognised yet. The roster is gated on the APPROVED opt-in; until a Click
            //    admin approves, the pending + wrapped child is invisible to recognition (correct).
            didOptIn = true
            Haptics.keepLanded()
        } catch is NotInTargetClickError {
            failure = "You're not in this Click yet — ask the admin to let you in first."
        } catch {
            // Any other failure (recovery, opt-in RPC, the wrap) fails loud. Nothing recognises the
            // child: the roster is gated on the approved opt-in, which never happened.
            failure = "Couldn't bring \(selectedChild?.name ?? "them") into \(targetClickName) right now. Nothing changed — try again in a moment."
        }
    }
}
