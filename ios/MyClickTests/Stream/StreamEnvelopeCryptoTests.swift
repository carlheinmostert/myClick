import CoreGraphics
import CryptoKit
import ImageIO
import NotificationCryptoKit
import XCTest
@testable import MyClick

final class StreamEnvelopeCryptoTests: XCTestCase {

    // AN6: the seal-side `world_id` is now a REQUIRED field (its `StreamEnvelopeCrypto.worldID` default is
    // retired). A fixed test world stands in for the deployment's resolved world; the seal binds it into
    // `AAD_base` + every HKDF salt, and `openPublication(expectedWorldID:)` can assert it on the receive side.
    private let worldID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let clickID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let publicationID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    private let accountID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    private let deviceID = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!
    private let groupKeyVersionID = UUID(uuidString: "77777777-7777-4777-8777-777777777777")!
    private let subjectTag = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!

    func test_encode_lengthPrefixesExactASCIILabels() {
        let encoded = StreamEnvelopeCrypto.Canonical.encode([
            Data("myclick.stream.publication.v1".utf8),
            StreamEnvelopeCrypto.Canonical.u32(1),
        ])
        // LP("myclick.stream.publication.v1") = u32(29) || ascii
        XCTAssertEqual(Array(encoded.prefix(4)), [0, 0, 0, 29])
        XCTAssertEqual(Data(encoded.dropFirst(4).prefix(29)), Data("myclick.stream.publication.v1".utf8))
        // LP(U32(1)) = u32(4) || 00 00 00 01
        XCTAssertEqual(Array(encoded.suffix(8)), [0, 0, 0, 4, 0, 0, 0, 1])
    }

    func test_payloadAndSidecarKeys_areDistinctDomains() throws {
        let context = try makeContext()
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let payload = StreamEnvelopeCrypto.derivePayloadKey(blobKey: blobKey, context: context)
        let sidecar = StreamEnvelopeCrypto.deriveSidecarKey(blobKey: blobKey, context: context)
        XCTAssertNotEqual(
            payload.withUnsafeBytes { Data($0) },
            sidecar.withUnsafeBytes { Data($0) })
    }

    func test_sealOpen_videoRoundTrip() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let movie = Data("ftyp".utf8) + Data(repeating: 9, count: 48)
        let caps = StreamVideoWire.MeasuredCaps(
            width: 1280, height: 720, codec: .avc1, timescale: 600,
            durationTicks: 1800, presentedFrames: 60, hasAudio: false)
        let component = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps)
        let sidecar = try StreamVideoWire.encodeObservationSidecar(
            movie: movie, caps: caps, faces: [], blurredPersonIDs: [],
            timeline: VideoTrackTimeline(tracks: []))

        let sealed = try StreamEnvelopeCrypto.sealVideo(
            context: context,
            videoComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            blobKey: blobKey,
            payloadNonce: Data(repeating: 0x11, count: 12),
            sidecarNonce: Data(repeating: 0x22, count: 12),
            wrapNonce: Data(repeating: 0x33, count: 12))

        XCTAssertTrue(StreamEnvelopeCrypto.looksLikeEnvelope(sealed.payloadEnvelope))
        XCTAssertTrue(StreamEnvelopeCrypto.looksLikeEnvelope(sealed.sidecarEnvelope))
        // Deterministic with fixed nonces + key.
        let sealedAgain = try StreamEnvelopeCrypto.sealVideo(
            context: context,
            videoComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            blobKey: blobKey,
            payloadNonce: Data(repeating: 0x11, count: 12),
            sidecarNonce: Data(repeating: 0x22, count: 12),
            wrapNonce: Data(repeating: 0x33, count: 12))
        XCTAssertEqual(sealed.payloadEnvelope, sealedAgain.payloadEnvelope)
        XCTAssertEqual(sealed.sidecarEnvelope, sealedAgain.sidecarEnvelope)
        XCTAssertEqual(sealed.transportWrap, sealedAgain.transportWrap)

        let opened = try StreamEnvelopeCrypto.openVideo(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey)
        XCTAssertEqual(opened.mediaKind, 1)
        XCTAssertEqual(try StreamVideoWire.decodeVideoComponentMovie(opened.mediaComponentCBOR), movie)
        XCTAssertEqual(opened.sidecarCBOR, sidecar)
        XCTAssertEqual(opened.context.subjectTagDigest, context.subjectTagDigest)
    }

    func test_open_wrongGroupKey_failsLoud() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let movie = Data("ftyp".utf8) + Data(repeating: 1, count: 16)
        let caps = StreamVideoWire.MeasuredCaps(
            width: 640, height: 360, codec: .hvc1, timescale: 600,
            durationTicks: 600, presentedFrames: 30, hasAudio: false)
        let component = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps)
        let sidecar = try StreamVideoWire.encodeObservationSidecar(
            movie: movie, caps: caps, faces: [], blurredPersonIDs: [],
            timeline: VideoTrackTimeline(tracks: []))
        let sealed = try StreamEnvelopeCrypto.sealVideo(
            context: context,
            videoComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID)

        XCTAssertThrowsError(try StreamEnvelopeCrypto.openVideo(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: SymmetricKey(data: Data((64..<96).map(UInt8.init)))
        )) { error in
            XCTAssertTrue(error is StreamEnvelopeCrypto.Error)
        }
    }

    func test_open_swappedPayloadAndSidecar_failsLoud() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(size: .bits256)
        let movie = Data("ftyp".utf8) + Data(repeating: 2, count: 16)
        let caps = StreamVideoWire.MeasuredCaps(
            width: 640, height: 360, codec: .avc1, timescale: 600,
            durationTicks: 600, presentedFrames: 30, hasAudio: false)
        let component = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps)
        let sidecar = try StreamVideoWire.encodeObservationSidecar(
            movie: movie, caps: caps, faces: [], blurredPersonIDs: [],
            timeline: VideoTrackTimeline(tracks: []))
        let sealed = try StreamEnvelopeCrypto.sealVideo(
            context: context,
            videoComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID)

        XCTAssertThrowsError(try StreamEnvelopeCrypto.openVideo(
            payloadEnvelope: sealed.sidecarEnvelope,
            sidecarEnvelope: sealed.payloadEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey))
    }

    func test_sealOpen_stillRoundTrip() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 32, height: 24)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [], blurredPersonIDs: [])

        let sealed = try StreamEnvelopeCrypto.sealStill(
            context: context,
            stillComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            blobKey: blobKey,
            payloadNonce: Data(repeating: 0x41, count: 12),
            sidecarNonce: Data(repeating: 0x42, count: 12),
            wrapNonce: Data(repeating: 0x43, count: 12))

        XCTAssertTrue(StreamEnvelopeCrypto.looksLikeEnvelope(sealed.payloadEnvelope))
        let opened = try StreamEnvelopeCrypto.openPublication(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey)
        XCTAssertEqual(opened.mediaKind, 0)
        XCTAssertEqual(try StreamStillWire.decodeStillComponentJPEG(opened.mediaComponentCBOR), jpeg)
        XCTAssertEqual(opened.sidecarCBOR, sidecar)

        // openVideo must fail-loud on still.
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openVideo(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey))
    }

    // MARK: - ADR-0054 — the sidecar-free still open (the notification path)

    /// A still opens to the SAME JPEG with no sidecar supplied at all. This is the notification path: the
    /// poke payload carries no sidecar, and ADR-0054 §3 refuses to put one in an APNs payload because its
    /// serialized length is a near-exact readout of the recognised-face count.
    func test_openStillWithoutSidecar_opensTheSameJPEGAsTheFullOpen() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 32, height: 24)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [], blurredPersonIDs: [])
        let sealed = try StreamEnvelopeCrypto.sealStill(
            context: context, stillComponentCBOR: component, observationSidecarCBOR: sidecar,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID)

        let withoutSidecar = try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
            payloadEnvelope: sealed.payloadEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey,
            expectedWorldID: worldID)
        XCTAssertEqual(withoutSidecar, jpeg)

        // Byte-identical to what the full in-app open produces — skipping the sidecar cannot change a pixel,
        // because obscuration is baked into the published bytes at publish time (ADR-0054 §1.2).
        let full = try StreamEnvelopeCrypto.openPublication(
            payloadEnvelope: sealed.payloadEnvelope, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey, expectedWorldID: worldID)
        XCTAssertEqual(withoutSidecar, try StreamStillWire.decodeStillComponentJPEG(full.mediaComponentCBOR))
    }

    /// Video (kind 1) and a Live aggregate (kind 2) both fail CLOSED. PROTOCOL §12.2 forbids the extension
    /// fetching or decrypting moving media, and there is no unpacker to hand this opener — the caller falls
    /// back to a text-only banner rather than half-decoding anything.
    func test_openStillWithoutSidecar_movingMedia_failsClosed() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))

        let movie = Data("ftyp".utf8) + Data(repeating: 7, count: 32)
        let movieCaps = StreamVideoWire.MeasuredCaps(
            width: 640, height: 360, codec: .avc1, timescale: 600,
            durationTicks: 600, presentedFrames: 30, hasAudio: false)
        let videoComponent = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: movieCaps)
        let videoSidecar = try StreamVideoWire.encodeObservationSidecar(
            movie: movie, caps: movieCaps, faces: [], blurredPersonIDs: [],
            timeline: VideoTrackTimeline(tracks: []))
        let video = try StreamEnvelopeCrypto.sealVideo(
            context: context, videoComponentCBOR: videoComponent, observationSidecarCBOR: videoSidecar,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID)
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
            payloadEnvelope: video.payloadEnvelope, transportWrap: video.transportWrap,
            groupKey: groupKey, expectedWorldID: worldID)
        ) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .stillOnlyRequired)
        }

        let fx = try makeLivePairFixtures()
        let live = try StreamEnvelopeCrypto.sealLive(
            context: context, stillComponentCBOR: fx.stillComponent, movieComponentCBOR: fx.movieComponent,
            observationSidecarCBOR: fx.sidecar, contentIdentifier: UUID(),
            stillImageTimescale: 600, stillImageTimeValue: 60,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID)
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
            payloadEnvelope: live.payloadEnvelope, transportWrap: live.transportWrap,
            groupKey: groupKey, expectedWorldID: worldID)
        ) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .stillOnlyRequired)
        }
    }

    /// Every check EXCEPT the sidecar still runs: the transport wrap under `K_wrap`, the payload envelope
    /// under `K_payload`, the manifest's context equality, and the cross-world check.
    func test_openStillWithoutSidecar_keepsEveryOtherCheck() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 32, height: 24)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [], blurredPersonIDs: [])
        let sealed = try StreamEnvelopeCrypto.sealStill(
            context: context, stillComponentCBOR: component, observationSidecarCBOR: sidecar,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID)

        // Wrong group key — the transport wrap is still AEAD-authenticated under K_wrap.
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
            payloadEnvelope: sealed.payloadEnvelope, transportWrap: sealed.transportWrap,
            groupKey: SymmetricKey(data: Data((64..<96).map(UInt8.init))), expectedWorldID: worldID)
        ) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .authenticationFailed)
        }

        // A foreign world with the SAME group key (the restored-dump collision case) fails closed.
        let foreignWorld = UUID(uuidString: "99999999-9999-4999-8999-999999999999")!
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
            payloadEnvelope: sealed.payloadEnvelope, transportWrap: sealed.transportWrap,
            groupKey: groupKey, expectedWorldID: foreignWorld)
        ) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .worldMismatch)
        }

        // A payload envelope that is not this publication's — the payload AEAD is unchanged.
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
            payloadEnvelope: sealed.sidecarEnvelope, transportWrap: sealed.transportWrap,
            groupKey: groupKey, expectedWorldID: worldID)
        ) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .authenticationFailed)
        }
    }

    /// The carve-out, pinned exactly: a publication whose `sidecar_digest` no longer matches any real sidecar
    /// is REFUSED by the full in-app open and ACCEPTED by the notification open. That is ADR-0054 §2.2's
    /// residual stated as a test — an inconsistency between the banner and the Stream, never a disclosure,
    /// and reachable only by a Click member who already holds `K_blob` and therefore already holds the photo.
    func test_openStillWithoutSidecar_isTheOnlyOpenThatIgnoresTheSidecarDigest() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 32, height: 24)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [], blurredPersonIDs: [])
        let sealed = try StreamEnvelopeCrypto.sealStill(
            context: context, stillComponentCBOR: component, observationSidecarCBOR: sidecar,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID, blobKey: blobKey)

        // A publisher (the only party holding K_payload) commits to a sidecar that does not exist.
        let forged = try resealPayload(sealed.payloadEnvelope, blobKey: blobKey, context: context) { manifest in
            manifest[11] = .bstr(Data(repeating: 0xEE, count: 32))
        }

        XCTAssertThrowsError(try StreamEnvelopeCrypto.openPublication(
            payloadEnvelope: forged, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey, expectedWorldID: worldID),
            "the in-app open must still fail closed on the sidecar")

        XCTAssertEqual(
            try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
                payloadEnvelope: forged, transportWrap: sealed.transportWrap,
                groupKey: groupKey, expectedWorldID: worldID),
            jpeg,
            "the notification open skips exactly one step: the sidecar digest check")
    }

    // MARK: - AN6 — receive-side world enforcement (§2.1 / §11.2.1)

    func test_open_withExpectedWorld_matchOpens_foreignWorldFailsLoud() throws {
        let context = try makeContext()   // sealed under `worldID`
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 32, height: 24)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [], blurredPersonIDs: [])
        let sealed = try StreamEnvelopeCrypto.sealStill(
            context: context, stillComponentCBOR: component, observationSidecarCBOR: sidecar,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID)

        // Matching world → opens.
        let opened = try StreamEnvelopeCrypto.openPublication(
            payloadEnvelope: sealed.payloadEnvelope, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey, expectedWorldID: worldID)
        XCTAssertEqual(opened.mediaKind, 0)

        // A DIFFERENT world with the SAME group key (the restored-dump collision case) fails CLOSED, even
        // though the group key would decrypt the crypto. This is the world-separation guarantee: keys, rows,
        // publications and wraps must not cross worlds even when other UUIDs collide (§2.1 / §11.2.1).
        let foreignWorld = UUID(uuidString: "99999999-9999-4999-8999-999999999999")!
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openPublication(
            payloadEnvelope: sealed.payloadEnvelope, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey, expectedWorldID: foreignWorld)
        ) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .worldMismatch)
        }
    }

    func test_aad_bindsPublisherDevice() throws {
        let context = try makeContext()
        let otherDevice = UUID(uuidString: "88888888-8888-4888-8888-888888888888")!
        let other = try StreamEnvelopeCrypto.PublicationContext(
            worldID: worldID,
            clickID: clickID,
            clientPublicationID: publicationID,
            publisherAccountID: accountID,
            publisherDeviceID: otherDevice,
            rootExpiresAt: 1_700_000_000,
            consentEpoch: 0,
            subjectTags: [subjectTag])
        XCTAssertNotEqual(context.baseAAD, other.baseAAD)
        XCTAssertNotEqual(context.payloadAAD, other.payloadAAD)
    }

    // MARK: - ADR-0040 §2.4 — provenance stamp sealed INSIDE the payload, relay stays plaintext-blind

    func test_sealStill_carriesProvenanceToken_verbatim_andRelayNeverSeesPlaintext() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 32, height: 24)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [], blurredPersonIDs: [])
        // The COMPLETE photographer stamp — the token that must ride sealed inside the payload.
        let token = try ProvenanceStamp(
            mode: .capture, clickIDs: [context.clickID], kept: 2, obscured: 1,
            timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging",
            photographerEmail: "carl@myclickapp.com").encode()

        let sealed = try StreamEnvelopeCrypto.sealStill(
            context: context,
            stillComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            provenanceToken: token)

        // Recipient opens with the Click group key and gets the SAME token verbatim, incl. the photographer email.
        let opened = try StreamEnvelopeCrypto.openStill(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey)
        XCTAssertEqual(opened.provenanceToken, token, "the sealed stamp opens verbatim")
        XCTAssertEqual(ProvenanceStamp(token: opened.provenanceToken ?? "")?.photographerEmail,
                       "carl@myclickapp.com", "the photographer email survives the round-trip sealed")

        // RELAY-BLIND: the blind relay stores exactly these three blobs. NONE may contain the token — nor the
        // photographer email — in plaintext (it is sealed under the group-derived payload key).
        for blob in [sealed.payloadEnvelope, sealed.sidecarEnvelope, sealed.transportWrap] {
            XCTAssertNil(blob.range(of: Data(token.utf8)), "the stamp token must never appear in relay plaintext")
            XCTAssertNil(blob.range(of: Data("carl@myclickapp.com".utf8)),
                         "the photographer email must never appear in relay plaintext")
        }
    }

    func test_sealVideo_carriesProvenanceToken_verbatim() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let movie = Data("ftyp".utf8) + Data(repeating: 7, count: 32)
        let caps = StreamVideoWire.MeasuredCaps(
            width: 1280, height: 720, codec: .avc1, timescale: 600,
            durationTicks: 1800, presentedFrames: 60, hasAudio: false)
        let component = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps)
        let sidecar = try StreamVideoWire.encodeObservationSidecar(
            movie: movie, caps: caps, faces: [], blurredPersonIDs: [],
            timeline: VideoTrackTimeline(tracks: []))
        let token = try ProvenanceStamp(
            mode: .capture, clickIDs: [context.clickID], kept: 1, obscured: 0,
            timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging",
            photographerEmail: "school@myclickapp.com").encode()

        let sealed = try StreamEnvelopeCrypto.sealVideo(
            context: context,
            videoComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            provenanceToken: token)

        let opened = try StreamEnvelopeCrypto.openVideo(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey)
        XCTAssertEqual(opened.provenanceToken, token)
        XCTAssertNil(sealed.payloadEnvelope.range(of: Data("school@myclickapp.com".utf8)),
                     "the photographer email must never appear in relay plaintext (video)")
    }

    func test_sealStill_absentProvenanceToken_opensNil_backwardTolerant() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 16, height: 16)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [], blurredPersonIDs: [])
        // Seal with NO provenance token (a pre-field / stub publish).
        let sealed = try StreamEnvelopeCrypto.sealStill(
            context: context,
            stillComponentCBOR: component,
            observationSidecarCBOR: sidecar,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID)
        let opened = try StreamEnvelopeCrypto.openStill(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey)
        XCTAssertNil(opened.provenanceToken, "a payload with no sealed stamp opens to a nil token, not a failure")
        // The media still round-trips — the missing field is additive, never a decode break.
        XCTAssertEqual(try StreamStillWire.decodeStillComponentJPEG(opened.mediaComponentCBOR), jpeg)
    }

    // MARK: - PROTOCOL §11.2.3 Live aggregate (mediaKind == 2)

    func test_sealLive_openRoundTrips_bothComponentsAndPairing_byteIdentical() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))

        let jpeg = try Self.makeTestJPEG(width: 40, height: 30)
        let stillCaps = try StreamStillWire.measureAndValidate(image: jpeg)
        let stillComponent = try StreamStillWire.encodeStillComponent(image: jpeg, caps: stillCaps)
        let movie = Data("ftyp".utf8) + Data(repeating: 0x5A, count: 96)  // ~1.5 s Live movie stand-in
        let movieCaps = StreamVideoWire.MeasuredCaps(
            width: 1440, height: 1080, codec: .hvc1, timescale: 600,
            durationTicks: 900, presentedFrames: 45, hasAudio: true)
        let movieComponent = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: movieCaps)
        let aggregate = Self.aggregateDigest(jpeg: jpeg, movie: movie)
        let sidecar = try makeLiveSidecar(aggregate: aggregate, stillCaps: stillCaps, movieCaps: movieCaps)
        let contentID = UUID(uuidString: "0e11cafe-1234-4abc-8def-000000000001")!

        let sealed = try StreamEnvelopeCrypto.sealLive(
            context: context,
            stillComponentCBOR: stillComponent,
            movieComponentCBOR: movieComponent,
            observationSidecarCBOR: sidecar,
            contentIdentifier: contentID,
            stillImageTimescale: 600,
            stillImageTimeValue: 450,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            blobKey: blobKey,
            payloadNonce: Data(repeating: 0x51, count: 12),
            sidecarNonce: Data(repeating: 0x52, count: 12),
            wrapNonce: Data(repeating: 0x53, count: 12))

        XCTAssertTrue(StreamEnvelopeCrypto.looksLikeEnvelope(sealed.payloadEnvelope))
        XCTAssertTrue(StreamEnvelopeCrypto.looksLikeEnvelope(sealed.sidecarEnvelope))

        // Deterministic with fixed nonces + keys.
        let sealedAgain = try StreamEnvelopeCrypto.sealLive(
            context: context, stillComponentCBOR: stillComponent, movieComponentCBOR: movieComponent,
            observationSidecarCBOR: sidecar, contentIdentifier: contentID,
            stillImageTimescale: 600, stillImageTimeValue: 450,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID, blobKey: blobKey,
            payloadNonce: Data(repeating: 0x51, count: 12),
            sidecarNonce: Data(repeating: 0x52, count: 12),
            wrapNonce: Data(repeating: 0x53, count: 12))
        XCTAssertEqual(sealed.payloadEnvelope, sealedAgain.payloadEnvelope)
        XCTAssertEqual(sealed.sidecarEnvelope, sealedAgain.sidecarEnvelope)
        XCTAssertEqual(sealed.transportWrap, sealedAgain.transportWrap)

        let opened = try StreamEnvelopeCrypto.openLive(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap,
            groupKey: groupKey)
        XCTAssertEqual(opened.mediaKind, 2)
        // Both halves come back byte-identical to what was sealed (deterministic CBOR round-trip).
        XCTAssertEqual(opened.liveStillComponentCBOR, stillComponent)
        XCTAssertEqual(opened.liveMovieComponentCBOR, movieComponent)
        // And each decodes back to the exact original media bytes.
        XCTAssertEqual(try StreamStillWire.decodeStillComponentJPEG(XCTUnwrap(opened.liveStillComponentCBOR)), jpeg)
        XCTAssertEqual(try StreamVideoWire.decodeVideoComponentMovie(XCTUnwrap(opened.liveMovieComponentCBOR)), movie)
        // Pairing round-trips exactly.
        XCTAssertEqual(opened.livePairing, StreamEnvelopeCrypto.LivePairing(
            contentIdentifier: contentID, stillImageTimescale: 600, stillImageTimeValue: 450))
        XCTAssertEqual(opened.sidecarCBOR, sidecar)
        XCTAssertEqual(opened.context.subjectTagDigest, context.subjectTagDigest)
    }

    func test_sealLive_tamperedComponentDigest_failsClosed() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let fx = try makeLivePairFixtures()
        let sealed = try StreamEnvelopeCrypto.sealLive(
            context: context, stillComponentCBOR: fx.stillComponent, movieComponentCBOR: fx.movieComponent,
            observationSidecarCBOR: fx.sidecar, contentIdentifier: UUID(),
            stillImageTimescale: 600, stillImageTimeValue: 300,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID, blobKey: blobKey)

        // Sanity: the untampered aggregate opens.
        XCTAssertNoThrow(try StreamEnvelopeCrypto.openLive(
            payloadEnvelope: sealed.payloadEnvelope, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey))

        // Tampering EITHER bound component digest (field 5 = still_digest, field 6 = movie_digest) inside the
        // live-component — as a malicious/buggy publisher holding K_payload could — must fail closed on open.
        for tamperedField: UInt64 in [5, 6] {
            let tampered = try resealPayload(sealed.payloadEnvelope, blobKey: blobKey, context: context) { manifest in
                guard case let .map(liveBefore)? = manifest[12] else { XCTFail("expected live-component"); return }
                var live = liveBefore
                guard case let .bstr(digest)? = live[tamperedField] else { XCTFail("expected bound digest"); return }
                var bad = digest
                bad[bad.startIndex] ^= 0xFF
                live[tamperedField] = .bstr(bad)
                manifest[12] = .map(live)
            }
            XCTAssertThrowsError(try StreamEnvelopeCrypto.openLive(
                payloadEnvelope: tampered, sidecarEnvelope: sealed.sidecarEnvelope,
                transportWrap: sealed.transportWrap, groupKey: groupKey)) { error in
                XCTAssertTrue(error is StreamEnvelopeCrypto.Error, "component-digest tamper must fail closed")
            }
        }
    }

    func test_openPublication_unsupportedMediaKind_failsClosed_modelsOldDecoder() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let fx = try makeLivePairFixtures()
        let sealed = try StreamEnvelopeCrypto.sealLive(
            context: context, stillComponentCBOR: fx.stillComponent, movieComponentCBOR: fx.movieComponent,
            observationSidecarCBOR: fx.sidecar, contentIdentifier: UUID(),
            stillImageTimescale: 600, stillImageTimeValue: 100,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID, blobKey: blobKey)

        // Rewrite the manifest media-kind to an unknown value (3). This is exactly what mediaKind == 2 (live)
        // looks like to an OLD decoder whose switch only knows still(0)/video(1): the kind switch must fail
        // closed with .unsupportedMediaKind rather than render the wrong thing.
        let unknownKind = try resealPayload(sealed.payloadEnvelope, blobKey: blobKey, context: context) { manifest in
            manifest[1] = .uint(3)
        }
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openPublication(
            payloadEnvelope: unknownKind, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey)) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .unsupportedMediaKind)
        }
    }

    func test_liveAggregate_wrongOpener_failsClosed() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let fx = try makeLivePairFixtures()
        let live = try StreamEnvelopeCrypto.sealLive(
            context: context, stillComponentCBOR: fx.stillComponent, movieComponentCBOR: fx.movieComponent,
            observationSidecarCBOR: fx.sidecar, contentIdentifier: UUID(),
            stillImageTimescale: 600, stillImageTimeValue: 60,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID, blobKey: blobKey)

        // A still/video opener must refuse a Live aggregate (no wrong-shape render).
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openStill(
            payloadEnvelope: live.payloadEnvelope, sidecarEnvelope: live.sidecarEnvelope,
            transportWrap: live.transportWrap, groupKey: groupKey)) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .stillOnlyRequired)
        }
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openVideo(
            payloadEnvelope: live.payloadEnvelope, sidecarEnvelope: live.sidecarEnvelope,
            transportWrap: live.transportWrap, groupKey: groupKey)) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .videoOnlyRequired)
        }

        // And openLive must refuse a plain still.
        let stillCaps = try StreamStillWire.measureAndValidate(image: fx.jpeg)
        let stillOnly = try StreamStillWire.encodeStillComponent(image: fx.jpeg, caps: stillCaps)
        let stillSidecar = try StreamStillWire.encodeObservationSidecar(
            image: fx.jpeg, caps: stillCaps, faces: [], blurredPersonIDs: [])
        let stillSealed = try StreamEnvelopeCrypto.sealStill(
            context: context, stillComponentCBOR: stillOnly, observationSidecarCBOR: stillSidecar,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID, blobKey: blobKey)
        XCTAssertThrowsError(try StreamEnvelopeCrypto.openLive(
            payloadEnvelope: stillSealed.payloadEnvelope, sidecarEnvelope: stillSealed.sidecarEnvelope,
            transportWrap: stillSealed.transportWrap, groupKey: groupKey)) { error in
            XCTAssertEqual(error as? StreamEnvelopeCrypto.Error, .liveOnlyRequired)
        }
    }

    func test_sealLive_carriesProvenanceToken_verbatim_relayBlind() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let fx = try makeLivePairFixtures()
        // One token, sealed once in the payload manifest — the recipient bakes it into BOTH components (§8.21.7).
        let token = try ProvenanceStamp(
            mode: .capture, clickIDs: [context.clickID], kept: 3, obscured: 2,
            timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging",
            photographerEmail: "carl@myclickapp.com").encode()
        let sealed = try StreamEnvelopeCrypto.sealLive(
            context: context, stillComponentCBOR: fx.stillComponent, movieComponentCBOR: fx.movieComponent,
            observationSidecarCBOR: fx.sidecar, contentIdentifier: UUID(),
            stillImageTimescale: 600, stillImageTimeValue: 30,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID, provenanceToken: token)

        let opened = try StreamEnvelopeCrypto.openLive(
            payloadEnvelope: sealed.payloadEnvelope, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey)
        XCTAssertEqual(opened.provenanceToken, token, "the one sealed stamp opens verbatim for a Live aggregate")
        for blob in [sealed.payloadEnvelope, sealed.sidecarEnvelope, sealed.transportWrap] {
            XCTAssertNil(blob.range(of: Data(token.utf8)), "the stamp token must never appear in relay plaintext")
            XCTAssertNil(blob.range(of: Data("carl@myclickapp.com".utf8)),
                         "the photographer email must never appear in relay plaintext")
        }
    }

    // The PRODUCTION seal-caller path: the ONE whole-pair sidecar is built by `StreamLiveWire` (composing the
    // still + video observation components), not the test's hand-built `makeLiveSidecar`. A successful
    // `openLive` PROVES that composed sidecar's `media_digest` (field 1) equals the manifest aggregate
    // `SHA-256(still_digest || movie_digest)` — `openPublication` binds them in `AAD_sidecar` and fails closed
    // (contextMismatch) otherwise. This is the app-level guard that the publish plumbing's sidecar is correct.
    func test_streamLiveWire_composedSidecar_bindsAggregate_throughSealLiveOpenLive() throws {
        let context = try makeContext()
        let groupKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))
        let jpeg = try Self.makeTestJPEG(width: 40, height: 30)
        let stillCaps = try StreamStillWire.measureAndValidate(image: jpeg)
        let stillComponent = try StreamStillWire.encodeStillComponent(image: jpeg, caps: stillCaps)
        let movie = Data("ftyp".utf8) + Data(repeating: 0x5A, count: 96)
        let movieCaps = StreamVideoWire.MeasuredCaps(
            width: 1440, height: 1080, codec: .hvc1, timescale: 600,
            durationTicks: 900, presentedFrames: 45, hasAudio: true)
        let movieComponent = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: movieCaps)

        // Build the sidecar the way `SupabaseStreamRelayApiClient.sealAndUpload` does — over the SAME obscured
        // bytes the components carry.
        let sidecar = try StreamLiveWire.encodeObservationSidecar(
            stillImage: jpeg, stillCaps: stillCaps, movie: movie, movieCaps: movieCaps,
            faces: [], blurredPersonIDs: [], timeline: VideoTrackTimeline(tracks: []))

        let sealed = try StreamEnvelopeCrypto.sealLive(
            context: context, stillComponentCBOR: stillComponent, movieComponentCBOR: movieComponent,
            observationSidecarCBOR: sidecar, contentIdentifier: UUID(),
            stillImageTimescale: 600, stillImageTimeValue: 450,
            groupKey: groupKey, groupKeyVersionID: groupKeyVersionID)

        let opened = try StreamEnvelopeCrypto.openLive(
            payloadEnvelope: sealed.payloadEnvelope, sidecarEnvelope: sealed.sidecarEnvelope,
            transportWrap: sealed.transportWrap, groupKey: groupKey)
        XCTAssertEqual(opened.mediaKind, 2)
        XCTAssertEqual(opened.sidecarCBOR, sidecar, "the composed live sidecar round-trips verbatim")
        XCTAssertEqual(try StreamStillWire.decodeStillComponentJPEG(XCTUnwrap(opened.liveStillComponentCBOR)), jpeg)
        XCTAssertEqual(try StreamVideoWire.decodeVideoComponentMovie(XCTUnwrap(opened.liveMovieComponentCBOR)), movie)
    }

    // MARK: - Live test fixtures

    private enum LiveFixtureError: Error { case malformed }

    private func makeLivePairFixtures() throws
        -> (stillComponent: Data, movieComponent: Data, sidecar: Data, jpeg: Data, movie: Data) {
        let jpeg = try Self.makeTestJPEG(width: 40, height: 30)
        let stillCaps = try StreamStillWire.measureAndValidate(image: jpeg)
        let stillComponent = try StreamStillWire.encodeStillComponent(image: jpeg, caps: stillCaps)
        let movie = Data("ftyp".utf8) + Data(repeating: 0x5A, count: 96)
        let movieCaps = StreamVideoWire.MeasuredCaps(
            width: 1440, height: 1080, codec: .hvc1, timescale: 600,
            durationTicks: 900, presentedFrames: 45, hasAudio: true)
        let movieComponent = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: movieCaps)
        let aggregate = Self.aggregateDigest(jpeg: jpeg, movie: movie)
        let sidecar = try makeLiveSidecar(aggregate: aggregate, stillCaps: stillCaps, movieCaps: movieCaps)
        return (stillComponent, movieComponent, sidecar, jpeg, movie)
    }

    /// The whole-pair `media_digest` the envelope binds for a Live: `SHA-256(still_digest || movie_digest)`.
    private static func aggregateDigest(jpeg: Data, movie: Data) -> Data {
        let stillDigest = Data(SHA256.hash(data: jpeg))
        let movieDigest = Data(SHA256.hash(data: movie))
        return Data(SHA256.hash(data: stillDigest + movieDigest))
    }

    /// Minimal but schema-shaped `observation-sidecar-live-v1` whose `media_digest` is the whole-pair aggregate
    /// (the only field the envelope layer authenticates against the manifest). Empty subject sets.
    private func makeLiveSidecar(
        aggregate: Data,
        stillCaps: StreamStillWire.MeasuredCaps,
        movieCaps: StreamVideoWire.MeasuredCaps
    ) throws -> Data {
        let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let genDigest = Data(SHA256.hash(data: aggregate + nonce))
        let stillObs: DeterministicCBOR.Value = .map([
            0: .uint(0), 1: .uint(0), 2: .uint(1), 3: .uint(0),
            4: .array(StreamStillWire.pixelRect(x: 0, y: 0, width: stillCaps.width, height: stillCaps.height)
                .map { .uint($0) }),
            5: .uint(stillCaps.orientation),
            6: .array(StreamStillWire.affineIdentity().map { .uint($0) }),
            7: .array([]),
        ])
        let movieObs: DeterministicCBOR.Value = .map([
            0: .uint(0), 1: .uint(1),
            2: .uint(UInt64(movieCaps.timescale)),
            3: .uint(movieCaps.durationTicks),
            4: .uint(UInt64(movieCaps.presentedFrames)),
            5: .uint(movieCaps.codec.rawValue),
            6: .uint(UInt64(movieCaps.width)),
            7: .uint(UInt64(movieCaps.height)),
            8: .array([]),
        ])
        let sidecar: DeterministicCBOR.Value = .map([
            0: .uint(1),
            1: .bstr(aggregate),
            2: .bstr(nonce),
            3: .bstr(genDigest),
            4: stillObs,
            5: movieObs,
        ])
        return try DeterministicCBOR.encode(sidecar)
    }

    /// Decrypt a sealed payload manifest under K_payload, apply `mutate`, and re-seal it under the same key/AAD
    /// (a fresh nonce). Models a malicious/buggy publisher that holds K_payload — the only party that can craft
    /// an internally-inconsistent manifest that still passes the outer AEAD.
    private func resealPayload(
        _ payloadEnvelope: Data,
        blobKey: SymmetricKey,
        context: StreamEnvelopeCrypto.PublicationContext,
        mutate: (inout [UInt64: DeterministicCBOR.Value]) -> Void
    ) throws -> Data {
        let kPayload = StreamEnvelopeCrypto.derivePayloadKey(blobKey: blobKey, context: context)
        guard case let .map(env) = try DeterministicCBOR.decode(payloadEnvelope),
              case let .bstr(nonce)? = env[1],
              case let .bstr(ciphertext)? = env[2],
              case let .bstr(tag)? = env[3] else { throw LiveFixtureError.malformed }
        let box = try AES.GCM.SealedBox(nonce: try AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
        let manifestPlain = try AES.GCM.open(box, using: kPayload, authenticating: context.payloadAAD)
        guard case let .map(manifest0) = try DeterministicCBOR.decode(manifestPlain) else {
            throw LiveFixtureError.malformed
        }
        var manifest = manifest0
        mutate(&manifest)
        let newPlain = try DeterministicCBOR.encode(.map(manifest))
        let newNonce = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        let sealedBox = try AES.GCM.seal(newPlain, using: kPayload,
                                         nonce: try AES.GCM.Nonce(data: newNonce),
                                         authenticating: context.payloadAAD)
        let newEnv: DeterministicCBOR.Value = .map([
            0: .uint(1),
            1: .bstr(newNonce),
            2: .bstr(sealedBox.ciphertext),
            3: .bstr(sealedBox.tag),
        ])
        return try DeterministicCBOR.encode(newEnv)
    }

    private func makeContext() throws -> StreamEnvelopeCrypto.PublicationContext {
        try StreamEnvelopeCrypto.PublicationContext(
            worldID: worldID,
            clickID: clickID,
            clientPublicationID: publicationID,
            publisherAccountID: accountID,
            publisherDeviceID: deviceID,
            rootExpiresAt: 1_700_000_000,
            consentEpoch: 0,
            subjectTags: [subjectTag])
    }

    private static func makeTestJPEG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = ctx.makeImage()
        else { throw StreamStillWire.WireError.unreadableImage }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, "public.jpeg" as CFString, 1, nil)
        else { throw StreamStillWire.WireError.unreadableImage }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw StreamStillWire.WireError.unreadableImage }
        return data as Data
    }
}
