import XCTest
@testable import MyClick

final class ProvenanceStampTests: XCTestCase {

    private let id1 = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let id2 = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    func test_roundTrip_preservesEveryField() throws {
        let ts = Date(timeIntervalSince1970: 1_750_000_000)   // a fixed ISO-8601-able instant
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1, id2],
                                    kept: 3, obscured: 2, timestamp: ts, appVersion: "734 · staging")
        let token = try stamp.encode()
        let decoded = try XCTUnwrap(ProvenanceStamp(token: token))
        XCTAssertEqual(decoded.schemaVersion, stamp.schemaVersion)
        XCTAssertEqual(decoded.mode, .capture)
        XCTAssertEqual(Set(decoded.clickIDs), Set([id1, id2]))   // the FULL set, order-independent
        XCTAssertEqual(decoded.kept, 3)
        XCTAssertEqual(decoded.obscured, 2)
        XCTAssertEqual(decoded.timestamp.timeIntervalSince1970, ts.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(decoded.appVersion, "734 · staging")
    }

    func test_importMode_andEmptyClickSet_roundTrip() throws {
        let stamp = ProvenanceStamp(mode: .import, clickIDs: [],
                                    kept: 0, obscured: 5, timestamp: Date(timeIntervalSince1970: 1),
                                    appVersion: "1 · staging")
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertEqual(decoded.mode, .import)   // encode() throws on serialization failure (#550); this test throws
        XCTAssertTrue(decoded.clickIDs.isEmpty)
        XCTAssertEqual(decoded.obscured, 5)
    }

    func test_schemaVersion_isFirst_soAnUnknownFutureVersionStillParsesKnownFields() throws {
        // The reader keys on `v`; a higher v with extra trailing fields must still surface what it knows.
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1], kept: 1, obscured: 0,
                                    timestamp: Date(timeIntervalSince1970: 2), appVersion: "x")
        var json = try JSONSerialization.jsonObject(with: Data(try stamp.encode().utf8)) as! [String: Any]
        json["v"] = 999            // a future schema
        json["sig"] = "deadbeef"   // a future field the current build does not know
        let future = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        let decoded = try XCTUnwrap(ProvenanceStamp(token: future))
        XCTAssertEqual(decoded.schemaVersion, 999)
        XCTAssertEqual(decoded.kept, 1)
    }

    func test_malformedToken_decodesToNil() {
        XCTAssertNil(ProvenanceStamp(token: ""))
        XCTAssertNil(ProvenanceStamp(token: "not json"))
        XCTAssertNil(ProvenanceStamp(token: "{\"mode\":\"c\"}"))   // missing v and required fields
    }

    /// The stamp carries the obscure-style vocabulary token and round-trips it.
    func test_style_roundTrips() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 1, obscured: 2, timestamp: Date(), appVersion: "1")
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertEqual(decoded.style, "mosaic.square")
    }

    /// A PRE-STYLES token (no "style" key) decodes as the legacy Gaussian — old photos keep a name.
    func test_absentStyle_decodesAsLegacyGaussian() throws {
        let legacy = """
        {"app":"1","clicks":[],"kept":1,"mode":"c","obscured":0,"ts":"2026-06-01T10:00:00Z","v":1}
        """
        let decoded = try XCTUnwrap(ProvenanceStamp(token: legacy))
        XCTAssertEqual(decoded.style, "gaussian")
        XCTAssertEqual(decoded.style, ProvenanceStamp.legacyStyleToken)
    }

    /// Assembly from a pocket record: styleToken flows through; a legacy nil token stamps legacy.
    func test_fromRecord_styleTokenFlows_nilIsLegacy() {
        var record = PocketRecord(
            id: UUID(), state: .undecided, createdAt: Date(), decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: Data(), originalBlob: "o", renderBlob: "r", thumbnailBlob: nil,
            faces: [], displayOrder: nil, mode: "c", clickRefs: nil)
        XCTAssertEqual(ProvenanceStamp.from(record: record, appVersion: "1").style, "gaussian")
        record.styleToken = "sticker.heart"
        XCTAssertEqual(ProvenanceStamp.from(record: record, appVersion: "1").style, "sticker.heart")
    }

    // MARK: depth-of-field vocabulary (Obscure Styles spec section 10 ripple 1)

    /// `dof` round-trips when on; an absent key (every pre-DoF stamp) decodes as off.
    func test_dof_roundTrips_andAbsentKeyDecodesOff() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 1, obscured: 2,
                                    timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                                    appVersion: "test", dof: true)
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertTrue(decoded.dof)
        let legacy = try XCTUnwrap(ProvenanceStamp(token:
            #"{"v":1,"mode":"c","kept":0,"obscured":0,"ts":"2026-07-08T00:00:00Z","app":"x"}"#))
        XCTAssertFalse(legacy.dof)
    }

    /// The key is OMITTED when the option is off — pre-DoF readers and golden tokens see an
    /// unchanged schema (the ADR-0014 additive-field pattern; no schema-version bump).
    func test_encode_omitsDoFKeyWhenOff() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 0, obscured: 0, timestamp: Date(), appVersion: "test")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(stamp.encode().utf8)) as? [String: Any])
        XCTAssertNil(obj["dof"])
    }

    /// Develop-time assembly reads the sidecar flag (nil-safe: a legacy record stamps off).
    func test_fromRecord_readsTheDoFFlag() {
        let record = PocketRecord(id: UUID(), state: .stamped, createdAt: Date(), decidedAt: nil,
                                  savedToPhotos: false, wrappedContentKey: Data(),
                                  originalBlob: "o", renderBlob: "r", thumbnailBlob: nil,
                                  faces: [], displayOrder: nil, mode: "c", clickRefs: nil,
                                  styleToken: "mosaic.square", dof: true)
        XCTAssertTrue(ProvenanceStamp.from(record: record, appVersion: "x").dof)
        var legacy = record
        legacy.dof = nil
        XCTAssertFalse(ProvenanceStamp.from(record: legacy, appVersion: "x").dof)
    }

    // MARK: photographer email — the accountability field (ADR-0025)

    /// The photographer email round-trips; a pre-email token (no "photographer" key) decodes as nil (the
    /// additive-field pattern — backward tolerant, no schema bump).
    func test_photographerEmail_roundTrips_andAbsentKeyDecodesNil() throws {
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1], kept: 1, obscured: 0,
                                    timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                                    appVersion: "x", photographerEmail: "carl@myclickapp.com")
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertEqual(decoded.photographerEmail, "carl@myclickapp.com")
        let legacy = try XCTUnwrap(ProvenanceStamp(token:
            #"{"v":1,"mode":"c","kept":0,"obscured":0,"ts":"2026-07-08T00:00:00Z","app":"x"}"#))
        XCTAssertNil(legacy.photographerEmail)
    }

    /// The "photographer" key is OMITTED for a nil / empty / whitespace email — a blank must never be written
    /// as an identifying value and must decode back to nil (never ""). Pre-email stamps stay byte-unchanged.
    func test_encode_omitsPhotographerKey_whenNilOrEmpty() throws {
        for email in [nil, "", "   "] as [String?] {
            let stamp = ProvenanceStamp(mode: .capture, clickIDs: [], kept: 0, obscured: 0,
                                        timestamp: Date(), appVersion: "x", photographerEmail: email)
            XCTAssertNil(stamp.photographerEmail)   // normalised at init
            let obj = try XCTUnwrap(try JSONSerialization.jsonObject(
                with: Data(stamp.encode().utf8)) as? [String: Any])
            XCTAssertNil(obj["photographer"])
        }
    }

    /// The email is TRIMMED — surrounding whitespace never rides into the file as part of the identity.
    func test_photographerEmail_isTrimmed() throws {
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [], kept: 0, obscured: 0,
                                    timestamp: Date(), appVersion: "x",
                                    photographerEmail: "  carl@myclickapp.com  ")
        XCTAssertEqual(stamp.photographerEmail, "carl@myclickapp.com")
    }

    /// The SUBJECT context stays nameless when the photographer email is present: the token's keys are exactly
    /// the identity-free set plus the one "photographer" field, "clicks" are opaque UUIDs, and no key carries a
    /// subject name/id under any shape a leak would take.
    func test_subjectFields_stayNameless_whenPhotographerEmailPresent() throws {
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1, id2], kept: 2, obscured: 1,
                                    timestamp: Date(timeIntervalSince1970: 1), appVersion: "x",
                                    photographerEmail: "carl@myclickapp.com")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(stamp.encode().utf8)) as? [String: Any])
        XCTAssertEqual(Set(obj.keys),
                       ["v", "mode", "style", "clicks", "kept", "obscured", "ts", "app", "photographer"])
        XCTAssertEqual(obj["photographer"] as? String, "carl@myclickapp.com")
        let clicks = try XCTUnwrap(obj["clicks"] as? [String])
        for c in clicks { XCTAssertNotNil(UUID(uuidString: c)) }   // opaque ids, never names
        for leakedKey in ["name", "names", "subject", "subjects", "person", "people", "personID"] {
            XCTAssertNil(obj[leakedKey], "provenance token must not carry a subject-identity key")
        }
    }

    /// Assembly threads the photographer email onto the stamp, and a record whose faces carry a subject NAME +
    /// personID still yields a nameless subject context — only counts, opaque clicks, and the photographer email
    /// are written; the subject's name and id never reach the token.
    func test_fromRecord_threadsPhotographerEmail_subjectStaysNameless() throws {
        let personID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
        let named = FaceRecord(rect: .zero, isMatch: true, isHidden: false, source: "detected",
                               shape: "rect", name: "Alice Example", personID: personID)
        let record = PocketRecord(id: UUID(), state: .stamped, createdAt: Date(timeIntervalSince1970: 1),
                                  decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data(),
                                  originalBlob: "o", renderBlob: "r", faces: [named],
                                  mode: "c", clickRefs: [id1])
        let stamp = ProvenanceStamp.from(record: record, appVersion: "x",
                                         photographerEmail: "carl@myclickapp.com")
        XCTAssertEqual(stamp.kept, 1)                                   // recomputed from the face set
        XCTAssertEqual(stamp.photographerEmail, "carl@myclickapp.com")  // threaded onto the stamp
        let token = try stamp.encode()
        XCTAssertTrue(token.contains("carl@myclickapp.com"), token)     // photographer written
        XCTAssertFalse(token.contains("Alice Example"), token)          // subject name NEVER written
        XCTAssertFalse(token.contains(personID.uuidString), token)      // nor the subject personID
    }

    /// ADR-0040 §2.4 — the published-stream-copy stamp is the photographer's develop stamp (mode/style/counts/
    /// timestamp/DoF/removed/app version preserved from the base) re-scoped to the SINGLE target Click, carrying
    /// the photographer's account email. It is what the publisher seals inside the E2EE payload.
    func test_forPublishedStreamCopy_singleTargetClick_carriesPhotographerEmail_preservesBase() throws {
        let targetClick = UUID(uuidString: "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC")!
        // A base stamp assembled the way `from(record:)` would — multiple contributing Clicks, no email at rest.
        let base = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [id1, id2],
                                   kept: 4, obscured: 2, timestamp: Date(timeIntervalSince1970: 1_750_000_000),
                                   appVersion: "900 · staging", dof: true, dofTier: "depth", removed: 1,
                                   photographerEmail: nil)
        let published = ProvenanceStamp.forPublishedStreamCopy(
            base: base, targetClick: targetClick, photographerEmail: "photographer@myclickapp.com")
        XCTAssertEqual(published.clickIDs, [targetClick], "re-scoped to the ONE Click this copy is published into")
        XCTAssertEqual(published.photographerEmail, "photographer@myclickapp.com", "the accountable email is attached")
        // Everything else is the photographer's own develop stamp, unchanged.
        XCTAssertEqual(published.mode, base.mode)
        XCTAssertEqual(published.style, base.style)
        XCTAssertEqual(published.kept, base.kept)
        XCTAssertEqual(published.obscured, base.obscured)
        XCTAssertEqual(published.removed, base.removed)
        XCTAssertEqual(published.timestamp, base.timestamp)
        XCTAssertEqual(published.appVersion, base.appVersion)
        XCTAssertEqual(published.dof, base.dof)
        XCTAssertEqual(published.dofTier, base.dofTier)
        // Round-trips through the token verbatim (this is what seals into the payload + bakes on Download).
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try published.encode()))
        XCTAssertEqual(decoded, published)
    }
}
