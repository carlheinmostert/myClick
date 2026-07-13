import CoreGraphics
import CryptoKit
import ImageIO
import XCTest
@testable import MyClick

final class StreamEnvelopeCryptoTests: XCTestCase {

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

    func test_aad_bindsPublisherDevice() throws {
        let context = try makeContext()
        let otherDevice = UUID(uuidString: "88888888-8888-4888-8888-888888888888")!
        let other = try StreamEnvelopeCrypto.PublicationContext(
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

    private func makeContext() throws -> StreamEnvelopeCrypto.PublicationContext {
        try StreamEnvelopeCrypto.PublicationContext(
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
