import CryptoKit
import Foundation
import NotificationCryptoKit

/// PROTOCOL §11.2 / §11.2.1 / §11.2.3 Stream envelope — the VIDEO + LIVE half.
///
/// `StreamEnvelopeCrypto` is split across two modules (ADR-0054 §2.3). The still / transport / manifest core
/// lives in `NotificationCryptoKit` (`StreamEnvelopeCrypto.swift` there), which links Foundation + CryptoKit
/// and nothing else, so the Notification Service Extension can open a published still in its own process.
/// Everything that has to turn a `video-component-v1` back into MOV bytes lives here, in the app target,
/// because that goes through `StreamVideoWire` and AVFoundation.
///
/// The split is the enforcement mechanism for PROTOCOL §12.2 — the extension MUST NOT fetch or decrypt a MOV,
/// a Live aggregate, X11 media, or any chunked/unknown kind. Because the movie decoder is simply not in the
/// extension's binary, that is a structural bar rather than a convention a later refactor could quietly break.
///
/// The one seam back into the core is `openPublicationCore(unpackLiveComponent:)`: the app hands the core its
/// `decodeLiveComponent`, so a Live aggregate opens exactly as it always has. A caller with no video decoder
/// passes nothing and a Live manifest fails closed.
extension StreamEnvelopeCrypto {

    // MARK: - Seal

    /// Seal a video publication: media-manifest (kind=video) + observation-sidecar-video under HKDF keys.
    ///
    /// `provenanceToken` (ADR-0040 §2.4): see `sealStill` — the photographer's stamp sealed inside the payload
    /// manifest, alongside the video component, so it rides E2EE to Click members and never to the relay.
    static func sealVideo(
        context: PublicationContext,
        videoComponentCBOR: Data,
        observationSidecarCBOR: Data,
        groupKey: SymmetricKey,
        groupKeyVersionID: UUID,
        provenanceToken: String? = nil,
        blobKey: SymmetricKey = SymmetricKey(size: .bits256),
        payloadNonce: Data? = nil,
        sidecarNonce: Data? = nil,
        wrapNonce: Data? = nil
    ) throws -> SealedPublication {
        let mediaDigest = try mediaDigest(fromVideoComponent: videoComponentCBOR)
        return try sealPublication(
            context: context,
            mediaKind: 1,
            mediaDigest: mediaDigest,
            componentCBOR: videoComponentCBOR,
            observationSidecarCBOR: observationSidecarCBOR,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            provenanceToken: provenanceToken,
            blobKey: blobKey,
            payloadNonce: payloadNonce,
            sidecarNonce: sidecarNonce,
            wrapNonce: wrapNonce)
    }

    /// Seal a Live aggregate publication (PROTOCOL §11.2.3): ONE `mediaKind = 2` manifest carrying BOTH the
    /// obscured key-still component AND the obscured paired-movie component, the pairing facts, and each
    /// component's SHA-256 digest — under ONE `K_blob` with the SAME `K_payload`/`K_sidecar`/transport-wrap
    /// derivation as still/video. The manifest `media_digest` is the whole-pair aggregate
    /// `SHA-256(still_digest || movie_digest)`, so `AAD_sidecar` binds both halves at once. Both-or-nothing:
    /// the components are structurally validated here (decode throws on a malformed half); `openPublication`
    /// re-derives and re-checks both digests before it will return the pair.
    ///
    /// `stillComponentCBOR` / `movieComponentCBOR` are the already-encoded `StreamStillWire` /
    /// `StreamVideoWire` components of the obscured render. `observationSidecarCBOR` is the ONE whole-pair
    /// sidecar (§8.21.6); its own `media_digest` MUST be the whole-pair aggregate. `contentIdentifier` is the
    /// canonical lowercase UUIDv4 `output_content_identifier`; `stillImageTimescale`/`stillImageTimeValue` are
    /// the `still_image_time` marker `P_output_still` (CMTime value/timescale). `provenanceToken` rides sealed
    /// inside the payload manifest exactly as for `sealStill`/`sealVideo` (ADR-0040 §2.4); `nil` omits it.
    static func sealLive(
        context: PublicationContext,
        stillComponentCBOR: Data,
        movieComponentCBOR: Data,
        observationSidecarCBOR: Data,
        contentIdentifier: UUID,
        stillImageTimescale: UInt32,
        stillImageTimeValue: UInt64,
        groupKey: SymmetricKey,
        groupKeyVersionID: UUID,
        provenanceToken: String? = nil,
        blobKey: SymmetricKey = SymmetricKey(size: .bits256),
        payloadNonce: Data? = nil,
        sidecarNonce: Data? = nil,
        wrapNonce: Data? = nil
    ) throws -> SealedPublication {
        // Digest each component over its EXACT media bytes (the decode helpers also validate each half's
        // structure/caps and throw on a malformed component — fail closed before any seal).
        let stillBytes = try StreamStillWire.decodeStillComponentJPEG(stillComponentCBOR)
        let movieBytes = try StreamVideoWire.decodeVideoComponentMovie(movieComponentCBOR)
        let stillDigest = Data(SHA256.hash(data: stillBytes))
        let movieDigest = Data(SHA256.hash(data: movieBytes))
        // Whole-pair aggregate = the manifest `media_digest` for a Live (bound in the manifest and AAD_sidecar).
        let aggregateDigest = Data(SHA256.hash(data: stillDigest + movieDigest))
        let liveComponent = try encodeLiveComponent(
            stillComponentCBOR: stillComponentCBOR,
            movieComponentCBOR: movieComponentCBOR,
            contentIdentifier: contentIdentifier,
            stillImageTimescale: stillImageTimescale,
            stillImageTimeValue: stillImageTimeValue,
            stillDigest: stillDigest,
            movieDigest: movieDigest)
        return try sealPublication(
            context: context,
            mediaKind: 2,
            mediaDigest: aggregateDigest,
            componentCBOR: liveComponent,
            observationSidecarCBOR: observationSidecarCBOR,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            provenanceToken: provenanceToken,
            blobKey: blobKey,
            payloadNonce: payloadNonce,
            sidecarNonce: sidecarNonce,
            wrapNonce: wrapNonce)
    }

    // MARK: - Open

    /// Open any v1 Stream envelope (still, video, or Live aggregate). Fail-loud on unknown kind.
    ///
    /// This is the app target's full open: `openPublicationCore` with this module's Live unpacker supplied,
    /// so a `mediaKind = 2` aggregate comes back with both halves and its pairing, exactly as before the
    /// ADR-0054 §2.3 split. Every in-app receive path enters here.
    ///
    /// `expectedWorldID` (AN6, §2.1 / §11.2.1) is this client's resolved+pinned deployment world. When
    /// non-nil, the publication's bound `world_id` — reconstructed from the transport binding — MUST equal
    /// it, or the open fails closed with ``StreamEnvelopeCrypto/Error/worldMismatch``. This is the
    /// receive-side enforcement of "keys, rows, publications and wraps MUST NOT cross worlds even when other
    /// UUIDs collide": without it a blob sealed in another world whose group key collides (the restored-dump
    /// case) would open, since the wire is internally self-consistent. `nil` skips the check (unit fixtures /
    /// non-enforcing callers); the one production receive path always passes its resolved world.
    static func openPublication(
        payloadEnvelope: Data,
        sidecarEnvelope: Data,
        transportWrap: Data,
        groupKey: SymmetricKey,
        expectedWorldID: UUID? = nil
    ) throws -> OpenedPublication {
        try openPublicationCore(
            payloadEnvelope: payloadEnvelope,
            sidecarEnvelope: sidecarEnvelope,
            transportWrap: transportWrap,
            groupKey: groupKey,
            expectedWorldID: expectedWorldID,
            unpackLiveComponent: decodeLiveComponent)
    }

    static func openStill(
        payloadEnvelope: Data,
        sidecarEnvelope: Data,
        transportWrap: Data,
        groupKey: SymmetricKey,
        expectedWorldID: UUID? = nil
    ) throws -> OpenedPublication {
        let opened = try openPublication(
            payloadEnvelope: payloadEnvelope,
            sidecarEnvelope: sidecarEnvelope,
            transportWrap: transportWrap,
            groupKey: groupKey,
            expectedWorldID: expectedWorldID)
        guard opened.mediaKind == 0 else { throw Error.stillOnlyRequired }
        return opened
    }

    static func openVideo(
        payloadEnvelope: Data,
        sidecarEnvelope: Data,
        transportWrap: Data,
        groupKey: SymmetricKey,
        expectedWorldID: UUID? = nil
    ) throws -> OpenedPublication {
        let opened = try openPublication(
            payloadEnvelope: payloadEnvelope,
            sidecarEnvelope: sidecarEnvelope,
            transportWrap: transportWrap,
            groupKey: groupKey,
            expectedWorldID: expectedWorldID)
        guard opened.mediaKind == 1 else { throw Error.videoOnlyRequired }
        return opened
    }

    /// Open a known Live aggregate (PROTOCOL §11.2.3). Fail-loud unless the manifest is `mediaKind = 2`; the
    /// returned `OpenedPublication` carries both halves (`liveStillComponentCBOR` / `liveMovieComponentCBOR`)
    /// and the `livePairing`, already digest-checked both-or-nothing by `openPublication`.
    static func openLive(
        payloadEnvelope: Data,
        sidecarEnvelope: Data,
        transportWrap: Data,
        groupKey: SymmetricKey,
        expectedWorldID: UUID? = nil
    ) throws -> OpenedPublication {
        let opened = try openPublication(
            payloadEnvelope: payloadEnvelope,
            sidecarEnvelope: sidecarEnvelope,
            transportWrap: transportWrap,
            groupKey: groupKey,
            expectedWorldID: expectedWorldID)
        guard opened.mediaKind == 2 else { throw Error.liveOnlyRequired }
        return opened
    }

    // MARK: - Media digest

    private static func mediaDigest(fromVideoComponent componentCBOR: Data) throws -> Data {
        let movie = try StreamVideoWire.decodeVideoComponentMovie(componentCBOR)
        return Data(SHA256.hash(data: movie))
    }

    // MARK: - Live aggregate component (§11.2.3)

    /// Encode `live-component-v1`: both already-encoded components, the pairing facts, and each component's
    /// digest. Nesting the deterministic-CBOR component maps re-encodes them byte-identically (sorted keys,
    /// shortest ints), so `openPublication` returns each half byte-for-byte as sealed.
    private static func encodeLiveComponent(
        stillComponentCBOR: Data,
        movieComponentCBOR: Data,
        contentIdentifier: UUID,
        stillImageTimescale: UInt32,
        stillImageTimeValue: UInt64,
        stillDigest: Data,
        movieDigest: Data
    ) throws -> Data {
        guard case let .map(stillMap) = try DeterministicCBOR.decode(stillComponentCBOR) else {
            throw Error.invalidRecord
        }
        guard case let .map(movieMap) = try DeterministicCBOR.decode(movieComponentCBOR) else {
            throw Error.invalidRecord
        }
        let stillImageTime: DeterministicCBOR.Value = .map([
            0: .uint(UInt64(stillImageTimescale)),
            1: .uint(stillImageTimeValue),
        ])
        let map: [UInt64: DeterministicCBOR.Value] = [
            0: .uint(2),                                      // live-kind-v1
            1: .map(stillMap),                                // still-component-v1
            2: .map(movieMap),                                // video-component-v1
            3: .bstr(Canonical.uuidBytes(contentIdentifier)), // output_content_identifier
            4: stillImageTime,                                // still-image-time-v1
            5: .bstr(stillDigest),                            // still_digest
            6: .bstr(movieDigest),                            // movie_digest
        ]
        return try DeterministicCBOR.encode(.map(map))
    }

    /// Decode + fully authenticate a `live-component-v1`: re-derive each component digest over its exact media
    /// bytes and require equality with the bound digest, and require the manifest aggregate equals
    /// `SHA-256(still_digest || movie_digest)`. Any missing half or digest mismatch throws — both-or-nothing.
    ///
    /// This is the `LiveComponentUnpacker` the app hands to `openPublicationCore`.
    private static func decodeLiveComponent(
        _ componentCBOR: Data,
        aggregateDigest: Data
    ) throws -> LiveComponents {
        guard case let .map(map) = try DeterministicCBOR.decode(componentCBOR) else { throw Error.invalidRecord }
        guard map.count == 7,
              case let .uint(kind)? = map[0], kind == 2,
              case let .map(stillMap)? = map[1],
              case let .map(movieMap)? = map[2],
              case let .bstr(cidBytes)? = map[3], let contentID = Canonical.uuid(from: cidBytes),
              case let .map(timeMap)? = map[4], timeMap.count == 2,
              case let .uint(timescale)? = timeMap[0], timescale >= 1, timescale <= UInt64(UInt32.max),
              case let .uint(timeValue)? = timeMap[1],
              case let .bstr(boundStillDigest)? = map[5], boundStillDigest.count == 32,
              case let .bstr(boundMovieDigest)? = map[6], boundMovieDigest.count == 32
        else { throw Error.invalidRecord }
        let stillComponentCBOR = try DeterministicCBOR.encode(.map(stillMap))
        let movieComponentCBOR = try DeterministicCBOR.encode(.map(movieMap))
        // Re-derive each component digest over its EXACT media bytes; both must match the bound digests.
        let stillBytes = try StreamStillWire.decodeStillComponentJPEG(stillComponentCBOR)
        let movieBytes = try StreamVideoWire.decodeVideoComponentMovie(movieComponentCBOR)
        guard Data(SHA256.hash(data: stillBytes)) == boundStillDigest else { throw Error.contextMismatch }
        guard Data(SHA256.hash(data: movieBytes)) == boundMovieDigest else { throw Error.contextMismatch }
        // The whole-pair aggregate must equal the manifest media_digest (which is itself bound in AAD_sidecar).
        guard Data(SHA256.hash(data: boundStillDigest + boundMovieDigest)) == aggregateDigest else {
            throw Error.contextMismatch
        }
        return LiveComponents(
            stillComponentCBOR: stillComponentCBOR,
            movieComponentCBOR: movieComponentCBOR,
            pairing: LivePairing(
                contentIdentifier: contentID,
                stillImageTimescale: UInt32(timescale),
                stillImageTimeValue: timeValue))
    }
}
