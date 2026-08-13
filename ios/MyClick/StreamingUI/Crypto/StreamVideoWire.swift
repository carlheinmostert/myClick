import AVFoundation
import CoreGraphics
import CoreMedia
import CryptoKit
import Foundation
import NotificationCryptoKit

/// PROTOCOL §11.2.1 whole-file Stream video wire helpers.
///
/// Caps, `video-component-v1`, and `observation-sidecar-video-v1` land here. Outer seal for new
/// video publishes is `StreamEnvelopeCrypto` (`stream-envelope-v1` + HKDF `K_payload`/`K_sidecar`
/// + Stream-epoch wrap). Stills use the same envelope plane via `StreamStillWire`.
/// Video MUST NOT seal raw MOV bytes or still `FaceRegionSidecar` JSON.
enum StreamVideoWire {

    // The §11.2.1 duration / resolution / byte caps are sourced from the SINGLE `StreamDistributionCap` so the
    // recording countdown, the publish gate/trim, and this validator can never drift (a future bolt-on that
    // lifts the cap changes one place). `maxPresentedFrames` stays an independent belt-and-braces frame ceiling.
    static let maxEncodedBytes = StreamDistributionCap.current.maxEncodedBytes
    static let maxDurationSeconds: Double = StreamDistributionCap.current.maxDurationSeconds
    static let maxPresentedFrames = 300
    static let maxLongEdge = StreamDistributionCap.current.maxLongEdge
    static let maxShortEdge = StreamDistributionCap.current.maxShortEdge

    enum Codec: UInt64, Equatable {
        case avc1 = 0
        case hvc1 = 1
    }

    struct MeasuredCaps: Equatable {
        let width: Int
        let height: Int
        let codec: Codec
        let timescale: UInt32
        let durationTicks: UInt64
        let presentedFrames: Int
        let hasAudio: Bool
    }

    enum WireError: Error, Equatable, CustomStringConvertible {
        case overByteCap(Int)
        case overDuration
        case overFrameCount(Int)
        case overResolution(width: Int, height: Int)
        case unsupportedCodec
        case unreadableMovie
        case malformedComponent
        case malformedSidecar

        var description: String {
            switch self {
            case let .overByteCap(n): return "Stream video exceeds 16 MiB (\(n) bytes)"
            case .overDuration: return "Stream video exceeds 10 s"
            case let .overFrameCount(n): return "Stream video exceeds 300 frames (\(n))"
            case let .overResolution(w, h): return "Stream video exceeds 1080p (\(w)x\(h))"
            case .unsupportedCodec: return "Stream video codec must be avc1 or hvc1"
            case .unreadableMovie: return "Stream video MOV is not readable"
            case .malformedComponent: return "Stream video-component-v1 malformed"
            case .malformedSidecar: return "Stream observation-sidecar-video-v1 malformed"
            }
        }
    }

    // MARK: - Caps

    /// Probe a candidate MOV against the pinned §11.2.1 production caps. Fail-closed.
    static func measureAndValidate(movie: Data) throws -> MeasuredCaps {
        guard movie.count >= 1, movie.count <= maxEncodedBytes else {
            throw WireError.overByteCap(movie.count)
        }
        let directory = FileManager.default.temporaryDirectory
        let url = directory.appendingPathComponent("stream-cap-\(UUID().uuidString).mov")
        try FileProtection.writeProtected(movie, to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let asset = AVURLAsset(url: url)
        let videoTracks = try syncLoadTracks(asset, mediaType: .video)
        guard let track = videoTracks.first else { throw WireError.unreadableMovie }

        let duration = try syncLoadDuration(asset)
        let timescale = UInt32(clamping: duration.timescale > 0 ? duration.timescale : 600)
        let durationSeconds = duration.seconds
        guard durationSeconds.isFinite, durationSeconds > 0, durationSeconds <= maxDurationSeconds else {
            throw WireError.overDuration
        }
        let durationTicks = UInt64(clamping: max(duration.value, 1))

        let native = try syncLoadNaturalSize(track)
        let transform = (try? syncLoadPreferredTransform(track)) ?? .identity
        let display = CGRect(origin: .zero, size: native).applying(transform)
        let width = max(1, Int(abs(display.width).rounded()))
        let height = max(1, Int(abs(display.height).rounded()))
        let longEdge = max(width, height)
        let shortEdge = min(width, height)
        guard longEdge <= maxLongEdge, shortEdge <= maxShortEdge else {
            throw WireError.overResolution(width: width, height: height)
        }

        let codec = try resolveCodec(track)
        let fps = Double((try? syncLoadNominalFrameRate(track)) ?? 0)
        let presented: Int
        if fps > 0 {
            presented = max(1, Int((durationSeconds * fps).rounded(.up)))
        } else {
            // Fail closed on unknown rate: assume 30 fps upper bound for the duration gate.
            presented = max(1, Int((durationSeconds * 30).rounded(.up)))
        }
        guard presented <= maxPresentedFrames else {
            throw WireError.overFrameCount(presented)
        }

        let hasAudio = !((try? syncLoadTracks(asset, mediaType: .audio)) ?? []).isEmpty
        return MeasuredCaps(width: width, height: height, codec: codec, timescale: timescale,
                            durationTicks: durationTicks, presentedFrames: presented, hasAudio: hasAudio)
    }

    // MARK: - video-component-v1

    /// Encode `video-component-v1` CBOR (kind-tagged MOV — not raw bytes on the wire).
    static func encodeVideoComponent(movie: Data, caps: MeasuredCaps) throws -> Data {
        let map: [UInt64: DeterministicCBOR.Value] = [
            0: .uint(1), // video-kind-v1
            1: .bstr(movie),
            2: .uint(UInt64(caps.width)),
            3: .uint(UInt64(caps.height)),
            4: .uint(caps.codec.rawValue),
            5: .uint(UInt64(caps.timescale)),
            6: .uint(caps.durationTicks),
            7: .uint(UInt64(caps.presentedFrames)),
            8: .bool(caps.hasAudio)
        ]
        return try DeterministicCBOR.encode(.map(map))
    }

    /// Extract MOV bytes from a sealed plaintext that is either `video-component-v1` CBOR or a legacy raw MOV.
    static func extractMoviePlaintext(_ plaintext: Data) throws -> Data {
        if let movie = try? decodeVideoComponentMovie(plaintext) {
            return movie
        }
        // Legacy tip / ORTU raw MOV — only accept when it looks like QuickTime and validates.
        guard looksLikeQuickTime(plaintext) else { throw WireError.malformedComponent }
        _ = try measureAndValidate(movie: plaintext)
        return plaintext
    }

    /// Decode `video-component-v1` and return BOTH the MOV bytes and the manifest's audio-capability bit.
    ///
    /// Key 8 was already MANDATORY on this decode path — it was pattern-matched purely as a type check
    /// (`case .bool(_)`) and the value thrown away, which is why no UI could read it. Surfacing it changes
    /// nothing about the wire: the same field, the same encoder, the same validation.
    ///
    /// TREAT `hasAudio` AS A HINT, NEVER A GUARANTEE. The WRITE side (`measureAndValidate`) resolves it with
    /// `try?`, so an asset-load failure at publish time stamps `hasAudio: false` on a clip that does have
    /// sound. The Stream UI therefore reads the ASSET rather than this bit — see
    /// `StreamViewModel.videoHasAudio`, which also covers the X71 video-cache path where a re-opened clip
    /// never reaches this decoder at all.
    static func decodeVideoComponent(_ data: Data) throws -> (movie: Data, hasAudio: Bool) {
        guard case let .map(map) = try DeterministicCBOR.decode(data) else {
            throw WireError.malformedComponent
        }
        guard case let .uint(kind)? = map[0], kind == 1,
              case let .bstr(movie)? = map[1],
              case let .uint(width)? = map[2], width >= 1, width <= UInt64(maxLongEdge),
              case let .uint(height)? = map[3], height >= 1, height <= UInt64(maxLongEdge),
              case let .uint(codecRaw)? = map[4], Codec(rawValue: codecRaw) != nil,
              case let .uint(timescale)? = map[5], timescale >= 1,
              case let .uint(durationTicks)? = map[6], durationTicks >= 1,
              case let .uint(frames)? = map[7], frames >= 1, frames <= UInt64(maxPresentedFrames),
              case let .bool(hasAudio)? = map[8]
        else { throw WireError.malformedComponent }
        let longEdge = max(Int(width), Int(height))
        let shortEdge = min(Int(width), Int(height))
        guard longEdge <= maxLongEdge, shortEdge <= maxShortEdge else {
            throw WireError.overResolution(width: Int(width), height: Int(height))
        }
        guard movie.count >= 1, movie.count <= maxEncodedBytes else {
            throw WireError.overByteCap(movie.count)
        }
        return (movie, hasAudio)
    }

    /// The long-standing movie-only form, kept as a thin wrapper so every existing call site — the envelope
    /// crypto, the relay client, the Stream model's classification branches — compiles and behaves unchanged.
    static func decodeVideoComponentMovie(_ data: Data) throws -> Data {
        try decodeVideoComponent(data).movie
    }

    // MARK: - observation-sidecar-video-v1

    /// Build whole-clip `observation-sidecar-video-v1` CBOR (not still FaceRegionSidecar JSON).
    static func encodeObservationSidecar(movie: Data,
                                         caps: MeasuredCaps,
                                         faces: [FaceRecord],
                                         blurredPersonIDs: Set<UUID>,
                                         timeline: VideoTrackTimeline) throws -> Data {
        let mediaDigest = Data(SHA256.hash(data: movie))
        let generationNonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        // Local generation digest: hash of media digest || nonce (publication-local, no biometric).
        var genMaterial = Data()
        genMaterial.append(mediaDigest)
        genMaterial.append(generationNonce)
        let generationDigest = Data(SHA256.hash(data: genMaterial))

        // Subject tags: sorted unique distributable person ids that appear on the timeline/faces.
        var tagSet: [UUID] = []
        var seen = Set<UUID>()
        for track in timeline.tracks {
            if let id = track.personID, !seen.contains(id) {
                seen.insert(id)
                tagSet.append(id)
            }
        }
        for face in faces {
            if let id = face.personID, !seen.contains(id) {
                seen.insert(id)
                tagSet.append(id)
            }
        }
        tagSet.sort { $0.uuidString < $1.uuidString }
        let tagIndex = Dictionary(uniqueKeysWithValues: tagSet.enumerated().map { ($0.element, $0.offset) })

        var subjects: [DeterministicCBOR.Value] = []
        for track in timeline.tracks {
            guard let personID = track.personID, let index = tagIndex[personID] else { continue }
            let keepClear = track.editorialReveal != true
                && track.verdict == .keep
                && !blurredPersonIDs.contains(personID)
            let verdict: UInt64 = keepClear ? 0 : 1
            let recipeID: UInt64 = keepClear ? 0 : 1 // keep / gaussian
            let rect = wholeClipNormRect(track: track, caps: caps)
            let recipe: DeterministicCBOR.Value = .map([
                0: .uint(1),
                1: .uint(recipeID),
                2: .uint(1),
                3: .map([
                    0: .uint(0),
                    1: .uint(0),
                    2: .uint(0),
                    3: .uint(0),
                    4: .bstr(Data(repeating: 0, count: 16)),
                    5: .uint(recipeID)
                ])
            ])
            subjects.append(.map([
                0: .uint(UInt64(index)),
                1: .uint(verdict),
                2: recipe,
                3: .array(rect.map { .uint($0) })
            ]))
        }

        // Face-only subjects (no track) — still publish whole-clip regions when person-tagged.
        for face in faces {
            guard let personID = face.personID, let index = tagIndex[personID] else { continue }
            if timeline.tracks.contains(where: { $0.personID == personID }) { continue }
            let keepClear = !face.isHidden && !blurredPersonIDs.contains(personID)
            let verdict: UInt64 = keepClear ? 0 : 1
            let recipeID: UInt64 = keepClear ? 0 : 1
            let rect = normRect(face.rect, width: caps.width, height: caps.height)
            let recipe: DeterministicCBOR.Value = .map([
                0: .uint(1),
                1: .uint(recipeID),
                2: .uint(1),
                3: .map([
                    0: .uint(0),
                    1: .uint(0),
                    2: .uint(0),
                    3: .uint(0),
                    4: .bstr(Data(repeating: 0, count: 16)),
                    5: .uint(recipeID)
                ])
            ])
            subjects.append(.map([
                0: .uint(UInt64(index)),
                1: .uint(verdict),
                2: recipe,
                3: .array(rect.map { .uint($0) })
            ]))
        }

        let component: DeterministicCBOR.Value = .map([
            0: .uint(0),
            1: .uint(1), // video-kind-v1
            2: .uint(UInt64(caps.timescale)),
            3: .uint(caps.durationTicks),
            4: .uint(UInt64(caps.presentedFrames)),
            5: .uint(caps.codec.rawValue),
            6: .uint(UInt64(caps.width)),
            7: .uint(UInt64(caps.height)),
            8: .array(subjects)
        ])

        let sidecar: DeterministicCBOR.Value = .map([
            0: .uint(1),
            1: .bstr(mediaDigest),
            2: .bstr(generationNonce),
            3: .bstr(generationDigest),
            4: component
        ])
        return try DeterministicCBOR.encode(sidecar)
    }

    // MARK: - Geometry helpers

    private static func wholeClipNormRect(track: VideoTrack, caps: MeasuredCaps) -> [UInt64] {
        let rects = track.observations.map(\.rect)
        guard let first = rects.first else {
            return [0, 0, 0, 0]
        }
        var union = first
        for r in rects.dropFirst() { union = union.union(r) }
        return normRect(union, width: caps.width, height: caps.height)
    }

    private static func normRect(_ rect: CGRect, width: Int, height: Int) -> [UInt64] {
        let w = max(CGFloat(width), 1)
        let h = max(CGFloat(height), 1)
        func q(_ v: CGFloat) -> UInt64 {
            let clamped = min(max(v, 0), 1)
            return UInt64((clamped * 65535).rounded())
        }
        return [
            q(rect.origin.x / w),
            q(rect.origin.y / h),
            q(rect.size.width / w),
            q(rect.size.height / h)
        ]
    }

    private static func looksLikeQuickTime(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        // size(4) + 'ftyp'
        let ftyp = data.subdata(in: 4..<8)
        return ftyp == Data("ftyp".utf8)
    }

    private static func resolveCodec(_ track: AVAssetTrack) throws -> Codec {
        let descs = (try? syncLoadFormatDescriptions(track)) ?? []
        for desc in descs {
            let type = CMFormatDescriptionGetMediaSubType(desc)
            switch type {
            case kCMVideoCodecType_H264: return .avc1
            case kCMVideoCodecType_HEVC: return .hvc1
            default: continue
            }
        }
        throw WireError.unsupportedCodec
    }

    // MARK: - AVFoundation sync loaders (publish/receive worker paths)

    private static func syncLoadTracks(_ asset: AVURLAsset, mediaType: AVMediaType) throws -> [AVAssetTrack] {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<[AVAssetTrack], Error>!
        Task.detached {
            do { result = .success(try await asset.loadTracks(withMediaType: mediaType)) }
            catch { result = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try result.get()
    }

    private static func syncLoadDuration(_ asset: AVURLAsset) throws -> CMTime {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<CMTime, Error>!
        Task.detached {
            do { result = .success(try await asset.load(.duration)) }
            catch { result = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try result.get()
    }

    private static func syncLoadNaturalSize(_ track: AVAssetTrack) throws -> CGSize {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<CGSize, Error>!
        Task.detached {
            do { result = .success(try await track.load(.naturalSize)) }
            catch { result = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try result.get()
    }

    private static func syncLoadPreferredTransform(_ track: AVAssetTrack) throws -> CGAffineTransform {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<CGAffineTransform, Error>!
        Task.detached {
            do { result = .success(try await track.load(.preferredTransform)) }
            catch { result = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try result.get()
    }

    private static func syncLoadNominalFrameRate(_ track: AVAssetTrack) throws -> Float {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Float, Error>!
        Task.detached {
            do { result = .success(try await track.load(.nominalFrameRate)) }
            catch { result = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try result.get()
    }

    private static func syncLoadFormatDescriptions(_ track: AVAssetTrack) throws -> [CMFormatDescription] {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<[CMFormatDescription], Error>!
        Task.detached {
            do { result = .success(try await track.load(.formatDescriptions)) }
            catch { result = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try result.get()
    }
}
