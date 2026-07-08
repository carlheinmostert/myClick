import XCTest
import CoreGraphics
@testable import MyClick

/// The build-1518 lens-ledger fix: a recognised face's person identity is DURABLE.
///
/// The on-device decision ledger (`lens-decisions.jsonl`, build 1518) showed destination-lens resolves whose
/// faces carried `match:true` + resolved names ("Carl", "Lauren") but `personID == nil` — so the fail-closed
/// verdict rule obscured KNOWN members (reason "id?", mem "absent"), per photo, persistently. Root cause:
/// the identify/unblur paths never stamped the roster id they were handed, and pre-c7ae3a5a sidecars carry
/// named matches with no id by schema. These tests pin the two hydration passes (roster fill + last-known-good
/// merge), the session heal on load, the identify stamp, and — the regression the ledger was built to catch —
/// that a face-set rewrite can no longer hand the lens resolver an id-less snapshot for a known member.
@MainActor
final class FaceIdentityHydrationTests: XCTestCase {

    private let carl = UUID()
    private let lauren = UUID()
    private var roster: [(id: UUID, name: String)] { [(id: carl, name: "Carl"), (id: lauren, name: "Lauren")] }

    private func face(rect: CGRect = CGRect(x: 1, y: 1, width: 4, height: 4),
                      isMatch: Bool = true, isHidden: Bool = false,
                      name: String? = nil, personID: UUID? = nil,
                      id: UUID = UUID(), source: String = "detected") -> FaceRecord {
        FaceRecord(id: id, rect: rect, isMatch: isMatch, isHidden: isHidden,
                   source: source, shape: "rect", name: name, personID: personID)
    }

    // MARK: - hydrated(_:roster:) — roster fill

    func test_hydrated_fillsMissingID_forUniqueNamedMatch() {
        let faces = [face(name: "Carl"), face(name: "Lauren")]
        let out = FaceIdentityHydration.hydrated(faces, roster: roster)
        XCTAssertTrue(out.changed)
        XCTAssertEqual(out.faces[0].personID, carl)
        XCTAssertEqual(out.faces[1].personID, lauren)
    }

    func test_hydrated_neverOverwritesAKnownID() {
        // A face that already carries an id keeps it — even if the roster maps its name elsewhere.
        let other = UUID()
        let out = FaceIdentityHydration.hydrated([face(name: "Carl", personID: other)], roster: roster)
        XCTAssertFalse(out.changed)
        XCTAssertEqual(out.faces[0].personID, other)
    }

    func test_hydrated_ambiguousRosterName_fillsNothing_failClosed() {
        // Two roster members named alike: never guess between people — the face stays id-less (obscured).
        let twins = [(id: UUID(), name: "Carl"), (id: UUID(), name: "Carl")]
        let out = FaceIdentityHydration.hydrated([face(name: "Carl")], roster: twins)
        XCTAssertFalse(out.changed)
        XCTAssertNil(out.faces[0].personID)
    }

    func test_hydrated_genuineUnknowns_stayNil_failClosed() {
        let unknowns = [
            face(isMatch: false, name: nil),                              // stranger
            face(isMatch: false, isHidden: true, name: nil),              // fail-closed blur
            face(isMatch: false, isHidden: true, source: "manual"),       // manual mask
            face(name: "Nobody"),                                         // name the roster can't resolve
            face(name: ""),                                               // empty name
            face(isMatch: true, isHidden: true, name: "Carl"),            // hidden — not asserted as shown
        ]
        let out = FaceIdentityHydration.hydrated(unknowns, roster: roster)
        XCTAssertFalse(out.faces.contains { $0.personID != nil }, "no unknown may gain an identity")
    }

    func test_hydrated_isIdempotent() {
        let once = FaceIdentityHydration.hydrated([face(name: "Carl")], roster: roster)
        XCTAssertTrue(once.changed)
        let twice = FaceIdentityHydration.hydrated(once.faces, roster: roster)
        XCTAssertFalse(twice.changed)
        XCTAssertEqual(twice.faces, once.faces)
    }

    func test_hydrated_emptyRoster_isNoOp() {
        let out = FaceIdentityHydration.hydrated([face(name: "Carl")], roster: [])
        XCTAssertFalse(out.changed)
        XCTAssertNil(out.faces[0].personID)
    }

    // MARK: - mergingLastKnownGoodIdentity — the faces analogue of the distribute clobber fix

    func test_merge_restoresID_forSameFaceSameName() {
        let stable = UUID()
        let previous = [face(name: "Carl", personID: carl, id: stable)]
        let incoming = [face(name: "Carl", personID: nil, id: stable)]
        let out = FaceIdentityHydration.mergingLastKnownGoodIdentity(into: incoming, from: previous)
        XCTAssertEqual(out[0].personID, carl, "a rewrite must not drop a known id")
    }

    func test_merge_neverResurrectsAReblurredIdentity() {
        // The user re-blurred the face: `setHidden` cleared isMatch/name/personID. The incoming record is
        // NOT a match, so the merge must leave it identity-free — the user chose to stop asserting who it is.
        let stable = UUID()
        let previous = [face(name: "Carl", personID: carl, id: stable)]
        let incoming = [face(isMatch: true, isHidden: true, name: "Carl", id: stable),   // hidden — untouched
                        face(isMatch: false, isHidden: true, name: nil, id: stable)]     // setHidden shape
        let out = FaceIdentityHydration.mergingLastKnownGoodIdentity(into: incoming, from: previous)
        XCTAssertFalse(out.contains { $0.personID != nil })
    }

    func test_merge_brandNewFaceWithoutPrior_staysNil_failClosed() {
        let previous = [face(name: "Carl", personID: carl, id: UUID())]
        let incoming = [face(name: "Carl", personID: nil, id: UUID())]   // different face id — no prior
        let out = FaceIdentityHydration.mergingLastKnownGoodIdentity(into: incoming, from: previous)
        XCTAssertNil(out[0].personID)
    }

    func test_merge_differentName_doesNotInherit() {
        // The face is being re-asserted as someone else: only an exact identity continuation inherits.
        let stable = UUID()
        let previous = [face(name: "Carl", personID: carl, id: stable)]
        let incoming = [face(name: "Lauren", personID: nil, id: stable)]
        let out = FaceIdentityHydration.mergingLastKnownGoodIdentity(into: incoming, from: previous)
        XCTAssertNil(out[0].personID)
    }

    // MARK: - session heal on load (legacy / damaged sidecars) + persistence

    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("fih-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    func test_load_healsLegacyNamedMatch_andPersistsTheHeal() throws {
        // The exact ledger state: a persisted recognised face with a name but no personID (a legacy sidecar,
        // or a pre-fix identify). `load()` must hydrate it from the roster AND persist the heal, so the seal
        // path (which reads the STORE, not the session frames) agrees with the lens.
        let s = try store()
        let damaged = face(name: "Carl", personID: nil)
        let id = try s.putUndecided(original: img(64), render: img(64), faces: [damaged])

        let session = LightTableSession(store: s, rosterMembers: { self.roster })
        try session.load()
        XCTAssertEqual(session.visibleFrames.first { $0.id == id }?.faces.first?.personID, carl)

        // Reopened with an EMPTY roster: the id must come from DISK — proof the heal persisted.
        let reopened = LightTableSession(store: s)
        try reopened.load()
        XCTAssertEqual(reopened.visibleFrames.first { $0.id == id }?.faces.first?.personID, carl)
    }

    func test_load_leavesStrangersAndAmbiguousNamesUnhealed() throws {
        let s = try store()
        let stranger = face(isMatch: false, isHidden: true, name: nil)
        let ambiguous = face(name: "Carl")
        _ = try s.putUndecided(original: img(64), render: img(64), faces: [stranger, ambiguous])
        let twins = [(id: UUID(), name: "Carl"), (id: UUID(), name: "Carl")]
        let session = LightTableSession(store: s, rosterMembers: { twins })
        try session.load()
        XCTAssertFalse(session.visibleFrames.flatMap(\.faces).contains { $0.personID != nil })
    }

    // MARK: - the ledger regression: a face-set rewrite can't hand the lens an id-less snapshot

    func test_applyFaceFix_idLessSnapshot_neverReachesTheResolverInput() throws {
        // Repro of the diagnosed oscillation: the frame's faces carry ids; a face-fix persists a snapshot
        // whose ReviewFaces LOST the ids (same faces, same names). The resolver input (`frame.faces`) must
        // still carry the ids — last-known-good identity, exactly like the distribute-map fix — and the
        // engine key's facesFingerprint must be UNCHANGED (no verdict/render oscillation for an unchanged photo).
        let s = try store()
        let stableCarl = UUID(), stableLauren = UUID()
        let good = [face(name: "Carl", personID: carl, id: stableCarl),
                    face(rect: CGRect(x: 10, y: 10, width: 4, height: 4),
                         name: "Lauren", personID: lauren, id: stableLauren)]
        let id = try s.putUndecided(original: img(64), render: img(64), faces: good)
        let session = LightTableSession(store: s)   // roster EMPTY: only the merge can save the ids
        try session.load()

        let before = try XCTUnwrap(session.visibleFrames.first { $0.id == id }).faces
        XCTAssertEqual(before.compactMap(\.personID), [carl, lauren])

        // The id-less rewrite (what the pre-fix identify paths produced).
        let idLess = before.map(FaceBridge.face).map { f -> ReviewFace in
            var f = f; f.personID = nil; return f
        }
        try session.applyFaceFix(id: id, render: img(64), faces: idLess)

        let after = try XCTUnwrap(session.visibleFrames.first { $0.id == id }).faces
        XCTAssertEqual(after.compactMap(\.personID), [carl, lauren],
                       "known ids must survive an id-less rewrite (the ledger 'id?' regression)")

        // Fingerprint stability: the healed set fingerprints identically to the good set, so an unchanged
        // photo cannot oscillate lens keys / verdicts across the rewrite.
        let dest = UUID(); let style = ObscureStyle.factoryDefault
        let keyBefore = DestinationLensEngine.Key(photoID: id, destinationID: dest, style: style,
                                                  faces: before, distribute: [:], reviewed: img(64))
        let keyAfter = DestinationLensEngine.Key(photoID: id, destinationID: dest, style: style,
                                                 faces: after, distribute: [:], reviewed: img(64))
        XCTAssertEqual(keyBefore.facesFingerprint, keyAfter.facesFingerprint)

        // And the heal is PERSISTED (the seal path reads the store).
        let reopened = LightTableSession(store: s)
        try reopened.load()
        XCTAssertEqual(reopened.visibleFrames.first { $0.id == id }?.faces.compactMap(\.personID),
                       [carl, lauren])
    }

    func test_applyFaceFix_reblur_stillClearsIdentity_failClosed() throws {
        // The AH33 contract is untouched by the merge: re-blurring a recognised face clears its identity,
        // and the rewrite persists it identity-free (the user chose to stop asserting who it is).
        let s = try store()
        let stable = UUID()
        let good = [face(name: "Carl", personID: carl, id: stable)]
        let id = try s.putUndecided(original: img(64), render: img(64), faces: good)
        let session = LightTableSession(store: s, rosterMembers: { self.roster })
        try session.load()

        var edit = try XCTUnwrap(session.visibleFrames.first { $0.id == id }).faces.map(FaceBridge.face)
        edit[0].setHidden(true)   // clears isMatch + name + personID
        try session.applyFaceFix(id: id, render: img(64), faces: edit)

        let after = try XCTUnwrap(session.visibleFrames.first { $0.id == id }).faces.first
        XCTAssertNil(after?.personID)
        XCTAssertEqual(after?.isMatch, false)
        XCTAssertEqual(after?.isHidden, true)
    }

    // MARK: - identify stamps the roster id at record-creation

    func test_identifyDetectedFace_stampsPersonID_andPersistsIt() throws {
        // The primary producing path of the ledger defect: "Who is this?" re-labelled a face matched+named
        // but id-less. It must now stamp the picker's roster id — and the id must survive persist + reopen.
        let s = try store()
        let rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [face(rect: rect, isMatch: false, isHidden: true, name: nil)])
        let session = LightTableSession(store: s, correction: AlwaysTaught(),
                                        rosterMembers: { self.roster },
                                        obscurer: IdentityObscurer())
        try session.load()

        XCTAssertEqual(session.identifyDetectedFace(faceRect: rect, on: id, asPersonID: carl),
                       .taughtAndUnblurred)
        let stamped = try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.faces.first)
        XCTAssertEqual(stamped.personID, carl, "identify must stamp the roster person id")
        XCTAssertEqual(stamped.name, "Carl")
        XCTAssertTrue(stamped.isMatch)

        let reopened = LightTableSession(store: s)
        try reopened.load()
        XCTAssertEqual(reopened.visibleFrames.first { $0.id == id }?.faces.first?.personID, carl)
    }
}

/// Test doubles local to this file (mirrors the private fixtures in LightTableSessionTests).
private final class AlwaysTaught: FaceCorrecting {
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> CorrectionService.TeachOutcome {
        .taught
    }
}
private struct IdentityObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}
