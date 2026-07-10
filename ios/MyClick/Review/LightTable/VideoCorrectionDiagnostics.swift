import Foundation

/// Development-only handoff evidence for a corrected video. It deliberately contains identifiers,
/// timing, and player state only — never decrypted pixels, face geometry, or biometric data.
#if DEBUG
struct VideoCorrectionDiagnosticSnapshot: Equatable {
    enum PlayerStatus: String, Equatable {
        case ready
        case unavailable
        case failed
    }

    let assetIdentity: String?
    let generation: Int
    let requestedSeconds: Double
    let currentSeconds: Double
    let playerStatus: PlayerStatus
    let markerCount: Int
    let renderPhase: String
}

extension EmbeddedRenderMovieController {
    func correctionDiagnostic(markerCount: Int, renderPhase: String) -> VideoCorrectionDiagnosticSnapshot {
        let status: VideoCorrectionDiagnosticSnapshot.PlayerStatus
        if loadFailure != nil {
            status = .failed
        } else if isReady, player != nil {
            status = .ready
        } else {
            status = .unavailable
        }
        return VideoCorrectionDiagnosticSnapshot(
            assetIdentity: loadedAssetIdentity,
            generation: loadedRevision,
            requestedSeconds: requestedSeconds,
            currentSeconds: currentSeconds,
            playerStatus: status,
            markerCount: markerCount,
            renderPhase: renderPhase)
    }
}
#endif
