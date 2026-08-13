import XCTest
import CoreGraphics
import CoreImage
import ImageIO
@testable import MyClick

/// THE CONTRACT BETWEEN A CAPTURE THAT NO LONGER BAKES AND A RENDER THAT NOW DOES (AN4 A24).
///
/// The camera used to run a CoreImage pass on every recorded frame — orient upright, centre-crop to the
/// photographer's aspect, scale to the quality ceiling — inside a 33 ms budget it did not fit; roughly a quarter
/// of every clip's frames were lost to `FrameWasLate`. That pass moved into `VideoRenderWorker.streamFrames`, and
/// `CaptureGeometry` is what carries the three values across.
///
/// WHAT THESE TESTS ARE FOR. The failure this change can produce is not a crash — it is a clip that renders at a
/// slightly different size, or in a different orientation, than it used to, and looks entirely plausible. So the
/// assertion is EQUALITY AGAINST THE OLD ARITHMETIC, expressed the way the recorder used to express it:
/// `fittedEvenDimensions(size: <cropped upright extent>, …)`. If someone simplifies the derivation and the two
/// stop agreeing, this is the tripwire.
final class CaptureGeometryTests: XCTestCase {

    // MARK: - The size the render must land on IS the size capture used to bake

    /// THE ROUND TRIP. For every orientation the capture lane can produce and every aspect the Format offers,
    /// `renderedSize(forSourceSize:)` must equal what the recorder's old three lines produced from the same
    /// inputs — `.oriented(upright)` -> `CaptureAspectCrop.crop` -> `fittedEvenDimensions`.
    ///
    /// The old arithmetic is re-run here THROUGH A REAL `CIImage`, not re-implemented: the point is to pin the
    /// derivation against the actual CoreImage behaviour (which axis `.oriented` transposes, what extent
    /// `cropped(to:)` leaves), because a hand-written model of CoreImage would agree with a wrong derivation just
    /// as happily as with a right one.
    func test_renderedSize_equalsTheFittedEvenDimensionsCaptureUsedToBake() throws {
        // A non-square sensor size, so any dropped or transposed axis shows up. 1920x1080 is what the recording
        // lane actually delivers; 1440x1080 covers the 4:3 sensor case.
        let sourceSizes = [CGSize(width: 1920, height: 1080), CGSize(width: 1440, height: 1080)]
        // Every value `CameraSession.captureOrientation(for:position:)` can return — pinned never-mirrored by
        // `CameraOrientationTests`, but both quarter-turns are covered here because they are what transpose.
        let orientations: [CGImagePropertyOrientation] = [.up, .down, .left, .right]
        let quality = VideoCaptureQuality.good

        for sourceSize in sourceSizes {
            for upright in orientations {
                for aspect in CaptureAspectRatio.allCases {
                    let format = VideoRecordingFormat.make(aspect: aspect, quality: quality)
                    let geometry = CaptureGeometry.deferred(upright: upright,
                                                            aspect: aspect,
                                                            maxLongEdge: format.maxLongEdge,
                                                            maxShortEdge: format.maxShortEdge)

                    // THE OLD CAPTURE ARITHMETIC, verbatim from what `VideoSampleRecorder.append` used to run.
                    let source = CIImage(color: .gray)
                        .cropped(to: CGRect(origin: .zero, size: sourceSize))
                    let cropped = CaptureAspectCrop.crop(source.oriented(upright), to: aspect)
                    let expected = CaptureAspectCrop.fittedEvenDimensions(size: cropped.extent.size,
                                                                          maxLongEdge: format.maxLongEdge,
                                                                          maxShortEdge: format.maxShortEdge)

                    let derived = try XCTUnwrap(geometry.renderedSize(forSourceSize: sourceSize),
                                                "a .deferred geometry must derive a size")
                    XCTAssertEqual(derived.width, expected.width,
                                   "width drifted for \(aspect) / \(upright.rawValue) / \(sourceSize)")
                    XCTAssertEqual(derived.height, expected.height,
                                   "height drifted for \(aspect) / \(upright.rawValue) / \(sourceSize)")

                    // …and the frame `prepare` actually hands the render must BE that size, or the writer's
                    // dimensions and its input disagree and the adaptor rejects every frame.
                    let (prepared, bounds) = geometry.prepare(source)
                    XCTAssertEqual(Int(bounds.width), expected.width)
                    XCTAssertEqual(Int(bounds.height), expected.height)
                    XCTAssertEqual(prepared.extent.width, bounds.width, accuracy: 0.5)
                    XCTAssertEqual(prepared.extent.height, bounds.height, accuracy: 0.5)
                }
            }
        }
    }

    /// A PORTRAIT CLIP MUST COME OUT TALL. The single most consequential case, called out on its own because the
    /// whole-matrix test above would still pass if `uprightSize` forgot to transpose AND the old arithmetic were
    /// re-implemented with the same mistake. Here the expectation is written down as a literal.
    ///
    /// A 1920x1080 sensor frame recorded in portrait (`.right`) is upright 1080x1920; cropped to 4:3 that is
    /// 1080x1440; and `.good` fits inside its ceiling unchanged.
    func test_renderedSize_portraitFourByThree_isTallNotWide() throws {
        let format = VideoRecordingFormat.make(aspect: .fourByThree, quality: .good)
        let geometry = CaptureGeometry.deferred(upright: .right, aspect: .fourByThree,
                                                maxLongEdge: format.maxLongEdge,
                                                maxShortEdge: format.maxShortEdge)
        let derived = try XCTUnwrap(geometry.renderedSize(forSourceSize: CGSize(width: 1920, height: 1080)))
        XCTAssertLessThan(derived.width, derived.height,
                          "a portrait capture must render TALL — a landscape result here is the 90-degree bug")
        XCTAssertEqual(CGFloat(derived.width) / CGFloat(derived.height), 3.0 / 4.0, accuracy: 0.01)
    }

    /// `.legacyPreBaked` DERIVES NOTHING AND CHANGES NOTHING. The render reads a nil here as "use the movie's own
    /// natural size and preferred transform", which is the branch every already-final movie takes.
    func test_legacyPreBaked_derivesNoSize_andPreparesTheFrameUntouched() {
        let source = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 96))
        XCTAssertNil(CaptureGeometry.legacyPreBaked.renderedSize(forSourceSize: CGSize(width: 128, height: 96)))
        let (prepared, bounds) = CaptureGeometry.legacyPreBaked.prepare(source)
        XCTAssertEqual(bounds, source.extent)
        XCTAssertEqual(prepared.extent, source.extent)
    }

    // MARK: - It has to survive the sidecar

    /// THE SEALED FORM ROUND-TRIPS. The geometry is useless if it cannot come back out of the encrypted sidecar
    /// exactly as it went in — a clip whose orientation decoded wrong would render sideways with no error
    /// anywhere. Encoded through `JSONEncoder`/`JSONDecoder`, which is what `PocketJournal` uses.
    func test_captureGeometry_survivesTheSidecarEncoding() throws {
        for geometry: CaptureGeometry in [
            .legacyPreBaked,
            .deferred(upright: .right, aspect: .fourByThree, maxLongEdge: 1920, maxShortEdge: 1440),
            .deferred(upright: .up, aspect: .sixteenByNine, maxLongEdge: 3840, maxShortEdge: 2160),
            .deferred(upright: .left, aspect: .oneByOne, maxLongEdge: 1080, maxShortEdge: 1080),
        ] {
            let data = try JSONEncoder().encode(geometry)
            XCTAssertEqual(try JSONDecoder().decode(CaptureGeometry.self, from: data), geometry)
        }
    }

    /// AN UNREADABLE GEOMETRY THROWS RATHER THAN DECODING TO SOMETHING PLAUSIBLE. Both halves: a `kind` we do not
    /// know, and an orientation raw value outside the enum. Either one silently defaulting is a clip rendered in
    /// a framing nobody chose.
    ///
    /// THE ORIENTATION HALF CAUGHT A REAL DEFECT ON ITS FIRST RUN, which is why it is written this way.
    /// `CaptureGeometry`'s decoder was originally guarded with the obvious
    /// `guard let upright = CGImagePropertyOrientation(rawValue: raw)` — and that guard is DEAD CODE.
    /// `CGImagePropertyOrientation` is an imported non-exhaustive C enum, so its failable initialiser accepts any
    /// `UInt32` and returns a value with no matching case; raw value 99 decoded happily and rendered as upright.
    /// The decoder now checks membership in the eight declared orientations explicitly. Keep this assertion: it
    /// is the only thing standing between a corrupt sidecar and a silently sideways clip.
    func test_captureGeometry_refusesAnUnreadableSidecar() {
        let unknownKind = Data(#"{"kind":"somethingElse"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(CaptureGeometry.self, from: unknownKind))

        let badOrientation = Data(
            #"{"kind":"deferred","uprightOrientation":99,"aspect":"4:3","maxLongEdge":1920,"maxShortEdge":1440}"#
                .utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(CaptureGeometry.self, from: badOrientation))
    }

    /// IT RIDES THE WHOLE RECORD, and a record written before the field existed still decodes. The additive
    /// -optional shape is what every other sidecar field uses; this pins that this one kept it, because a
    /// non-optional would make every legacy sidecar in the pocket un-decodable at once.
    func test_pocketRecord_carriesGeometry_andLegacySidecarsWithoutItStillDecode() throws {
        let record = PocketRecord(
            id: UUID(), state: .rendering, createdAt: Date(), decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: Data([1, 2, 3]), originalBlob: "o", renderBlob: "r",
            faces: [],
            originalVideoBlob: "v",
            captureGeometry: .deferred(upright: .right, aspect: .fourByThree,
                                       maxLongEdge: 1920, maxShortEdge: 1440))
        let roundTripped = try JSONDecoder().decode(PocketRecord.self,
                                                    from: try JSONEncoder().encode(record))
        XCTAssertEqual(roundTripped.captureGeometry, record.captureGeometry)

        // A sidecar written before the key existed: the key is simply absent.
        var asObject = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(record)) as? [String: Any])
        asObject.removeValue(forKey: "captureGeometry")
        let legacyBytes = try JSONSerialization.data(withJSONObject: asObject)
        XCTAssertNil(try JSONDecoder().decode(PocketRecord.self, from: legacyBytes).captureGeometry)
    }
}
