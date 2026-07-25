import CoreGraphics
import Foundation

/// One deliberately Applied edit on a pocket still (ADR-0035). Appended to the per-photo op-list only
/// when a tool's Apply commits; Cancelled / abandoned tool work never becomes an op. Persisted on the
/// pocket sidecar (`PocketRecord.editOps`); runtime checkpoints for expensive ops live elsewhere and
/// are never encoded here (PROTOCOL §8.9).
///
/// Undo-only in Phase 2: the ordered list is walked backward; forward redo is deferred (ADR-0035 §5.6).
/// Each case carries enough prior-state to invert without a separate redo buffer.
enum EditOp: Codable, Equatable, Identifiable {
    /// Depth-of-field toggle. `enabled` is the committed on/off; undo flips it back.
    case doF(id: UUID, enabled: Bool)
    /// A keep-sharp brush stroke committed while DoF is on. `previous` is the brush before this Apply
    /// (nil = no prior brush), so undo restores it without a redo stack.
    case focusStroke(id: UUID, brush: PersonBrushMask, previous: PersonBrushMask?)
    /// A soften brush stroke (Phase 3 DoF Focus/Blur modes may use this; reserved in the vocabulary now).
    case blurStroke(id: UUID, brush: PersonBrushMask, previous: PersonBrushMask?)
    /// Person removal / inpaint — the expensive op that earns a runtime checkpoint (ADR-0035 §5.1).
    /// `faceID` is the review-face id marked removed (or a synthetic id for a brush-traced erase).
    case removal(id: UUID, faceID: UUID)
    /// Stranger-obscuring style change. `styleToken` is the new vocabulary token (`ObscureStyle.token`);
    /// nil means "clear the per-photo override / fall back to app default". `previousStyleToken` is what
    /// undo restores (nil = was on app default / no override).
    case style(id: UUID, styleToken: String?, previousStyleToken: String?)
    /// Per-photo-per-Click destination-lens override. Reserved; Phase 2 may not yet emit these.
    case lensTweak(id: UUID, clickID: UUID)

    var id: UUID {
        switch self {
        case .doF(let id, _),
             .focusStroke(let id, _, _),
             .blurStroke(let id, _, _),
             .removal(let id, _),
             .style(let id, _, _),
             .lensTweak(let id, _):
            return id
        }
    }

    /// Expensive ops write a runtime checkpoint so undo across them stays instant (ADR-0035 §5.1).
    /// Today that is person removal / LaMa inpaint only.
    var isExpensive: Bool {
        if case .removal = self { return true }
        return false
    }

    // MARK: - Codable (stable string tags so the sidecar vocabulary can grow without breaking legacy)

    private enum CodingKeys: String, CodingKey {
        case kind, id, enabled, brush, previous, faceID, styleToken, previousStyleToken, clickID
    }

    private enum Kind: String, Codable {
        case doF, focusStroke, blurStroke, removal, style, lensTweak
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        let id = try c.decode(UUID.self, forKey: .id)
        switch kind {
        case .doF:
            self = .doF(id: id, enabled: try c.decode(Bool.self, forKey: .enabled))
        case .focusStroke:
            self = .focusStroke(
                id: id,
                brush: try c.decode(PersonBrushMask.self, forKey: .brush),
                previous: try c.decodeIfPresent(PersonBrushMask.self, forKey: .previous))
        case .blurStroke:
            self = .blurStroke(
                id: id,
                brush: try c.decode(PersonBrushMask.self, forKey: .brush),
                previous: try c.decodeIfPresent(PersonBrushMask.self, forKey: .previous))
        case .removal:
            self = .removal(id: id, faceID: try c.decode(UUID.self, forKey: .faceID))
        case .style:
            self = .style(
                id: id,
                styleToken: try c.decodeIfPresent(String.self, forKey: .styleToken),
                previousStyleToken: try c.decodeIfPresent(String.self, forKey: .previousStyleToken))
        case .lensTweak:
            self = .lensTweak(id: id, clickID: try c.decode(UUID.self, forKey: .clickID))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        switch self {
        case .doF(_, let enabled):
            try c.encode(Kind.doF, forKey: .kind)
            try c.encode(enabled, forKey: .enabled)
        case .focusStroke(_, let brush, let previous):
            try c.encode(Kind.focusStroke, forKey: .kind)
            try c.encode(brush, forKey: .brush)
            try c.encodeIfPresent(previous, forKey: .previous)
        case .blurStroke(_, let brush, let previous):
            try c.encode(Kind.blurStroke, forKey: .kind)
            try c.encode(brush, forKey: .brush)
            try c.encodeIfPresent(previous, forKey: .previous)
        case .removal(_, let faceID):
            try c.encode(Kind.removal, forKey: .kind)
            try c.encode(faceID, forKey: .faceID)
        case .style(_, let styleToken, let previousStyleToken):
            try c.encode(Kind.style, forKey: .kind)
            try c.encodeIfPresent(styleToken, forKey: .styleToken)
            try c.encodeIfPresent(previousStyleToken, forKey: .previousStyleToken)
        case .lensTweak(_, let clickID):
            try c.encode(Kind.lensTweak, forKey: .kind)
            try c.encode(clickID, forKey: .clickID)
        }
    }
}
