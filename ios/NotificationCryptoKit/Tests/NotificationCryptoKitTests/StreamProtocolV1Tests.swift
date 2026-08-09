import CryptoKit
import XCTest
@testable import NotificationCryptoKit

final class StreamProtocolV1Tests: XCTestCase {
    private let worldID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let clickID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let publicationID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    private let publisherAccountID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    private let publisherDeviceID = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!

    func testCanonicalPublicationAADMatchesProtocolVector() throws {
        let tags = [
            UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!,
            UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!,
        ]
        let context = try StreamV1PublicationContext(
            worldID: worldID,
            clickID: clickID,
            clientPublicationID: publicationID,
            publisherAccountID: publisherAccountID,
            publisherDeviceID: publisherDeviceID,
            rootExpiresAt: 1_700_000_000,
            consentEpoch: 42,
            subjectTags: tags)

        XCTAssertEqual(
            context.subjectTagDigest.hex,
            "59dadaf224949154b38a7e85be1a01fc68d1f0b7d15ebe24fb00a19b48b4e14f")
        XCTAssertEqual(
            context.baseAAD.hex,
            "0000001d6d79636c69636b2e73747265616d2e7075626c69636174696f6e2e7631"
                + "0000000400000001"
                + "0000001011111111111141118111111111111111"
                + "0000001022222222222242228222222222222222"
                + "0000001033333333333343338333333333333333"
                + "0000001044444444444444448444444444444444"
                + "0000001055555555555545558555555555555555"
                + "00000008000000006553f100"
                + "00000008000000000000002a"
                + "0000002059dadaf224949154b38a7e85be1a01fc68d1f0b7d15ebe24fb00a19b48b4e14f")
        XCTAssertEqual(
            context.payloadAAD.hex,
            "000000c9" + context.baseAAD.hex + "000000077061796c6f6164")
    }

    func testStreamEnvelopeUsesExactDeterministicCBORShape() throws {
        let envelope = try StreamV1Envelope(
            nonce: Data(0..<12),
            ciphertext: Data([0xaa, 0xbb, 0xcc]),
            tag: Data(repeating: 0xdd, count: 16),
            kind: .payload)

        XCTAssertEqual(
            envelope.canonicalBytes.hex,
            "a40001014c000102030405060708090a0b0243aabbcc0350"
                + String(repeating: "dd", count: 16))
        XCTAssertEqual(
            try StreamV1Envelope.decode(envelope.canonicalBytes, kind: .payload),
            envelope)
    }

    func testStreamEnvelopeRejectsUnknownNoncanonicalAndTrailingFields() throws {
        let valid = try StreamV1Envelope(
            nonce: Data(repeating: 1, count: 12),
            ciphertext: Data([2]),
            tag: Data(repeating: 3, count: 16),
            kind: .payload).canonicalBytes

        var unknown = valid
        unknown[0] = 0xa5
        unknown.append(contentsOf: [0x04, 0x00])
        XCTAssertThrowsError(try StreamV1Envelope.decode(unknown, kind: .payload))

        var noncanonicalVersion = valid
        noncanonicalVersion.replaceSubrange(2...2, with: [0x18, 0x01])
        XCTAssertThrowsError(try StreamV1Envelope.decode(noncanonicalVersion, kind: .payload))

        XCTAssertThrowsError(
            try StreamV1Envelope.decode(valid + Data([0xf6]), kind: .payload))
    }

    func testStillManifestMatchesClosedV1CDDLVector() throws {
        let context = try StreamV1PublicationContext(
            worldID: worldID,
            clickID: clickID,
            clientPublicationID: publicationID,
            publisherAccountID: publisherAccountID,
            publisherDeviceID: publisherDeviceID,
            rootExpiresAt: 1_700_000_000,
            consentEpoch: 42,
            subjectTags: [])
        let component = try StreamV1StillComponent(
            mediaBytes: Data([0xff, 0xd8, 0xff, 0xd9]),
            encodedWidth: 1,
            encodedHeight: 1,
            codec: .jpeg,
            orientation: 1,
            cleanAperture: .fullImage(width: 1, height: 1))
        let manifest = try StreamV1MediaManifest(
            context: context,
            sidecarDigest: Data(repeating: 0x22, count: 32),
            component: component)

        let expected = [
            "ad00010100025011111111111141118111111111111111",
            "035022222222222242228222222222222222",
            "045033333333333343338333333333333333",
            "055044444444444444448444444444444444",
            "065055555555555545558555555555555555",
            "071a6553f10008182a",
            "095820df3f619804a92fdb4057192dc43dd748ea778adc52bc498ce80524c014b81119",
            "0a582032461d5bd1773012acef0ba15636752949bd7c2ce50f9172159d9f56cf0dd9af",
            "0b5820", String(repeating: "22", count: 32),
            "0ca800000144ffd8ffd90201030104000501",
            "068400001a000100001a00010000",
            "07861a0001000000001a000100000000",
        ].joined()
        XCTAssertEqual(manifest.canonicalBytes.hex, expected)
        XCTAssertEqual(
            try StreamV1MediaManifest.decode(
                manifest.canonicalBytes,
                expectedContext: context),
            manifest)
    }

    func testObservationSidecarIsDeterministicAndDigestCoupled() throws {
        let component = try StreamV1StillComponent(
            mediaBytes: Data([0xff, 0xd8, 0xff, 0xd9]),
            encodedWidth: 1,
            encodedHeight: 1,
            codec: .jpeg,
            orientation: 1,
            cleanAperture: .fullImage(width: 1, height: 1))
        let observation = try StreamV1StillObservation(
            stillComponent: component,
            subjects: [
                .init(
                    subjectTagIndex: 0,
                    verdict: .keep,
                    recipe: .keep(rendererVersion: 1),
                    normalizedBox: .init(x: 0, y: 0, width: 65_535, height: 65_535),
                    mask: .init(width: 1, height: 1, runs: [0, 1])),
            ])
        let sidecar = try StreamV1ObservationSidecar(
            mediaDigest: component.mediaDigest,
            generationNonce: Data(0..<16),
            component: observation)

        XCTAssertEqual(
            sidecar.generationRecordDigest.hex,
            "cda53fc0173d1a80a55c40cffad0f996afd3239c6ec86146072fa220626338cc")
        XCTAssertEqual(
            SHA256.hash(data: sidecar.canonicalBytes).data.hex,
            "2cb3bcf13212242e79e3e28df09224a8b44fad4e354b3710c7e9de96a9bb5722")
        XCTAssertEqual(
            try StreamV1ObservationSidecar.decode(
                sidecar.canonicalBytes,
                expectedMediaDigest: component.mediaDigest,
                expectedStillComponent: component,
                expectedSubjectCount: 1),
            sidecar)
    }

    func testSealOpenUsesPurposeKeysAndEveryBoundDeliveryField() throws {
        let tag = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!
        let context = try StreamV1PublicationContext(
            worldID: worldID,
            clickID: clickID,
            clientPublicationID: publicationID,
            publisherAccountID: publisherAccountID,
            publisherDeviceID: publisherDeviceID,
            rootExpiresAt: 1_700_000_000,
            consentEpoch: 42,
            subjectTags: [tag])
        let component = try StreamV1StillComponent(
            mediaBytes: Data([0xff, 0xd8, 0xff, 0xd9]),
            encodedWidth: 1,
            encodedHeight: 1,
            codec: .jpeg,
            orientation: 1,
            cleanAperture: .fullImage(width: 1, height: 1))
        let observation = try StreamV1StillObservation(
            stillComponent: component,
            subjects: [
                .init(
                    subjectTagIndex: 0,
                    verdict: .keep,
                    recipe: .keep(rendererVersion: 1),
                    normalizedBox: .init(x: 0, y: 0, width: 65_535, height: 65_535),
                    mask: .init(width: 1, height: 1, runs: [0, 1])),
            ])
        let sidecar = try StreamV1ObservationSidecar(
            mediaDigest: component.mediaDigest,
            generationNonce: Data(repeating: 0x77, count: 16),
            component: observation)
        let epochID = UUID(uuidString: "66666666-6666-4666-8666-666666666666")!
        let groupKeyVersionID = UUID(uuidString: "77777777-7777-4777-8777-777777777777")!
        let blobKey = SymmetricKey(data: Data((0..<32).map(UInt8.init)))
        let epochKey = SymmetricKey(data: Data((32..<64).map(UInt8.init)))

        let sealed = try StreamV1Crypto.seal(
            context: context,
            component: component,
            sidecar: sidecar,
            streamEpochID: epochID,
            streamEpochGeneration: 9,
            groupKeyVersionID: groupKeyVersionID,
            blobKey: blobKey,
            streamEpochKey: epochKey,
            payloadNonce: Data(repeating: 0x11, count: 12),
            sidecarNonce: Data(repeating: 0x22, count: 12),
            wrapNonce: Data(repeating: 0x33, count: 12))
        let delivery = try StreamV1DeliveryRecord(
            context: context,
            streamEpochID: epochID,
            streamEpochGeneration: 9,
            groupKeyVersionID: groupKeyVersionID)

        let opened = try StreamV1Crypto.open(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            keyWrap: sealed.keyWrap,
            delivery: delivery,
            streamEpochKey: epochKey,
            validateStill: { bytes, codec, width, height in
                bytes == component.mediaBytes && codec == .jpeg && width == 1 && height == 1
            })
        XCTAssertEqual(opened.component, component)
        XCTAssertEqual(opened.sidecar, sidecar)

        XCTAssertThrowsError(try StreamV1Crypto.open(
            payloadEnvelope: sealed.sidecarEnvelope,
            sidecarEnvelope: sealed.payloadEnvelope,
            keyWrap: sealed.keyWrap,
            delivery: delivery,
            streamEpochKey: epochKey,
            validateStill: { _, _, _, _ in true }))

        let wrongContext = try StreamV1PublicationContext(
            worldID: worldID,
            clickID: clickID,
            clientPublicationID: publicationID,
            publisherAccountID: publisherAccountID,
            publisherDeviceID: UUID(uuidString: "88888888-8888-4888-8888-888888888888")!,
            rootExpiresAt: 1_700_000_000,
            consentEpoch: 42,
            subjectTags: [tag])
        let wrongDelivery = try StreamV1DeliveryRecord(
            context: wrongContext,
            streamEpochID: epochID,
            streamEpochGeneration: 9,
            groupKeyVersionID: groupKeyVersionID)
        XCTAssertThrowsError(try StreamV1Crypto.open(
            payloadEnvelope: sealed.payloadEnvelope,
            sidecarEnvelope: sealed.sidecarEnvelope,
            keyWrap: sealed.keyWrap,
            delivery: wrongDelivery,
            streamEpochKey: epochKey,
            validateStill: { _, _, _, _ in true }))
    }
}

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private extension SHA256.Digest {
    var data: Data { Data(self) }
}
