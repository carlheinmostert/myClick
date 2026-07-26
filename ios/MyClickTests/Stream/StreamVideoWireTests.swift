import NotificationCryptoKit
import XCTest
@testable import MyClick

final class StreamVideoWireTests: XCTestCase {

    func test_deterministicCBOR_roundTrip_sortedMap() throws {
        let value = DeterministicCBOR.Value.map([
            3: .uint(9),
            0: .bool(true),
            1: .bstr(Data([1, 2, 3])),
            2: .array([.uint(1), .uint(2)])
        ])
        let encoded = try DeterministicCBOR.encode(value)
        // Keys must be ascending: 0,1,2,3 — so a re-encode of a decoded map is byte-identical.
        let decoded = try DeterministicCBOR.decode(encoded)
        let again = try DeterministicCBOR.encode(decoded)
        XCTAssertEqual(encoded, again)
    }

    func test_videoComponent_roundTrip_extractsMovie() throws {
        let movie = Data("ftyp".utf8) + Data(repeating: 7, count: 32)
        // Bypass AV probe: encode a synthetic component and decode the bstr.
        let caps = StreamVideoWire.MeasuredCaps(
            width: 1280, height: 720, codec: .avc1, timescale: 600,
            durationTicks: 3000, presentedFrames: 90, hasAudio: true)
        let component = try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps)
        let extracted = try StreamVideoWire.decodeVideoComponentMovie(component)
        XCTAssertEqual(extracted, movie)
        // Raw MOV is not a component.
        XCTAssertThrowsError(try StreamVideoWire.decodeVideoComponentMovie(movie))
    }

    /// AN4 Part 2 — the manifest's audio-capability bit (CBOR key 8) now comes BACK out of the decoder.
    ///
    /// It was always written and always mandatory on decode, but it was pattern-matched purely as a type
    /// check (`case .bool(_)`) and the value discarded, which is why no UI could read it. This pins the round
    /// trip in BOTH directions, because a decoder that hardcoded either answer would pass a one-sided test.
    /// Nothing about the encoding changed, so an already-published clip decodes exactly as before — which the
    /// unchanged `decodeVideoComponentMovie` assertions above are the check on.
    func test_videoComponent_roundTrip_carriesTheAudioBit_bothWays() throws {
        let movie = Data("ftyp".utf8) + Data(repeating: 7, count: 32)
        func caps(hasAudio: Bool) -> StreamVideoWire.MeasuredCaps {
            StreamVideoWire.MeasuredCaps(width: 1280, height: 720, codec: .avc1, timescale: 600,
                                        durationTicks: 3000, presentedFrames: 90, hasAudio: hasAudio)
        }

        let withSound = try StreamVideoWire.decodeVideoComponent(
            try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps(hasAudio: true)))
        XCTAssertEqual(withSound.movie, movie)
        XCTAssertTrue(withSound.hasAudio)

        let silent = try StreamVideoWire.decodeVideoComponent(
            try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps(hasAudio: false)))
        XCTAssertEqual(silent.movie, movie)
        XCTAssertFalse(silent.hasAudio)

        // The thin wrapper every existing call site uses must still return exactly the movie bytes.
        XCTAssertEqual(try StreamVideoWire.decodeVideoComponentMovie(
            try StreamVideoWire.encodeVideoComponent(movie: movie, caps: caps(hasAudio: true))), movie)
    }

    func test_observationSidecar_isCBOR_notFaceRegionJSON() throws {
        let movie = Data(repeating: 3, count: 64)
        let caps = StreamVideoWire.MeasuredCaps(
            width: 1280, height: 720, codec: .hvc1, timescale: 600,
            durationTicks: 1800, presentedFrames: 60, hasAudio: false)
        let person = UUID()
        let track = VideoTrack(
            id: UUID(),
            observations: [
                VideoTrackObservation(frameIndex: 0, rect: CGRect(x: 10, y: 20, width: 100, height: 120),
                                      isMatch: true, similarity: 0.9, personID: person, personName: "A",
                                      associationAmbiguous: false)
            ],
            personID: person,
            personName: "A",
            verdict: .keep)
        let timeline = VideoTrackTimeline(tracks: [track])
        let sidecar = try StreamVideoWire.encodeObservationSidecar(
            movie: movie, caps: caps, faces: [], blurredPersonIDs: [], timeline: timeline)
        // Must be CBOR map (major type 5), not JSON `{`.
        XCTAssertEqual(sidecar.first.map { $0 >> 5 }, 5)
        XCTAssertNotEqual(sidecar.first, UInt8(ascii: "{"))
        // Decode top-level shape.
        guard case let .map(map) = try DeterministicCBOR.decode(sidecar),
              case let .uint(version)? = map[0],
              case let .bstr(digest)? = map[1],
              case let .bstr(nonce)? = map[2],
              case .map = map[4]
        else {
            return XCTFail("expected observation-sidecar-video-v1 map")
        }
        XCTAssertEqual(version, 1)
        XCTAssertEqual(digest.count, 32)
        XCTAssertEqual(nonce.count, 16)
    }

    func test_byteCeiling_rejectsOversize() {
        let huge = Data(repeating: 1, count: StreamVideoWire.maxEncodedBytes + 1)
        XCTAssertThrowsError(try StreamVideoWire.measureAndValidate(movie: huge)) { error in
            guard let wire = error as? StreamVideoWire.WireError,
                  case .overByteCap = wire else {
                return XCTFail("expected overByteCap, got \(error)")
            }
        }
    }
}
