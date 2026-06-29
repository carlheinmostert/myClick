import XCTest
import Combine
import CryptoKit
import RecognitionKit
@testable import MyClick

/// Regression tests for `InlineOptInController` — the thin `ObservableObject` wrapper that re-publishes a
/// wrapped `OptInChildModel`'s `objectWillChange` so the dependent detail view re-renders on opt-in state.
///
/// THE CRASH (device, symbolicated): the controller used to bridge the wrapped model's change stream with
/// `for await _ in model.objectWillChange.values { self?.objectWillChange.send() }`. `Combine.AsyncPublisher`
/// (`.values`) buffers exactly ONE value and `assertionFailure`s if a second arrives before the first is
/// consumed. `OptInChildModel.optInSelectedChild` mutates several `@Published`s in a synchronous burst
/// (`isWorking = true` → `didOptIn = true` → `isWorking = false` in the `defer`), firing `objectWillChange`
/// faster than the async loop drains → buffer overflow → `assertionFailure` → `EXC_BREAKPOINT`. The fix is a
/// synchronous `.sink` (no one-value buffer), so a burst forwards cleanly.
///
/// These tests fire the wrapped model's `objectWillChange` in a SYNCHRONOUS BURST (mimicking the
/// isWorking-true→…→false storm) and assert the controller forwards every send without trapping. With the
/// old `.values` bridge a burst is the assertion path; with `.sink` it passes.
@MainActor
final class InlineOptInControllerTests: XCTestCase {

    // MARK: - Fakes (mirrors OptInChildModelTests' seams)

    private struct FakeHomeClick: HomeClickStore {
        var source: UUID?
        func homeClickID(forAccount accountID: UUID) -> UUID? { source }
        func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) {}
    }

    private final class FakeCrypto: CrossClickOptInCrypto, @unchecked Sendable {
        var heldKey: GroupKeyVersionRef?
        init(heldKey: GroupKeyVersionRef?) { self.heldKey = heldKey }
        func heldGroupKeyVersion(forClick clickID: UUID) async throws -> GroupKeyVersionRef? { heldKey }
        func recoverOwnedContentKey(personID: UUID, fromFamilyClick familyClickID: UUID) async throws -> SymmetricKey {
            SymmetricKey(size: .bits256)
        }
        func wrapRecoveredContentKey(personID: UUID, contentKey: SymmetricKey, intoGroupKeyVersion groupKeyVersion: GroupKeyVersionRef) async throws {}
    }

    private final class FakeApi: GuardianOptInApi, @unchecked Sendable {
        @discardableResult
        func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID { UUID() }
    }

    private final class FakeDuplicateCheck: DuplicateChildChecking, @unchecked Sendable {
        func findDuplicate(of child: EnrolledPerson, inClick clickID: UUID,
                           knownNames: [UUID: String]) async throws -> DuplicateChildDetector.Match? { nil }
    }

    private final class FakeRequestApi: GuardianRequestApi, @unchecked Sendable {
        @discardableResult
        func requestGuardianship(personID: UUID, clickID: UUID) async throws -> UUID? { UUID() }
    }

    private func makeModel() -> OptInChildModel {
        OptInChildModel(
            targetClickID: UUID(),
            targetClickName: "Greenfield 3B",
            accountID: UUID(),
            children: [EnrolledPerson(id: UUID(), name: "Mila", captures: [])],
            crypto: FakeCrypto(heldKey: GroupKeyVersionRef(versionID: UUID(), key: GroupKey.generate(), version: 3)),
            optInApi: FakeApi(),
            homeClick: FakeHomeClick(source: UUID()),
            duplicateCheck: FakeDuplicateCheck(),
            requestApi: FakeRequestApi())
    }

    // MARK: - The regression: a synchronous burst of objectWillChange must forward, never trap

    /// Fire the wrapped model's `objectWillChange` in a tight synchronous burst — several sends back-to-back,
    /// faster than any one-value async buffer could drain. The controller must forward ALL of them and never
    /// `assertionFailure`. Under the old `.values` async bridge the second send in the burst traps; under the
    /// `.sink` fix every send forwards synchronously.
    func test_synchronousBurst_isForwarded_withoutTrapping() {
        let model = makeModel()
        let controller = InlineOptInController(model: model)

        var forwarded = 0
        let cancellable = controller.objectWillChange.sink { forwarded += 1 }

        // The storm: send objectWillChange repeatedly in one synchronous run-loop turn, mimicking
        // optInSelectedChild's isWorking-true → didOptIn → isWorking-false synchronous mutations.
        let burst = 8
        for _ in 0..<burst { model.objectWillChange.send() }

        XCTAssertEqual(forwarded, burst,
                       "the controller forwards every synchronous objectWillChange send via .sink (the old .values bridge trapped after the first)")
        cancellable.cancel()
    }

    /// A real `optInSelectedChild` round-trip drives the actual `@Published` burst that crashed on device
    /// (isWorking true → didOptIn → isWorking false). With all-success fakes the opt-in lands; the controller
    /// must have forwarded the change storm without trapping.
    func test_realOptIn_forwardsChangeStorm_withoutTrapping() async {
        let model = makeModel()
        let controller = InlineOptInController(model: model)

        var forwarded = 0
        let cancellable = controller.objectWillChange.sink { forwarded += 1 }

        await controller.optIn(consentRef: "inline-consent-v1:test")

        XCTAssertTrue(model.didOptIn, "the all-success opt-in lands")
        XCTAssertGreaterThanOrEqual(forwarded, 1,
                                    "the controller forwarded the wrapped model's change storm without trapping")
        cancellable.cancel()
    }

    /// A `nil`-model controller never crashes and never forwards (every action is a no-op).
    func test_nilModel_neverForwards() {
        let controller = InlineOptInController(model: nil)
        var forwarded = 0
        let cancellable = controller.objectWillChange.sink { forwarded += 1 }
        XCTAssertFalse(controller.canOptIn)
        XCTAssertEqual(forwarded, 0)
        cancellable.cancel()
    }
}
