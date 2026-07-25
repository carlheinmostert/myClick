import CryptoKit
import Foundation

/// PROTOCOL §11.2 / §11.2.1 Stream envelope seal/open.
///
/// Derives `K_payload` / `K_sidecar` / `K_stream_wrap` via HKDF, authenticates with exact
/// `ENCODE` AAD, and emits `stream-envelope-v1` + `sidecar-envelope-v1` + `stream-key-wrap-v1`.
///
/// Pre-production bridges (explicit, fail-loud — see ADR-0038):
/// - **Stream epoch bootstrap:** `K_stream_epoch` is HKDF-derived from the Click group key under
///   a dedicated info label. PROTOCOL §6.2.2 requires an independent random epoch key + recipient
///   wraps; this bootstrap is **not** history-excluding. Real §6.2.2 must land before production.
/// - **Transport binding:** current deliver RPC lacks full `delivery-record-v1`, so the wrap
///   bytes carry a cleartext binding map beside `stream-key-wrap-v1` so the recipient can
///   reconstruct AAD. Crypto remains AAD-bound; the binding is not secret (same fields the
///   delivery record will eventually return).
///
/// New still, video, **and** Live-aggregate publishes share this plane (`media-kind` 0 / 1 / 2 — a Live
/// aggregate carries both halves + pairing under one `K_blob`, §11.2.3). Legacy BlobCrypto publish is closed
/// for Stream; receive may still open pre-break BlobCrypto stills until the destructive §11.2.1 wipe.
enum StreamEnvelopeCrypto {

    /// Interim **production-only** world id (public, immutable) — PROTOCOL.md §2 / §2.1 / §11.2.1, ADR-0051.
    ///
    /// **This is no longer the seal default — that is exactly what AN6 changed.** The seal/open paths now
    /// bind the world resolved and pinned by `WorldResolver` (migration 0091's `get_world_id`), passed in
    /// explicitly. The `PublicationContext` and `bootstrapStreamEpochKey` world *defaults* that used to
    /// substitute this constant are gone, so a missing world now fails loud instead of silently binding a
    /// hand-typed value. This is the reversal of the ADR-0051 §6 caveat ("does not change
    /// StreamEnvelopeCrypto.worldID").
    ///
    /// **Why it still exists.** It is the *production* fallback until production performs its own deliberate
    /// §11.2.1 rebootstrap. Production (Release) has no `world` row yet — migration 0091 is unapplied there —
    /// so `get_world_id` raises and resolution cannot succeed; a Release build therefore keeps binding this
    /// constant (see `SupabaseStreamRelayApiClient.streamWorldID()`), which is byte-identical to every prior
    /// production build and so cannot break the live backend. Staging (Debug / `MYCLICK_STAGING`) never
    /// touches it: it binds its 0091-minted world. When production is broken deliberately (apply 0091 to
    /// prod, wipe Stream, set the version floor) this constant is retired for good.
    ///
    /// It carries essentially none of the 122 CSPRNG bits §11.2.1 requires — acceptable only because it
    /// never separates two *live* worlds: staging binds its real 0091 world, and production holds no Stream
    /// data. It is `nonisolated`/immutable and read only from the Release `streamWorldID()` branch.
    static let productionFallbackWorldID = UUID(uuidString: "a1b2c3d4-e5f6-4789-a012-3456789abcde")!

    static let wireVersion: UInt32 = 1
    static let publicationDomain = "myclick.stream.publication.v1"
    static let payloadKeyInfo = "myclick.stream.payload-key.v1"
    static let sidecarKeyInfo = "myclick.stream.sidecar-key.v1"
    static let wrapKeyInfo = "myclick.stream.wrap-key.v1"
    static let epochBootstrapInfo = "myclick.stream.epoch.bootstrap.v1"

    static let maxPayloadCiphertext = 16_778_240
    static let maxSidecarCiphertext = 8_912_896

    enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case invalidRecord
        case unsupportedVersion
        case capExceeded
        case authenticationFailed
        case contextMismatch
        case malformedTransport
        case videoOnlyRequired
        case stillOnlyRequired
        case liveOnlyRequired
        case unsupportedMediaKind
        /// The opened publication's bound `world_id` is not this client's resolved world (§2.1 / §11.2.1):
        /// a blob sealed in another deployment/world whose group key happens to collide (the restored-dump
        /// case). Fail closed — worlds MUST NOT cross even when other UUIDs collide.
        case worldMismatch

        var description: String {
            switch self {
            case .invalidRecord: return "Stream envelope record malformed"
            case .unsupportedVersion: return "Stream envelope unsupported version"
            case .capExceeded: return "Stream envelope ciphertext exceeds protocol cap"
            case .authenticationFailed: return "Stream envelope AEAD authentication failed"
            case .contextMismatch: return "Stream envelope bound context mismatch"
            case .malformedTransport: return "Stream envelope transport wrap malformed"
            case .videoOnlyRequired: return "Stream envelope open expected video media-kind"
            case .stillOnlyRequired: return "Stream envelope open expected still media-kind"
            case .liveOnlyRequired: return "Stream envelope open expected live media-kind"
            case .unsupportedMediaKind: return "Stream envelope unsupported media-kind"
            case .worldMismatch: return "Stream envelope bound world does not match this deployment's world"
            }
        }
    }

    struct PublicationContext: Equatable {
        let worldID: UUID
        let clickID: UUID
        let clientPublicationID: UUID
        let publisherAccountID: UUID
        let publisherDeviceID: UUID
        let rootExpiresAt: UInt64
        let consentEpoch: UInt64
        let subjectTags: [UUID]
        let subjectTagDigest: Data

        init(
            worldID: UUID,
            clickID: UUID,
            clientPublicationID: UUID,
            publisherAccountID: UUID,
            publisherDeviceID: UUID,
            rootExpiresAt: UInt64,
            consentEpoch: UInt64,
            subjectTags: [UUID]
        ) throws {
            self.worldID = worldID
            self.clickID = clickID
            self.clientPublicationID = clientPublicationID
            self.publisherAccountID = publisherAccountID
            self.publisherDeviceID = publisherDeviceID
            self.rootExpiresAt = rootExpiresAt
            self.consentEpoch = consentEpoch
            let sorted = try Self.sortedUniqueTags(subjectTags)
            self.subjectTags = sorted
            self.subjectTagDigest = Self.digest(tags: sorted)
        }

        var baseAAD: Data {
            Canonical.encode([
                Data(publicationDomain.utf8),
                Canonical.u32(wireVersion),
                Canonical.uuidBytes(worldID),
                Canonical.uuidBytes(clickID),
                Canonical.uuidBytes(clientPublicationID),
                Canonical.uuidBytes(publisherAccountID),
                Canonical.uuidBytes(publisherDeviceID),
                Canonical.u64(rootExpiresAt),
                Canonical.u64(consentEpoch),
                subjectTagDigest,
            ])
        }

        var payloadAAD: Data {
            Canonical.encode([baseAAD, Data("payload".utf8)])
        }

        func sidecarAAD(mediaDigest: Data, sidecarDigest: Data) -> Data {
            Canonical.encode([baseAAD, Data("sidecar".utf8), mediaDigest, sidecarDigest])
        }

        func wrapAAD(streamEpochID: UUID, streamEpochGeneration: UInt32, groupKeyVersionID: UUID) -> Data {
            Canonical.encode([
                baseAAD,
                Data("key-wrap".utf8),
                Canonical.uuidBytes(streamEpochID),
                Canonical.u32(streamEpochGeneration),
                Canonical.uuidBytes(groupKeyVersionID),
            ])
        }

        private static func sortedUniqueTags(_ tags: [UUID]) throws -> [UUID] {
            guard tags.count <= 256 else { throw Error.invalidRecord }
            let pairs = tags.map { ($0, Canonical.uuidBytes($0)) }
                .sorted { $0.1.lexicographicallyPrecedes($1.1) }
            for (a, b) in zip(pairs, pairs.dropFirst()) where a.1 == b.1 {
                throw Error.invalidRecord
            }
            return pairs.map(\.0)
        }

        private static func digest(tags: [UUID]) -> Data {
            var input = Canonical.u32(UInt32(tags.count))
            for tag in tags { input.append(Canonical.uuidBytes(tag)) }
            return Data(SHA256.hash(data: input))
        }
    }

    struct SealedPublication: Equatable {
        /// `stream-envelope-v1` CBOR — uploaded to the blob bucket.
        let payloadEnvelope: Data
        /// Transport-packaged wrap (binding + `stream-key-wrap-v1`) — RPC `wrapped_blob_key_b64`.
        let transportWrap: Data
        /// `sidecar-envelope-v1` CBOR — RPC `face_regions_ciphertext_b64`.
        let sidecarEnvelope: Data
        let groupKeyVersionID: UUID
        let clientPublicationID: UUID
        let streamEpochID: UUID
        let streamEpochGeneration: UInt32
    }

    /// PROTOCOL §11.2.3 pairing facts for a `live` aggregate — the exact two things Apple needs to
    /// reconstitute a Live Photo (§8.21.7): the `output_content_identifier` and the `still_image_time`
    /// marker `P_output_still` (a CMTime = `value` ticks over `timescale`).
    struct LivePairing: Equatable {
        let contentIdentifier: UUID
        let stillImageTimescale: UInt32
        let stillImageTimeValue: UInt64
    }

    struct OpenedPublication: Equatable {
        let context: PublicationContext
        let mediaKind: UInt64
        /// The media component at manifest field 12: `still-component-v1` (kind 0), `video-component-v1`
        /// (kind 1), or the whole `live-component-v1` aggregate (kind 2). For a Live the individual halves
        /// are also surfaced separately below.
        let mediaComponentCBOR: Data
        let sidecarCBOR: Data
        let mediaDigest: Data
        let sidecarDigest: Data
        /// The COMPLETE provenance stamp token the PUBLISHER sealed inside this payload (ADR-0040 §2.4) — the
        /// accountable photographer's `ProvenanceStamp.encode()` JSON, decrypted from the payload manifest with
        /// the Click group key. The recipient bakes it VERBATIM into their Download (never re-derives it). `nil`
        /// for a payload sealed before this field (backward-tolerant, additive) — develops with no stamp rather
        /// than attributing the copy to the recipient.
        let provenanceToken: String?
        /// PROTOCOL §11.2.3 `live` aggregate (mediaKind == 2) ONLY: the obscured key-still component CBOR
        /// (`still-component-v1`, feed to `StreamStillWire.decodeStillComponentJPEG`). `nil` for still/video.
        let liveStillComponentCBOR: Data?
        /// PROTOCOL §11.2.3 `live` aggregate (mediaKind == 2) ONLY: the obscured paired-movie component CBOR
        /// (`video-component-v1`, feed to `StreamVideoWire.decodeVideoComponentMovie`). `nil` for still/video.
        let liveMovieComponentCBOR: Data?
        /// PROTOCOL §11.2.3 `live` aggregate (mediaKind == 2) ONLY: the `output_content_identifier` +
        /// `still_image_time` marker the recipient re-pairs into a real Live Photo. `nil` for still/video.
        let livePairing: LivePairing?
    }

    // MARK: - Key derivation

    static func derivePayloadKey(blobKey: SymmetricKey, context: PublicationContext) -> SymmetricKey {
        let salt = Data(SHA256.hash(data: Canonical.encode([
            Canonical.uuidBytes(context.worldID),
            Canonical.uuidBytes(context.clickID),
            Canonical.uuidBytes(context.clientPublicationID),
        ])))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: blobKey,
            salt: salt,
            info: Data(payloadKeyInfo.utf8),
            outputByteCount: 32)
    }

    static func deriveSidecarKey(blobKey: SymmetricKey, context: PublicationContext) -> SymmetricKey {
        let salt = Data(SHA256.hash(data: Canonical.encode([
            Canonical.uuidBytes(context.worldID),
            Canonical.uuidBytes(context.clickID),
            Canonical.uuidBytes(context.clientPublicationID),
        ])))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: blobKey,
            salt: salt,
            info: Data(sidecarKeyInfo.utf8),
            outputByteCount: 32)
    }

    static func deriveWrapKey(
        streamEpochKey: SymmetricKey,
        context: PublicationContext,
        streamEpochID: UUID,
        streamEpochGeneration: UInt32,
        groupKeyVersionID: UUID
    ) -> SymmetricKey {
        let salt = Data(SHA256.hash(data: Canonical.encode([
            Canonical.uuidBytes(context.worldID),
            Canonical.uuidBytes(context.clickID),
            Canonical.uuidBytes(streamEpochID),
            Canonical.u32(streamEpochGeneration),
            Canonical.uuidBytes(context.clientPublicationID),
            Canonical.uuidBytes(groupKeyVersionID),
        ])))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: streamEpochKey,
            salt: salt,
            info: Data(wrapKeyInfo.utf8),
            outputByteCount: 32)
    }

    /// Pre-production bootstrap: derive `K_stream_epoch` from the Click group key.
    static func bootstrapStreamEpochKey(
        groupKey: SymmetricKey,
        worldID: UUID,
        clickID: UUID,
        streamEpochID: UUID
    ) -> SymmetricKey {
        let salt = Data(SHA256.hash(data: Canonical.encode([
            Canonical.uuidBytes(worldID),
            Canonical.uuidBytes(clickID),
            Canonical.uuidBytes(streamEpochID),
        ])))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: groupKey,
            salt: salt,
            info: Data(epochBootstrapInfo.utf8),
            outputByteCount: 32)
    }

    /// Bootstrap epoch id = Click id (one epoch per Click until real §6.2.2 rotation).
    static func bootstrapStreamEpochID(forClick clickID: UUID) -> UUID { clickID }

    /// Stable publisher-device UUID from an identity public key (RFC variant bits set).
    static func deviceID(fromIdentityPublicKey x963: Data) -> UUID {
        var digest = Data(SHA256.hash(data: Data("myclick.stream.device-id.v1".utf8) + x963))
        var bytes = [UInt8](digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // MARK: - Seal / open

    /// Seal a still publication: media-manifest (kind=still) + observation-sidecar under HKDF keys.
    ///
    /// `provenanceToken` (ADR-0040 §2.4) is the accountable photographer's COMPLETE provenance stamp token,
    /// assembled at PUBLISH and sealed INSIDE the payload manifest (`K_payload`, AAD-bound) alongside the media
    /// component — never a plaintext relay field, so the blind relay never reads it. `nil` omits it (additive).
    static func sealStill(
        context: PublicationContext,
        stillComponentCBOR: Data,
        observationSidecarCBOR: Data,
        groupKey: SymmetricKey,
        groupKeyVersionID: UUID,
        provenanceToken: String? = nil,
        blobKey: SymmetricKey = SymmetricKey(size: .bits256),
        payloadNonce: Data? = nil,
        sidecarNonce: Data? = nil,
        wrapNonce: Data? = nil
    ) throws -> SealedPublication {
        let mediaDigest = try mediaDigest(fromStillComponent: stillComponentCBOR)
        return try sealPublication(
            context: context,
            mediaKind: 0,
            mediaDigest: mediaDigest,
            componentCBOR: stillComponentCBOR,
            observationSidecarCBOR: observationSidecarCBOR,
            groupKey: groupKey,
            groupKeyVersionID: groupKeyVersionID,
            provenanceToken: provenanceToken,
            blobKey: blobKey,
            payloadNonce: payloadNonce,
            sidecarNonce: sidecarNonce,
            wrapNonce: wrapNonce)
    }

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

    /// Open any v1 Stream envelope (still, video, or Live aggregate). Fail-loud on unknown kind.
    ///
    /// `expectedWorldID` (AN6, §2.1 / §11.2.1) is this client's resolved+pinned deployment world. When
    /// non-nil, the publication's bound `world_id` — reconstructed from the transport binding — MUST equal
    /// it, or the open fails closed with ``Error/worldMismatch``. This is the receive-side enforcement of
    /// "keys, rows, publications and wraps MUST NOT cross worlds even when other UUIDs collide": without it a
    /// blob sealed in another world whose group key collides (the restored-dump case) would open, since the
    /// wire is internally self-consistent. `nil` skips the check (unit fixtures / non-enforcing callers); the
    /// one production receive path always passes its resolved world.
    static func openPublication(
        payloadEnvelope: Data,
        sidecarEnvelope: Data,
        transportWrap: Data,
        groupKey: SymmetricKey,
        expectedWorldID: UUID? = nil
    ) throws -> OpenedPublication {
        let transport = try decodeTransportWrap(transportWrap)
        let context = transport.context
        if let expectedWorldID, context.worldID != expectedWorldID {
            throw Error.worldMismatch
        }
        let streamEpochKey = bootstrapStreamEpochKey(
            groupKey: groupKey,
            worldID: context.worldID,
            clickID: context.clickID,
            streamEpochID: transport.streamEpochID)
        let kWrap = deriveWrapKey(
            streamEpochKey: streamEpochKey,
            context: context,
            streamEpochID: transport.streamEpochID,
            streamEpochGeneration: transport.streamEpochGeneration,
            groupKeyVersionID: transport.groupKeyVersionID)
        let blobKey = try openKeyWrap(
            transport.keyWrap,
            wrapKey: kWrap,
            aad: context.wrapAAD(
                streamEpochID: transport.streamEpochID,
                streamEpochGeneration: transport.streamEpochGeneration,
                groupKeyVersionID: transport.groupKeyVersionID))

        let kPayload = derivePayloadKey(blobKey: blobKey, context: context)
        let manifestPlain = try openEnvelope(
            payloadEnvelope, key: kPayload, aad: context.payloadAAD, kind: .payload)
        let parsed = try decodeMediaManifest(manifestPlain, expectedContext: context)
        guard parsed.mediaKind == 0 || parsed.mediaKind == 1 || parsed.mediaKind == 2 else {
            throw Error.unsupportedMediaKind
        }

        let kSidecar = deriveSidecarKey(blobKey: blobKey, context: context)
        let sidecarPlain = try openEnvelope(
            sidecarEnvelope,
            key: kSidecar,
            aad: context.sidecarAAD(mediaDigest: parsed.mediaDigest, sidecarDigest: parsed.sidecarDigest),
            kind: .sidecar)
        let actualSidecarDigest = Data(SHA256.hash(data: sidecarPlain))
        guard actualSidecarDigest == parsed.sidecarDigest else { throw Error.contextMismatch }
        guard case let .map(sideMap) = try DeterministicCBOR.decode(sidecarPlain),
              case let .bstr(sideMediaDigest)? = sideMap[1],
              sideMediaDigest == parsed.mediaDigest
        else { throw Error.contextMismatch }

        // A `live` aggregate (§11.2.3) unpacks its two halves + pairing from the live-component and re-derives
        // both component digests to check them against the manifest — both-or-nothing (fail closed). Still and
        // video leave these nil, so mediaKind 0/1 behaviour is unchanged.
        var liveStillComponentCBOR: Data?
        var liveMovieComponentCBOR: Data?
        var livePairing: LivePairing?
        if parsed.mediaKind == 2 {
            let live = try decodeLiveComponent(parsed.componentCBOR, aggregateDigest: parsed.mediaDigest)
            liveStillComponentCBOR = live.stillComponentCBOR
            liveMovieComponentCBOR = live.movieComponentCBOR
            livePairing = live.pairing
        }

        return OpenedPublication(
            context: context,
            mediaKind: parsed.mediaKind,
            mediaComponentCBOR: parsed.componentCBOR,
            sidecarCBOR: sidecarPlain,
            mediaDigest: parsed.mediaDigest,
            sidecarDigest: parsed.sidecarDigest,
            // The photographer's stamp, decrypted from the payload manifest — baked VERBATIM by the recipient
            // (ADR-0040 §2.4). Absent on a pre-field payload (additive/backward-tolerant), never a failure.
            provenanceToken: parsed.provenanceToken,
            liveStillComponentCBOR: liveStillComponentCBOR,
            liveMovieComponentCBOR: liveMovieComponentCBOR,
            livePairing: livePairing)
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

    /// True when bucket bytes look like `stream-envelope-v1` (CBOR map), not legacy BlobCrypto combined.
    static func looksLikeEnvelope(_ data: Data) -> Bool {
        guard let first = data.first else { return false }
        return (first >> 5) == 5
    }

    // MARK: - Shared seal

    private static func sealPublication(
        context: PublicationContext,
        mediaKind: UInt64,
        mediaDigest: Data,
        componentCBOR: Data,
        observationSidecarCBOR: Data,
        groupKey: SymmetricKey,
        groupKeyVersionID: UUID,
        provenanceToken: String?,
        blobKey: SymmetricKey,
        payloadNonce: Data?,
        sidecarNonce: Data?,
        wrapNonce: Data?
    ) throws -> SealedPublication {
        let sidecarDigest = Data(SHA256.hash(data: observationSidecarCBOR))
        let manifest = try encodeMediaManifest(
            context: context,
            mediaKind: mediaKind,
            mediaDigest: mediaDigest,
            sidecarDigest: sidecarDigest,
            componentCBOR: componentCBOR,
            provenanceToken: provenanceToken)

        let streamEpochID = bootstrapStreamEpochID(forClick: context.clickID)
        let streamEpochGeneration: UInt32 = 1
        let streamEpochKey = bootstrapStreamEpochKey(
            groupKey: groupKey, worldID: context.worldID, clickID: context.clickID, streamEpochID: streamEpochID)

        let kPayload = derivePayloadKey(blobKey: blobKey, context: context)
        let kSidecar = deriveSidecarKey(blobKey: blobKey, context: context)
        let kWrap = deriveWrapKey(
            streamEpochKey: streamEpochKey,
            context: context,
            streamEpochID: streamEpochID,
            streamEpochGeneration: streamEpochGeneration,
            groupKeyVersionID: groupKeyVersionID)

        let payloadEnv = try sealEnvelope(
            plaintext: manifest,
            key: kPayload,
            aad: context.payloadAAD,
            kind: .payload,
            nonce: payloadNonce)
        let sidecarEnv = try sealEnvelope(
            plaintext: observationSidecarCBOR,
            key: kSidecar,
            aad: context.sidecarAAD(mediaDigest: mediaDigest, sidecarDigest: sidecarDigest),
            kind: .sidecar,
            nonce: sidecarNonce)
        let keyWrap = try sealKeyWrap(
            blobKey: blobKey,
            wrapKey: kWrap,
            aad: context.wrapAAD(
                streamEpochID: streamEpochID,
                streamEpochGeneration: streamEpochGeneration,
                groupKeyVersionID: groupKeyVersionID),
            streamEpochID: streamEpochID,
            streamEpochGeneration: streamEpochGeneration,
            groupKeyVersionID: groupKeyVersionID,
            nonce: wrapNonce)
        let transport = try encodeTransportWrap(context: context, keyWrap: keyWrap,
                                                streamEpochID: streamEpochID,
                                                streamEpochGeneration: streamEpochGeneration,
                                                groupKeyVersionID: groupKeyVersionID)

        return SealedPublication(
            payloadEnvelope: payloadEnv,
            transportWrap: transport,
            sidecarEnvelope: sidecarEnv,
            groupKeyVersionID: groupKeyVersionID,
            clientPublicationID: context.clientPublicationID,
            streamEpochID: streamEpochID,
            streamEpochGeneration: streamEpochGeneration)
    }

    // MARK: - Envelope AEAD

    private enum EnvelopeKind {
        case payload
        case sidecar
        var maxCiphertext: Int {
            switch self {
            case .payload: return maxPayloadCiphertext
            case .sidecar: return maxSidecarCiphertext
            }
        }
    }

    private static func sealEnvelope(
        plaintext: Data,
        key: SymmetricKey,
        aad: Data,
        kind: EnvelopeKind,
        nonce: Data?
    ) throws -> Data {
        let nonceData = try freshNonce(nonce)
        let sealed = try AES.GCM.seal(
            plaintext,
            using: key,
            nonce: try AES.GCM.Nonce(data: nonceData),
            authenticating: aad)
        guard sealed.ciphertext.count >= 1, sealed.ciphertext.count <= kind.maxCiphertext else {
            throw Error.capExceeded
        }
        let map: [UInt64: DeterministicCBOR.Value] = [
            0: .uint(1),
            1: .bstr(nonceData),
            2: .bstr(sealed.ciphertext),
            3: .bstr(sealed.tag),
        ]
        return try DeterministicCBOR.encode(.map(map))
    }

    private static func openEnvelope(
        _ data: Data,
        key: SymmetricKey,
        aad: Data,
        kind: EnvelopeKind
    ) throws -> Data {
        guard case let .map(map) = try DeterministicCBOR.decode(data) else { throw Error.invalidRecord }
        guard map.count == 4,
              case let .uint(version)? = map[0], version == 1,
              case let .bstr(nonce)? = map[1], nonce.count == 12,
              case let .bstr(ciphertext)? = map[2],
              ciphertext.count >= 1, ciphertext.count <= kind.maxCiphertext,
              case let .bstr(tag)? = map[3], tag.count == 16
        else { throw Error.invalidRecord }
        do {
            let box = try AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonce),
                ciphertext: ciphertext,
                tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw Error.authenticationFailed
        }
    }

    private static func sealKeyWrap(
        blobKey: SymmetricKey,
        wrapKey: SymmetricKey,
        aad: Data,
        streamEpochID: UUID,
        streamEpochGeneration: UInt32,
        groupKeyVersionID: UUID,
        nonce: Data?
    ) throws -> Data {
        let nonceData = try freshNonce(nonce)
        let keyBytes = blobKey.withUnsafeBytes { Data($0) }
        let sealed = try AES.GCM.seal(
            keyBytes,
            using: wrapKey,
            nonce: try AES.GCM.Nonce(data: nonceData),
            authenticating: aad)
        guard sealed.ciphertext.count == 32, sealed.tag.count == 16 else { throw Error.invalidRecord }
        let map: [UInt64: DeterministicCBOR.Value] = [
            0: .uint(1),
            1: .bstr(Canonical.uuidBytes(streamEpochID)),
            2: .uint(UInt64(streamEpochGeneration)),
            3: .bstr(Canonical.uuidBytes(groupKeyVersionID)),
            4: .bstr(nonceData),
            5: .bstr(sealed.ciphertext),
            6: .bstr(sealed.tag),
        ]
        return try DeterministicCBOR.encode(.map(map))
    }

    private static func openKeyWrap(_ data: Data, wrapKey: SymmetricKey, aad: Data) throws -> SymmetricKey {
        guard case let .map(map) = try DeterministicCBOR.decode(data) else { throw Error.invalidRecord }
        guard map.count == 7,
              case let .uint(version)? = map[0], version == 1,
              case let .bstr(nonce)? = map[4], nonce.count == 12,
              case let .bstr(ciphertext)? = map[5], ciphertext.count == 32,
              case let .bstr(tag)? = map[6], tag.count == 16
        else { throw Error.invalidRecord }
        do {
            let box = try AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonce),
                ciphertext: ciphertext,
                tag: tag)
            let keyBytes = try AES.GCM.open(box, using: wrapKey, authenticating: aad)
            guard keyBytes.count == 32 else { throw Error.invalidRecord }
            return SymmetricKey(data: keyBytes)
        } catch {
            throw Error.authenticationFailed
        }
    }

    // MARK: - Manifest / transport

    private static func encodeMediaManifest(
        context: PublicationContext,
        mediaKind: UInt64,
        mediaDigest: Data,
        sidecarDigest: Data,
        componentCBOR: Data,
        provenanceToken: String?
    ) throws -> Data {
        guard case let .map(component) = try DeterministicCBOR.decode(componentCBOR) else {
            throw Error.invalidRecord
        }
        var map: [UInt64: DeterministicCBOR.Value] = [
            0: .uint(1),
            1: .uint(mediaKind),
            2: .bstr(Canonical.uuidBytes(context.worldID)),
            3: .bstr(Canonical.uuidBytes(context.clickID)),
            4: .bstr(Canonical.uuidBytes(context.clientPublicationID)),
            5: .bstr(Canonical.uuidBytes(context.publisherAccountID)),
            6: .bstr(Canonical.uuidBytes(context.publisherDeviceID)),
            7: .uint(context.rootExpiresAt),
            8: .uint(context.consentEpoch),
            9: .bstr(context.subjectTagDigest),
            10: .bstr(mediaDigest),
            11: .bstr(sidecarDigest),
            12: .map(component),
        ]
        // ADR-0040 §2.4 — the photographer's provenance stamp, INSIDE the payload manifest (sealed under
        // `K_payload`, AAD-bound). UTF-8 bytes in a `.bstr` (DeterministicCBOR has no text-string case). Key 13
        // present ONLY when a token is supplied — additive, so a pre-field payload has exactly 13 entries and
        // an old reader that ignores unknown keys is unaffected.
        if let provenanceToken {
            map[13] = .bstr(Data(provenanceToken.utf8))
        }
        return try DeterministicCBOR.encode(.map(map))
    }

    private struct ParsedManifest {
        let mediaKind: UInt64
        let mediaDigest: Data
        let sidecarDigest: Data
        let componentCBOR: Data
        let provenanceToken: String?
    }

    private static func decodeMediaManifest(
        _ data: Data,
        expectedContext: PublicationContext
    ) throws -> ParsedManifest {
        guard case let .map(map) = try DeterministicCBOR.decode(data) else { throw Error.invalidRecord }
        // 13 required fields (keys 0–12); the OPTIONAL provenance token is key 13, so accept 13 or 14 entries
        // (additive/backward-tolerant — readers must not require the field, ADR-0040 §5).
        guard map.count == 13 || map.count == 14,
              case let .uint(schema)? = map[0], schema == 1,
              case let .uint(kind)? = map[1],
              case let .bstr(world)? = map[2], world == Canonical.uuidBytes(expectedContext.worldID),
              case let .bstr(click)? = map[3], click == Canonical.uuidBytes(expectedContext.clickID),
              case let .bstr(pub)? = map[4], pub == Canonical.uuidBytes(expectedContext.clientPublicationID),
              case let .bstr(acct)? = map[5], acct == Canonical.uuidBytes(expectedContext.publisherAccountID),
              case let .bstr(dev)? = map[6], dev == Canonical.uuidBytes(expectedContext.publisherDeviceID),
              case let .uint(exp)? = map[7], exp == expectedContext.rootExpiresAt,
              case let .uint(consent)? = map[8], consent == expectedContext.consentEpoch,
              case let .bstr(tagDigest)? = map[9], tagDigest == expectedContext.subjectTagDigest,
              case let .bstr(mediaDigest)? = map[10], mediaDigest.count == 32,
              case let .bstr(sidecarDigest)? = map[11], sidecarDigest.count == 32,
              case let .map(component)? = map[12]
        else { throw Error.contextMismatch }
        let componentCBOR = try DeterministicCBOR.encode(.map(component))
        // Read the optional sealed provenance token (key 13). It rode inside the AEAD-authenticated manifest,
        // so it is tamper-evident; a present-but-non-bstr / non-UTF-8 value decodes to nil rather than throwing
        // (graceful "photographer not recorded", never "tampered" — ADR-0040 §5), and the recipient then
        // develops without a stamp rather than attributing the copy to itself.
        let provenanceToken: String?
        if case let .bstr(tokenBytes)? = map[13] {
            provenanceToken = String(data: tokenBytes, encoding: .utf8)
        } else {
            provenanceToken = nil
        }
        return ParsedManifest(
            mediaKind: kind,
            mediaDigest: mediaDigest,
            sidecarDigest: sidecarDigest,
            componentCBOR: componentCBOR,
            provenanceToken: provenanceToken)
    }

    private static func mediaDigest(fromStillComponent componentCBOR: Data) throws -> Data {
        let image = try StreamStillWire.decodeStillComponentJPEG(componentCBOR)
        return Data(SHA256.hash(data: image))
    }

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

    private struct DecodedLive {
        let stillComponentCBOR: Data
        let movieComponentCBOR: Data
        let pairing: LivePairing
    }

    /// Decode + fully authenticate a `live-component-v1`: re-derive each component digest over its exact media
    /// bytes and require equality with the bound digest, and require the manifest aggregate equals
    /// `SHA-256(still_digest || movie_digest)`. Any missing half or digest mismatch throws — both-or-nothing.
    private static func decodeLiveComponent(_ componentCBOR: Data, aggregateDigest: Data) throws -> DecodedLive {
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
        return DecodedLive(
            stillComponentCBOR: stillComponentCBOR,
            movieComponentCBOR: movieComponentCBOR,
            pairing: LivePairing(
                contentIdentifier: contentID,
                stillImageTimescale: UInt32(timescale),
                stillImageTimeValue: timeValue))
    }

    /// Transport map: `{0:1, 1:binding, 2:stream-key-wrap-v1}`.
    private static func encodeTransportWrap(
        context: PublicationContext,
        keyWrap: Data,
        streamEpochID: UUID,
        streamEpochGeneration: UInt32,
        groupKeyVersionID: UUID
    ) throws -> Data {
        let binding: DeterministicCBOR.Value = .map([
            0: .uint(1),
            1: .bstr(Canonical.uuidBytes(context.worldID)),
            2: .bstr(Canonical.uuidBytes(context.clickID)),
            3: .bstr(Canonical.uuidBytes(context.clientPublicationID)),
            4: .bstr(Canonical.uuidBytes(context.publisherAccountID)),
            5: .bstr(Canonical.uuidBytes(context.publisherDeviceID)),
            6: .uint(context.rootExpiresAt),
            7: .uint(context.consentEpoch),
            8: .array(context.subjectTags.map { .bstr(Canonical.uuidBytes($0)) }),
            9: .bstr(Canonical.uuidBytes(streamEpochID)),
            10: .uint(UInt64(streamEpochGeneration)),
            11: .bstr(Canonical.uuidBytes(groupKeyVersionID)),
        ])
        guard case let .map(wrapMap) = try DeterministicCBOR.decode(keyWrap) else {
            throw Error.invalidRecord
        }
        return try DeterministicCBOR.encode(.map([
            0: .uint(1),
            1: binding,
            2: .map(wrapMap),
        ]))
    }

    private struct TransportWrap {
        let context: PublicationContext
        let keyWrap: Data
        let streamEpochID: UUID
        let streamEpochGeneration: UInt32
        let groupKeyVersionID: UUID
    }

    private static func decodeTransportWrap(_ data: Data) throws -> TransportWrap {
        guard case let .map(map) = try DeterministicCBOR.decode(data),
              case let .uint(version)? = map[0], version == 1,
              case let .map(binding)? = map[1],
              case let .map(wrap)? = map[2]
        else { throw Error.malformedTransport }
        guard case let .uint(bVer)? = binding[0], bVer == 1,
              case let .bstr(world)? = binding[1], let worldID = Canonical.uuid(from: world),
              case let .bstr(click)? = binding[2], let clickID = Canonical.uuid(from: click),
              case let .bstr(pub)? = binding[3], let publicationID = Canonical.uuid(from: pub),
              case let .bstr(acct)? = binding[4], let accountID = Canonical.uuid(from: acct),
              case let .bstr(dev)? = binding[5], let deviceID = Canonical.uuid(from: dev),
              case let .uint(exp)? = binding[6],
              case let .uint(consent)? = binding[7],
              case let .array(tagVals)? = binding[8],
              case let .bstr(epoch)? = binding[9], let streamEpochID = Canonical.uuid(from: epoch),
              case let .uint(gen)? = binding[10], gen <= UInt64(UInt32.max),
              case let .bstr(gkv)? = binding[11], let groupKeyVersionID = Canonical.uuid(from: gkv)
        else { throw Error.malformedTransport }
        var tags: [UUID] = []
        for value in tagVals {
            guard case let .bstr(bytes) = value, let tag = Canonical.uuid(from: bytes) else {
                throw Error.malformedTransport
            }
            tags.append(tag)
        }
        let context = try PublicationContext(
            worldID: worldID,
            clickID: clickID,
            clientPublicationID: publicationID,
            publisherAccountID: accountID,
            publisherDeviceID: deviceID,
            rootExpiresAt: exp,
            consentEpoch: consent,
            subjectTags: tags)
        let keyWrap = try DeterministicCBOR.encode(.map(wrap))
        return TransportWrap(
            context: context,
            keyWrap: keyWrap,
            streamEpochID: streamEpochID,
            streamEpochGeneration: UInt32(gen),
            groupKeyVersionID: groupKeyVersionID)
    }

    private static func freshNonce(_ provided: Data?) throws -> Data {
        if let provided {
            guard provided.count == 12 else { throw Error.invalidRecord }
            return provided
        }
        var bytes = [UInt8](repeating: 0, count: 12)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw Error.invalidRecord }
        return Data(bytes)
    }

    // MARK: - Canonical ENCODE

    enum Canonical {
        static func u32(_ value: UInt32) -> Data {
            withUnsafeBytes(of: value.bigEndian) { Data($0) }
        }

        static func u64(_ value: UInt64) -> Data {
            withUnsafeBytes(of: value.bigEndian) { Data($0) }
        }

        static func uuidBytes(_ value: UUID) -> Data {
            var raw = value.uuid
            return withUnsafeBytes(of: &raw) { Data($0) }
        }

        static func uuid(from data: Data) -> UUID? {
            guard data.count == 16 else { return nil }
            var bytes = [UInt8](data)
            return UUID(uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3],
                bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11],
                bytes[12], bytes[13], bytes[14], bytes[15]
            ))
        }

        static func encode(_ fields: [Data]) -> Data {
            var out = Data()
            for field in fields {
                out.append(u32(UInt32(field.count)))
                out.append(field)
            }
            return out
        }
    }
}
