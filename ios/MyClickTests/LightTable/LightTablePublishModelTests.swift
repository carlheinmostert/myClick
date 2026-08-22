import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

@MainActor
final class LightTablePublishModelTests: XCTestCase {

    private func tinyImage() -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    private func face(personID: PersonID?) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 1, height: 1), isMatch: true, isHidden: false,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// A per-test ISOLATED armed-intent store. `ArmedClicksStore` persists the sticky armed intent (K28) in
    /// `UserDefaults.standard` under one stable key, so a model built with the default store would inherit
    /// (and leak) armed state from any earlier test that armed a destination — breaking isolation and making
    /// arm/disarm-ordering assertions order-dependent. Each model gets a fresh `UserDefaults` suite (removed
    /// first) so every test starts from an empty armed set.
    private func isolatedArmedStore() -> ArmedClicksStore {
        let suite = "test.armed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ArmedClicksStore(defaults: defaults)
    }

    private func model(streamingClickIDs: [UUID],
                       distribute: [ClickID: [PersonID: Bool]] = [:],
                       isFamilyClick: @escaping (UUID) -> Bool = { _ in false }) -> LightTablePublishModel {
        LightTablePublishModel(
            relay: NonPublishingRelay(),
            clickName: { id in "Click-\(id.uuidString.prefix(4))" },
            isFamilyClick: isFamilyClick,
            streamingClickIDs: streamingClickIDs,
            saveToMyPhotos: { _ in true },
            distributeByClick: { click in distribute[click] ?? [:] },
            armedStore: isolatedArmedStore())
    }

    private func awaitDistributeCache(_ model: LightTablePublishModel, clicks: [ClickID]) async {
        for _ in 0..<50 {
            if clicks.allSatisfy({ model.distributeCache[$0] != nil }) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func test_validBands_showsAllStreamingClicksWhenFrameNil() {
        let streamingA = UUID(), streamingB = UUID()
        let m = model(streamingClickIDs: [streamingA, streamingB])
        let bands = m.validBands(for: nil)
        let clickIDs = Set(bands.filter { !$0.isMyPhotos }.map(\.id))
        XCTAssertEqual(clickIDs, Set([streamingA, streamingB]))
        XCTAssertTrue(bands.contains { $0.isMyPhotos })
    }

    func test_validBands_usesStreamingClicksNotProvenance() async {
        let streamingA = UUID(), streamingB = UUID()
        let provenanceOnly = UUID()
        let m = model(streamingClickIDs: [streamingA, streamingB])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [provenanceOnly],
                                    faces: [])
        m.setCurrentFrame(frame)

        let bandIDs = Set(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id))
        XCTAssertEqual(bandIDs, [streamingA, streamingB])
    }

    func test_isZeroClick_whenNoStreamingDestinations() {
        let m = model(streamingClickIDs: [])
        XCTAssertTrue(m.isZeroClick(nil))
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [UUID()], faces: [])
        XCTAssertTrue(m.isZeroClick(frame))
    }

    func test_coverage_countsFacesForNonContributingStreamingClick() async {
        let streaming = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [streaming], distribute: [streaming: [person: true]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [],
                                    faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [streaming])

        XCTAssertEqual(m.coverage(of: frame, in: streaming), 1)
        XCTAssertEqual(m.subjectIDs(of: frame, in: streaming), [person])
    }

    func test_validBands_liveStreamsPromoteAboveCoverageSortedNonLiveRows() async {
        let liveZero = UUID(), nonLiveHigh = UUID(), nonLiveLow = UUID()
        let pLow = UUID(), pHighA = UUID(), pHighB = UUID()
        let m = model(streamingClickIDs: [nonLiveLow, liveZero, nonLiveHigh],
                      distribute: [
                        liveZero: [:],
                        nonLiveLow: [pLow: true],
                        nonLiveHigh: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [nonLiveLow, liveZero, nonLiveHigh],
                                    faces: [face(personID: pLow), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [nonLiveLow, liveZero, nonLiveHigh])
        m.toggleArm(liveZero, for: frame)

        let clickBands = m.validBands(for: frame).filter { !$0.isMyPhotos }
        XCTAssertEqual(clickBands.map(\.id), [liveZero, nonLiveHigh, nonLiveLow])
    }

    func test_validBands_turningLiveOffDropsStreamBackIntoCoverageOrder() async {
        let first = UUID(), liveThenOff = UUID(), high = UUID()
        let pFirst = UUID(), pHighA = UUID(), pHighB = UUID()
        let m = model(streamingClickIDs: [first, liveThenOff, high],
                      distribute: [
                        first: [pFirst: true],
                        liveThenOff: [:],
                        high: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [first, liveThenOff, high],
                                    faces: [face(personID: pFirst), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [first, liveThenOff, high])

        m.toggleArm(liveThenOff, for: frame)
        XCTAssertEqual(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id),
                       [liveThenOff, high, first])

        m.toggleArm(liveThenOff, for: frame)
        XCTAssertEqual(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id),
                       [high, first, liveThenOff])
    }

    func test_validBands_liveMyPhotosPromotesAboveCoverageSortedNonLiveRows() async {
        let high = UUID(), low = UUID()
        let pHighA = UUID(), pHighB = UUID(), pLow = UUID()
        let m = model(streamingClickIDs: [low, high],
                      distribute: [
                        low: [pLow: true],
                        high: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [low, high],
                                    faces: [face(personID: pLow), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [low, high])

        m.toggleArm(m.myPhotosID, for: frame)

        XCTAssertEqual(m.validBands(for: frame).map(\.id), [m.myPhotosID, high, low])
    }

    func test_validBands_turningMyPhotosLiveOffDemotesAfterCoverageSortedRows() async {
        let high = UUID(), low = UUID()
        let pHighA = UUID(), pHighB = UUID(), pLow = UUID()
        let m = model(streamingClickIDs: [low, high],
                      distribute: [
                        low: [pLow: true],
                        high: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [low, high],
                                    faces: [face(personID: pLow), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [low, high])

        m.toggleArm(m.myPhotosID, for: frame)
        XCTAssertEqual(m.validBands(for: frame).map(\.id), [m.myPhotosID, high, low])

        m.toggleArm(m.myPhotosID, for: frame)
        XCTAssertEqual(m.validBands(for: frame).map(\.id), [high, low, m.myPhotosID])
    }

    func test_isZeroClick_hidesFamilyStreamingOnly() {
        let family = UUID()
        let m = model(streamingClickIDs: [family], isFamilyClick: { $0 == family })
        XCTAssertTrue(m.isZeroClick(nil))
    }

    func test_updateStreamingDestinations_addsAndRemovesBands() async {
        let clickA = UUID(), clickB = UUID()
        let m = model(streamingClickIDs: [clickA])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        m.toggleArm(clickA, for: frame)
        XCTAssertTrue(m.isArmed(clickA))

        m.updateStreamingDestinations([clickB])
        let bandIDs = Set(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id))
        XCTAssertEqual(bandIDs, [clickB])
        XCTAssertFalse(m.isArmed(clickA))
    }

    // MARK: - the fit-to-content panel's default set (spec: light-table-streams-panel-fit-to-content-spec.md)
    //
    // `isCandidate` was declared and called from NOWHERE until the STREAMS panel started fitting its content.
    // It is now the predicate that decides which un-armed Clicks appear at the panel's small stop, which puts it
    // on the same surface as the armed set — the one a flick publishes into. Hence these tests.

    func test_isCandidate_unarmedClickWithFacesInThisPhoto() async {
        let candidate = UUID(), empty = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [candidate, empty],
                      distribute: [candidate: [person: true], empty: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [candidate, empty])

        let bands = m.validBands(for: frame)
        let candidateBand = bands.first { $0.id == candidate }!
        let emptyBand = bands.first { $0.id == empty }!
        let photosBand = bands.first { $0.isMyPhotos }!

        XCTAssertTrue(m.isCandidate(candidateBand, frame: frame))
        XCTAssertFalse(m.isCandidate(emptyBand, frame: frame), "no faces for this Click in this photo")
        XCTAssertFalse(m.isCandidate(photosBand, frame: frame), "My Photos is a save, not a recognition target")
        XCTAssertFalse(m.isCandidate(candidateBand, frame: nil), "no photo, no candidacy")
    }

    /// ARMED IS NOT CANDIDATE. The two predicates partition the set the panel shows — armed rows come in through
    /// the armed branch — and this is also the line that keeps `isCandidate` distinct from the chip's GREEN
    /// coverage colour, which fires on `coverage > 0` alone and so covers armed chips too (INV-2 freezes that).
    func test_isCandidate_isFalseOnceTheClickIsArmed() async {
        let click = UUID(), person = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [person: true]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [click])
        XCTAssertTrue(m.isCandidate(m.validBands(for: frame).first { $0.id == click }!, frame: frame))

        m.toggleArm(click, for: frame)
        XCTAssertFalse(m.isCandidate(m.validBands(for: frame).first { $0.id == click }!, frame: frame))
    }

    /// The default set is LIVE + CANDIDATES + MY PHOTOS, and nothing else. The un-armed Click with no faces in
    /// this photo is the row the small stop exists to leave out.
    func test_defaultBands_liveAndCandidatesAndMyPhotos_inValidBandsOrder() async {
        let armedEmpty = UUID(), candidate = UUID(), hidden = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [armedEmpty, candidate, hidden],
                      distribute: [armedEmpty: [:], candidate: [person: true], hidden: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [armedEmpty, candidate, hidden])
        m.toggleArm(armedEmpty, for: frame)

        // Armed first, then coverage-descending, then My Photos last while unarmed — the SAME order at both
        // stops; only the membership differs.
        XCTAssertEqual(m.validBands(for: frame).map(\.id),
                       [armedEmpty, candidate, hidden, m.myPhotosID])
        XCTAssertEqual(m.defaultBands(for: frame).map(\.id),
                       [armedEmpty, candidate, m.myPhotosID])
        XCTAssertEqual(m.hiddenBandCount(from: m.validBands(for: frame), frame: frame), 1)
    }

    /// AN ARMED DESTINATION IS NEVER LEFT OUT, even with zero faces in this photo — that is the whole
    /// no-fully-collapsed constraint. A flick publishes into the armed set, so an armed row the photographer
    /// cannot see is a photo they can send somewhere they are not looking.
    func test_defaultBands_alwaysCarriesEveryArmedDestination() async {
        let armedEmpty = UUID(), other = UUID()
        let m = model(streamingClickIDs: [armedEmpty, other], distribute: [armedEmpty: [:], other: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [armedEmpty, other])
        m.toggleArm(armedEmpty, for: frame)
        m.toggleArm(m.myPhotosID, for: frame)

        let shown = Set(m.defaultBands(for: frame).map(\.id))
        XCTAssertTrue(shown.contains(armedEmpty))
        XCTAssertTrue(shown.contains(m.myPhotosID))
        XCTAssertFalse(shown.contains(other))
    }

    /// The handle's GREYED, inert state: nothing is hidden, so there is nothing for it to reveal. This is the
    /// count that must not be rendered as "0 more".
    func test_hiddenBandCount_isZeroWhenTheSmallStopAlreadyHoldsEverything() async {
        let armed = UUID(), candidate = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [armed, candidate],
                      distribute: [armed: [:], candidate: [person: true]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [armed, candidate])
        m.toggleArm(armed, for: frame)

        XCTAssertEqual(m.hiddenBandCount(from: m.validBands(for: frame), frame: frame), 0)
        XCTAssertEqual(m.defaultBands(for: frame).count, m.validBands(for: frame).count)
    }

    /// NOT STICKY IS SAFE BECAUSE ARMING IS DURABLE. Expansion is dropped on every page turn; what the
    /// photographer went looking for when they expanded — an arm — survives the page, the surface exit and the
    /// relaunch (INV-1 / K28). This is the invariant that lets the panel throw the tall state away.
    func test_arming_survivesPaging_soExpansionDoesNotNeedTo() async {
        let click = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [:]])
        let first = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        let next = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        m.setCurrentFrame(first)
        await awaitDistributeCache(m, clicks: [click])
        m.toggleArm(click, for: first)

        m.setCurrentFrame(next)
        XCTAssertTrue(m.isArmed(click))
        XCTAssertTrue(m.defaultBands(for: next).contains { $0.id == click })
    }

    // MARK: - the two empty states say different things

    func test_isNothingLive_whenClicksExistButNoneIsArmed() async {
        let click = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [click])

        XCTAssertTrue(m.isNothingLive(frame))
        XCTAssertFalse(m.isZeroClick(frame))

        m.toggleArm(click, for: frame)
        XCTAssertFalse(m.isNothingLive(frame))
    }

    /// Arming My Photos alone is still something live — the panel has a destination to show, so the
    /// "choose a Click" nudge would be wrong.
    func test_isNothingLive_isFalseWhenOnlyMyPhotosIsArmed() async {
        let click = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [click])
        m.toggleArm(m.myPhotosID, for: frame)
        XCTAssertFalse(m.isNothingLive(frame))
    }

    /// The two states are separate and stay separate. Zero-Click never reads as nothing-live, because
    /// "choose a Click" is nonsense when there is no Click to choose.
    func test_isNothingLive_isFalseInTheZeroClickState() {
        let m = model(streamingClickIDs: [])
        XCTAssertTrue(m.isZeroClick(nil))
        XCTAssertFalse(m.isNothingLive(nil))
    }

    func test_failurePresentation_offlineURLError() {
        let offline = URLError(.notConnectedToInternet)
        let copy = LightTablePublishModel.failurePresentation(for: offline,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "No connection")
        XCTAssertTrue(copy.message.contains("offline") || copy.message.contains("Airplane Mode"))
        XCTAssertEqual(copy.shortSummary, "no connection")
    }

    func test_failurePresentation_networkConnectionLost() {
        let lost = URLError(.networkConnectionLost)
        let copy = LightTablePublishModel.failurePresentation(for: lost,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "No connection")
        XCTAssertTrue(copy.message.contains("internet"))
    }

    func test_failurePresentation_timedOut() {
        let timedOut = URLError(.timedOut)
        let copy = LightTablePublishModel.failurePresentation(for: timedOut,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "Connection timed out")
        XCTAssertTrue(copy.message.contains("too long"))
    }

    func test_failurePresentation_staleGroupKey() {
        let copy = LightTablePublishModel.failurePresentation(for: StreamRelayError.staleGroupKeyVersion,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "Click key out of date")
        XCTAssertTrue(copy.message.contains("encryption key"))
    }

    func test_failurePresentation_unwrapsUnderlyingURLError() {
        let wrapped = NSError(domain: "test", code: 1,
                              userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        let copy = LightTablePublishModel.failurePresentation(for: wrapped,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "No connection")
    }

    func test_failurePresentation_myPhotosSaveFailed() {
        let copy = LightTablePublishModel.failurePresentation(for: nil,
                                                              destination: "My Photos",
                                                              isMyPhotos: true,
                                                              myPhotosSaveFailed: true)
        XCTAssertEqual(copy.title, "Couldn't save to My Photos")
        XCTAssertTrue(copy.message.contains("Nothing was saved"))
    }

    // MARK: - C29: the bands the rack draws, end to end from one roster pass
    //
    // The two inputs `validBands` composes — `streamingClickIDs` (the destinations) and `isFamilyClick` (the
    // suppression) — are both filled from ONE `BackendRosterProvider` snapshot in production. Wiring them the
    // same way here is what catches a filter that is right in isolation and wrong in combination: the
    // provider's own tests pin each field, and these pin what the rack does with the pair.

    /// A 2048-byte template blob. The provider must reach `.ready` for the snapshot to carry BOTH
    /// `streamingClickIDs` and `familyClickIDs`, and `.ready` needs at least one reconstructable person.
    private func templateBlob() -> Data {
        try! Embedding(values: (0..<Embedding.dimension).map { Float($0 % 5) + 1 }).blob
    }

    /// The publish model wired as the app wires it: destinations AND family suppression both read off one
    /// roster pass over `rows`. No premises, so every entitled Click applies.
    private func modelFromRoster(_ rows: [MyClickRow]) async -> LightTablePublishModel {
        let perClick = Dictionary(uniqueKeysWithValues: rows.map {
            ($0.clickID, Result<[UUID: [Data]], Error>.success([UUID(): [templateBlob()]]))
        })
        let snapshot = await BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: UUID()),
            crypto: FakeDecrypt(perClick: perClick),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships(rows),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:])).currentRoster()
        let familyIDs = snapshot.familyClickIDs
        return LightTablePublishModel(
            relay: NonPublishingRelay(),
            clickName: { id in "Click-\(id.uuidString.prefix(4))" },
            isFamilyClick: { familyIDs.contains($0) },
            streamingClickIDs: snapshot.streamingClickIDs,
            saveToMyPhotos: { _ in true },
            armedStore: isolatedArmedStore())
    }

    private func clickBandIDs(_ m: LightTablePublishModel) -> Set<UUID> {
        Set(m.validBands(for: nil).filter { !$0.isMyPhotos }.map(\.id))
    }

    /// THE DEFECT: a streaming Click the account has no `can_capture` in never becomes a band. The server
    /// refuses every publish into it, so offering it could only ever end in a failed flick.
    func test_validBands_excludesStreamingClickWithoutCaptureRight() async {
        let capturable = UUID(), revoked = UUID()
        let m = await modelFromRoster([
            clickRow(capturable, name: "Class 3B", canCapture: true, streamingEnabled: true),
            clickRow(revoked, name: "Swim squad", canCapture: false, streamingEnabled: true),
        ])
        XCTAssertEqual(clickBandIDs(m), [capturable])
        XCTAssertFalse(m.isZeroClick(nil))
    }

    /// The same Click WITH the capture right is a band — the exclusion above is the `can_capture` predicate
    /// doing its job, not the row being unreachable for some other reason.
    func test_validBands_includesStreamingClickWithCaptureRight() async {
        let capturable = UUID(), other = UUID()
        let m = await modelFromRoster([
            clickRow(capturable, name: "Class 3B", canCapture: true, streamingEnabled: true),
            clickRow(other, name: "Swim squad", canCapture: true, streamingEnabled: true),
        ])
        XCTAssertEqual(clickBandIDs(m), [capturable, other])
    }

    /// FAMILY SUPPRESSION HOLDS BOTH WAYS. The family Click is never a band, whether or not the account still
    /// holds capture in it — `familyClickIDs` is derived over every active membership, so losing the capture
    /// right cannot quietly un-suppress the family band.
    func test_validBands_familySuppressed_regardlessOfCaptureRight() async {
        let family = UUID(), peer = UUID()
        for familyCanCapture in [true, false] {
            let m = await modelFromRoster([
                clickRow(family, name: "My family", canCapture: familyCanCapture,
                         category: .family, streamingEnabled: true),
                clickRow(peer, name: "Class 3B", canCapture: true, streamingEnabled: true),
            ])
            XCTAssertEqual(clickBandIDs(m), [peer],
                           "family suppressed with canCapture == \(familyCanCapture)")
        }
    }

    /// No capture right ANYWHERE ⇒ no destinations ⇒ the rack's honest zero-Click state, not a rack full of
    /// bands that would each refuse a flick.
    func test_validBands_zeroClickWhenNoCaptureRightAnywhere() async {
        let m = await modelFromRoster([
            clickRow(UUID(), name: "Class 3B", canCapture: false, streamingEnabled: true),
            clickRow(UUID(), name: "Swim squad", canCapture: false, streamingEnabled: true),
        ])
        XCTAssertTrue(clickBandIDs(m).isEmpty)
        XCTAssertTrue(m.isZeroClick(nil))
    }

    // MARK: - C29: the publish-rejection classification + the copy it drives

    /// The publish RPC's `can_capture` raise is NOT "not a member" — the caller is still an active member and
    /// has only lost the photographer right. It classifies `.forbidden`, whose copy resolves the honest
    /// per-Click cause. Pinned because the previous `.notAMember` mapping produced a card that contradicted
    /// itself ("Not a member" over a body about photographer rights).
    func test_classifyPublishError_lacksCanCapture_isForbiddenNotNotAMember() {
        let classified = SupabaseStreamRelayApiClient.classifyPublishError(
            sqlState: .insufficientPrivilege,
            text: "publish_stream_blob: caller lacks can_capture in click 0000")
        XCTAssertEqual(classified, .forbidden)
    }

    /// Streaming-off classifies `.forbidden` too, matching what the sibling upload gate already delivers for
    /// the identical condition (its bare boolean becomes a 403 → `.forbidden`).
    func test_classifyPublishError_streamingDisabled_isForbidden() {
        let classified = SupabaseStreamRelayApiClient.classifyPublishError(
            sqlState: .insufficientPrivilege,
            text: "publish_stream_blob: streaming is not enabled for click 0000")
        XCTAssertEqual(classified, .forbidden)
    }

    /// Genuine non-membership still classifies `.notAMember` — the case whose copy now says only that.
    func test_classifyPublishError_notAnActiveMember_staysNotAMember() {
        let classified = SupabaseStreamRelayApiClient.classifyPublishError(
            sqlState: .insufficientPrivilege,
            text: "publish_stream_blob: caller is not an active member of click 0000")
        XCTAssertEqual(classified, .notAMember)
    }

    /// The stale-group-key race outranks the authz checks — a retryable key rotation must not be reported as
    /// an authorization problem just because its message happens to travel with one.
    func test_classifyPublishError_staleGroupKeyWinsOverAuthz() {
        let classified = SupabaseStreamRelayApiClient.classifyPublishError(
            sqlState: .serializationFailure,
            text: "publish_stream_blob: expected group key version is not current; re-sync")
        XCTAssertEqual(classified, .staleGroupKeyVersion)
    }

    /// An unrecognised error is NOT classified — it rethrows verbatim (fail loud, never a wrong map).
    func test_classifyPublishError_unrecognised_isNil() {
        XCTAssertNil(SupabaseStreamRelayApiClient.classifyPublishError(
            sqlState: nil, text: "the network went away"))
    }

    // MARK: - The UPLOAD gate's 403 body, which is the one a lapsed photographer actually hits
    //
    // `authorize_stream_upload` runs inside `sealAndUpload`, i.e. BEFORE `publish_stream_blob`, so on the
    // real byte path the copy the user reads is decided here and not by `classifyPublishError`. The gate
    // raises 42501 with the stable `licence_lapsed` token, the edge fn maps that to a 403 carrying the
    // raised message, and `requestUploadSlot` reads it off the response body — the body it used to discard.

    /// The 403 body carrying the gate's token classifies `.licenceLapsed`, so the honest "your free trial
    /// ended" copy fires instead of the generic "you're not allowed to publish".
    func test_uploadSlotForbidden_withLicenceToken_isLicenceLapsed() {
        let body = Data(#"{"error":"not_authorized","detail":"authorize_stream_upload: licence_lapsed — no licence covers publishing in click 0000 — the free trial you got at signup has ended, and sending photos needs a paid photographer seat."}"#.utf8)
        XCTAssertEqual(SupabaseStreamRelayApiClient.uploadSlotForbiddenError(body: body), .licenceLapsed)
    }

    /// An eligibility 403 — the gate's bare `false`, which the edge fn still turns into its own body —
    /// stays `.forbidden`, whose copy resolves the honest per-Click cause from `ClickNameCache`.
    func test_uploadSlotForbidden_eligibilityRefusal_staysForbidden() {
        let body = Data(#"{"error":"not authorized to upload to this click"}"#.utf8)
        XCTAssertEqual(SupabaseStreamRelayApiClient.uploadSlotForbiddenError(body: body), .forbidden)
    }

    /// An empty or unreadable body falls to `.forbidden`, never to a claim about the user's wallet we
    /// cannot support. Fail to the vague-but-true case, not the specific-and-possibly-false one.
    func test_uploadSlotForbidden_emptyBody_staysForbidden() {
        XCTAssertEqual(SupabaseStreamRelayApiClient.uploadSlotForbiddenError(body: Data()), .forbidden)
    }

    /// `.notAMember`'s copy is about MEMBERSHIP only. It used to claim "You're no longer a photographer",
    /// which was the wrong cause for every error that still maps here.
    func test_failurePresentation_notAMember_saysMembershipNotPhotographer() {
        let copy = LightTablePublishModel.failurePresentation(for: StreamRelayError.notAMember,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false,
                                                              clickID: UUID())
        XCTAssertEqual(copy.title, "Not a member")
        XCTAssertTrue(copy.message.contains("not an active member of Class 3B"), copy.message)
        XCTAssertFalse(copy.message.lowercased().contains("photographer"), copy.message)
    }

    // MARK: - A77: the refusal copy names the ROLE, and never denies the membership

    /// The `.forbidden` / lost-`can_capture` refusal must draw the distinction it exists for: the account IS a
    /// member of this Click and is NOT one of its photographers. Two separate regressions are pinned here —
    /// the banned internal word ("capture"/"capturer", house rule: PHOTOGRAPHER in user copy), and any form of
    /// "not a member", which is the one claim this card must never make.
    func test_failurePresentation_lostPhotographerRight_saysRoleNotMembership() {
        let click = UUID()
        let copy = LightTablePublishModel.failurePresentation(
            for: StreamRelayError.forbidden,
            destination: "Greenfield 3B",
            isMyPhotos: false,
            clickID: click,
            clickRows: [clickRow(click, name: "Greenfield 3B", canCapture: false, streamingEnabled: true)])
        XCTAssertEqual(copy.title, "Not a photographer here")
        XCTAssertEqual(copy.message,
                       "You're in Greenfield 3B, but you're not one of its photographers — so photos can't go there from you.")
        for text in [copy.title, copy.message, copy.shortSummary] {
            XCTAssertFalse(text.lowercased().contains("captur"),
                           "user copy must never carry the internal word: \(text)")
            XCTAssertFalse(text.lowercased().contains("not a member"), text)
            XCTAssertFalse(text.lowercased().contains("not an active member"), text)
        }
        XCTAssertTrue(copy.shortSummary.contains("photographers"), copy.shortSummary)
    }

    /// The streaming-off arm of the same `.forbidden` classification is untouched by A77 — pinned so the
    /// row lookup above cannot be "fixed" into answering the wrong cause.
    func test_failurePresentation_forbiddenWithStreamingOff_stillSaysStreamingOff() {
        let click = UUID()
        let copy = LightTablePublishModel.failurePresentation(
            for: StreamRelayError.forbidden,
            destination: "Greenfield 3B",
            isMyPhotos: false,
            clickID: click,
            clickRows: [clickRow(click, name: "Greenfield 3B", canCapture: false, streamingEnabled: false)])
        XCTAssertEqual(copy.title, "Streaming is off")
    }

    // MARK: - A80: the publish says a clip's sound is going with it

    /// A flick that really dispatches a sound-bearing clip raises the honesty line. The line has to arrive at
    /// PUBLISH, not only at capture: at capture you are recording a room; here you are sending other people's
    /// voices to other people's phones.
    func test_flickPublish_soundBearingClip_saysSoundTravelsWithIt() {
        let click = UUID()
        let m = model(streamingClickIDs: [click])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                    isVideo: true)
        m.clipHasAudio = { _ in true }
        m.setCurrentFrame(frame)
        m.toggleArm(click, for: frame)

        XCTAssertTrue(m.flickPublish(frame), "precondition: the flick must actually dispatch")
        XCTAssertEqual(m.soundNotice, PublishSoundNotice.line)
    }

    /// A80 (repair) — THE SOUND LINE DOES NOT SHARE A SLOT WITH THE DELIVERY CONFIRMATION.
    ///
    /// `flash` is cancel-and-replace on ONE property, and the next thing to arrive after a publish starts is
    /// that publish's own confirmation: "Saved to My Photos" fires on a fixed 2.25-second timer, inside the
    /// 2.4-second dwell, every single time; a stream confirmation fires on the server ack with no floor at all.
    /// So the sentence about other people's voices leaving the phone was the one being cut short. Two
    /// statements about the same moment need two slots.
    func test_flickPublish_theDeliveryConfirmation_cannotCutTheSoundLineShort() {
        let click = UUID()
        let m = model(streamingClickIDs: [click])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                    isVideo: true)
        m.clipHasAudio = { _ in true }
        m.setCurrentFrame(frame)
        m.toggleArm(click, for: frame)
        XCTAssertTrue(m.flickPublish(frame))
        XCTAssertEqual(m.soundNotice, PublishSoundNotice.line, "precondition: the line is up")

        // Exactly what a delivery confirmation does when it lands.
        m.flash("Saved to My Photos")

        XCTAssertEqual(m.soundNotice, PublishSoundNotice.line,
                       "the confirmation took the sound line's slot — on the My Photos path that happened on "
                       + "every publish, 0.15s before the line's own dwell was up")
        XCTAssertEqual(m.status, "Saved to My Photos", "and the confirmation must still be said")
    }

    /// A80 (repair) — A RETRY IS A PUBLISH. It re-dispatches the same sealed bytes with the same audio track,
    /// so the contract's "every time you publish such a clip" was false on the one route a photographer reaches
    /// by pressing something twice.
    func test_retryPresentedFailure_saysTheSoundLineToo() {
        let click = UUID()
        let m = model(streamingClickIDs: [click])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                    isVideo: true)
        m.clipHasAudio = { _ in true }
        m.setCurrentFrame(frame)
        m.presentedFailure = LightTablePublishFailureDetail(
            glyphID: UUID(), frameID: frame.id, bandID: click, destinationName: "Greenfield 3B",
            isMyPhotos: false, title: "Couldn't publish", message: "Try again",
            technicalDetail: nil, shortSummary: "Couldn't publish")

        m.retryPresentedFailure(frame: frame)

        XCTAssertEqual(m.soundNotice, PublishSoundNotice.line,
                       "a retry sends the same clip with the same voices and must say so")
    }

    /// AND EVERY TIME. Carl rejected show-it-once outright — "you were told once, months ago" is a consent
    /// claim this product does not make — so a second publish of the same clip says it again.
    func test_flickPublish_saysItOnEveryPublishNotJustTheFirst() {
        let click = UUID()
        let m = model(streamingClickIDs: [click])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                    isVideo: true)
        m.clipHasAudio = { _ in true }
        m.setCurrentFrame(frame)
        m.toggleArm(click, for: frame)

        XCTAssertTrue(m.flickPublish(frame))
        m.soundNotice = nil                 // as the banner's dwell would leave it
        XCTAssertTrue(m.flickPublish(frame))
        XCTAssertEqual(m.soundNotice, PublishSoundNotice.line,
                       "a second publish of the same clip says it again")
    }

    /// A muted clip is silent about being silent, and so is a photo. Saying it here would tell a parent who
    /// muted the microphone something false about their own recording.
    func test_flickPublish_mutedClipOrPhoto_saysNothing() {
        let cases: [(hasAudio: Bool?, isVideo: Bool, what: String)] = [
            (false, true, "a muted clip"),
            (true, false, "a photo, whatever the probe answered"),
            (nil, false, "a photo with no probe at all"),
        ]
        for c in cases {
            let click = UUID()
            let m = model(streamingClickIDs: [click])
            let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                        isVideo: c.isVideo)
            m.clipHasAudio = { _ in c.hasAudio }
            m.setCurrentFrame(frame)
            m.toggleArm(click, for: frame)

            XCTAssertTrue(m.flickPublish(frame))
            XCTAssertNil(m.soundNotice, "\(c.what) must say nothing")
        }
    }

    /// A80 (repair) — AND A CLIP WE COULD NOT CHECK SAYS SO. The probe is a tri-state and the third answer used
    /// to publish in silence: a clip whose playback surfaces were torn down (which is what viewing a destination
    /// lens does, and that is exactly when somebody publishes) went out with its voices and nothing was said.
    func test_flickPublish_unresolvedProbe_namesTheUncertainty() {
        let click = UUID()
        let m = model(streamingClickIDs: [click])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                    isVideo: true)
        m.clipHasAudio = { _ in nil }
        m.setCurrentFrame(frame)
        m.toggleArm(click, for: frame)

        XCTAssertTrue(m.flickPublish(frame))
        XCTAssertEqual(m.soundNotice, PublishSoundNotice.uncertainLine,
                       "silence here is a sound-bearing clip leaving the phone with nothing said about it")
    }

    /// A REJECTED flick keeps its own caption. The sound line fires only on a publish that really dispatched —
    /// otherwise it would steal the one banner slot from the message telling the user why nothing happened.
    func test_flickPublish_rejected_keepsTheRejectionCaptionNotTheSoundLine() {
        let m = model(streamingClickIDs: [])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        m.clipHasAudio = { _ in true }
        m.setCurrentFrame(frame)

        XCTAssertFalse(m.flickPublish(frame), "precondition: nothing armed, so nothing dispatches")
        XCTAssertNil(m.soundNotice, "nothing was published, so there is nothing to be honest about")
        XCTAssertEqual(m.status, "Pick a stream to publish to")
    }

    /// No row for this Click (stale / missing `list_my_clicks`) still falls through to the vague-but-true
    /// "Not allowed" — never a guessed claim about the account's membership or its role.
    func test_failurePresentation_forbiddenWithNoRow_staysGeneric() {
        let copy = LightTablePublishModel.failurePresentation(
            for: StreamRelayError.forbidden,
            destination: "Greenfield 3B",
            isMyPhotos: false,
            clickID: UUID(),
            clickRows: [])
        XCTAssertEqual(copy.title, "Not allowed")
        XCTAssertFalse(copy.message.lowercased().contains("captur"), copy.message)
    }

    // MARK: - A9x: THE LEAK BOUNDARY at the model — a clip being re-developed cannot go out

    private static let developingCaption = "Still developing — this one can go out when it's done"

    /// A frame that is armed and otherwise perfectly publishable, so the only thing standing between it and a
    /// dispatch is the boundary under test.
    private func armedVideoFrame(on m: LightTablePublishModel, click: UUID) -> LightTableFrame {
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                    isVideo: true)
        m.clipHasAudio = { _ in true }
        m.setCurrentFrame(frame)
        m.toggleArm(click, for: frame)
        return frame
    }

    /// THE DEFECT. A rule tightening marks a finished clip as owing a fresh develop, and until that lands the
    /// bytes on disk are the OLD, looser-rule render — the very picture the tightening exists to correct. The
    /// gesture gate stops the flick, but the model is a second, independent refusal: publishing is reachable
    /// from surfaces the drag gesture never touches.
    func test_flickPublish_refusesAClipStillDeveloping() {
        let click = UUID()
        let m = model(streamingClickIDs: [click])
        let frame = armedVideoFrame(on: m, click: click)
        m.isDeveloping = { _ in true }
        let pulseBefore = m.rejectionPulse

        XCTAssertFalse(m.flickPublish(frame), "an armed destination is not enough while the render is stale")

        XCTAssertEqual(m.rejectionPulse, pulseBefore + 1,
                       "fail LOUD, once — the view's bounce reads this pulse, and a silent no-op is forbidden")
        XCTAssertEqual(m.status, Self.developingCaption, "and it says WHY, in the founder voice")
        XCTAssertNil(m.teleport, "nothing dispatched: no photo drained into a lane")
        XCTAssertTrue(m.flowing.isEmpty, "and no glyph left the plate for any destination")
        XCTAssertNil(m.soundNotice, "nothing was published, so there is nothing to be honest about")

        // THE CONTROL: the identical arming on a model whose host says the render is current does dispatch —
        // so the refusal above is the boundary, not a broken fixture.
        let control = model(streamingClickIDs: [click])
        let controlFrame = armedVideoFrame(on: control, click: click)
        XCTAssertTrue(control.flickPublish(controlFrame))
    }

    /// THE RETRY SHEET IS A PUBLISH ROUTE THE GESTURE NEVER TOUCHES — a button the photographer presses after
    /// a failure, which re-dispatches the same sealed bytes. It refuses on the same boundary, and DELIBERATELY
    /// leaves the sheet up: clearing it would dead-end the photographer on a button that silently did nothing.
    func test_retryPresentedFailure_refusesAClipStillDeveloping_andKeepsTheSheetUp() {
        let click = UUID()
        let m = model(streamingClickIDs: [click])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [],
                                    isVideo: true)
        m.clipHasAudio = { _ in true }
        m.isDeveloping = { _ in true }
        m.setCurrentFrame(frame)
        m.presentedFailure = LightTablePublishFailureDetail(
            glyphID: UUID(), frameID: frame.id, bandID: click, destinationName: "Greenfield 3B",
            isMyPhotos: false, title: "Couldn't publish", message: "Try again",
            technicalDetail: nil, shortSummary: "Couldn't publish")
        let pulseBefore = m.rejectionPulse

        m.retryPresentedFailure(frame: frame)

        XCTAssertEqual(m.rejectionPulse, pulseBefore + 1)
        XCTAssertEqual(m.status, Self.developingCaption)
        XCTAssertNotNil(m.presentedFailure,
                        "the sheet must stay up saying why — a retry that clears itself and does nothing is "
                        + "the silent no-op the brief forbids")
        XCTAssertNil(m.teleport, "nothing dispatched")
        XCTAssertTrue(m.flowing.isEmpty)
        XCTAssertNil(m.soundNotice, "and a refused retry is not a publish, so the sound line stays down")
    }

    /// The store's refusal has to arrive at the photographer as a sentence, not a raw enum printed through the
    /// generic "Publish to X failed — <summary>" line.
    func test_failurePresentation_renderCatchUpInFlight_saysStillDeveloping() {
        let copy = LightTablePublishModel.failurePresentation(
            for: StoreError.renderCatchUpInFlight(UUID()),
            destination: "Greenfield 3B",
            isMyPhotos: false,
            clickID: UUID(),
            clickRows: [])
        XCTAssertEqual(copy.title, "Still developing")
        XCTAssertEqual(copy.shortSummary, "still developing")
        XCTAssertNil(copy.technicalDetail)
        XCTAssertFalse(copy.message.lowercased().contains("error"), copy.message)
        XCTAssertFalse(copy.message.contains("renderCatchUpInFlight"), copy.message)
    }
}

@MainActor
private final class NonPublishingRelay: StreamRelayApiClient {
    func listAllStreams(side: StreamSide) async throws -> [StreamEntry] { [] }
    func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage {
        StreamPage(entries: [], waitingCount: 0, nextCursor: nil, entitlementGated: false)
    }
    func subscribedClicks() async throws -> [StreamClick] { [] }
    func lightTableCaptures() async throws -> [StreamCapture] { [] }
    func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID? = nil) async throws -> StreamBlobCiphertextRef {
        throw StreamRelayError.malformedResponse
    }
    func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                           onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws { throw StreamRelayError.malformedResponse }
    func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws { throw StreamRelayError.malformedResponse }
    func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture, expectedVersion: Int) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef { throw StreamRelayError.malformedResponse }
    func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws { throw StreamRelayError.malformedResponse }
    func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws { throw StreamRelayError.malformedResponse }
    func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws { throw StreamRelayError.malformedResponse }
    func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus {
        throw StreamRelayError.malformedResponse
    }
}
