// MyClick/Review/LightTable/LightTableNotice.swift
//
// THE LIGHT TABLE'S REFUSAL NOTICE — one message, one owner, one clock (C49).
//
// A refusal must never look like a silent no-op (fail-closed is cardinal). Before C49 the
// message string (`LightTableSession.lastError`) had no owner and no clock of its own: the
// DWELL lived in a SwiftUI `.task` inside `LightTableView.errorBanner`, which had three
// defects — no `isCancelled` guard (so `try?` swallowed the cancellation and the next line
// ran, meaning UNMOUNTING the banner DESTROYED the message); no `id:` (so an identical
// repeated string kept view identity and inherited the first countdown); and an
// unconditional clear that ran regardless of WHICH string the banner had been handed (so a
// 2.4s Publish flash wiped a live refusal). The lifetime now lives on the session, and the
// views only draw.
//
// EXACTLY TWO RENDER SITES: `LightTableView.errorBanner` (the table) and
// `LightTableInspectEditor.loupeRefusalBanner` (the loupe). The DoF brush hint capsule used
// to be a third — it fell back through `?? session.lastError` — and that was a silent-refusal
// hole, because `dofBrushRejectionNotice` SHADOWS the refusal and has no dwell of its own
// (written when a stranger stroke is refused, cleared only when the brush disarms or the
// surface powers down). C49 removed that fallback: a hard refusal now OUTRANKS both coaching
// capsules and they stand down for it, never the other way round.
//
// 4s on the table, 6s in the loupe are Carl's numbers (C49 decision 2). The dwell is chosen
// ONCE, at raise time, from the surface that was up. A later surface change re-points the
// OWNER but never re-arms the clock: re-arming produced either an instant delete (close the
// loupe past 4s) or a 0.1s flash (open the loupe at 3.9s), neither of which anyone asked for.

import Foundation

/// Which Light Table surface a notice was raised on — and therefore which banner draws it and
/// how long it lives. Set by `LightTableView.openInspect` / `closeInspect`, the only two
/// writers of `inspecting`.
enum LightTableNoticeSurface: String, Equatable, CaseIterable {
    case table
    case loupe
}

/// A live refusal: the text, the surface that owns it, and when it was raised. Bundling the
/// three is what makes "there is a message but nobody owns it" unrepresentable.
struct LightTableNotice: Equatable {
    let text: String
    let surface: LightTableNoticeSurface
    let raisedAt: ContinuousClock.Instant
}

/// How long a notice lives, by the surface it was raised on. Carl's numbers (C49): long
/// enough to read on the table, longer in the loupe where the user is concentrating on one
/// photo. Pinned here so no view can invent its own.
enum LightTableNoticeDwell {
    static let table: Duration = .seconds(4)
    static let loupe: Duration = .seconds(6)

    static func dwell(for surface: LightTableNoticeSurface) -> Duration {
        switch surface {
        case .table: return table
        case .loupe: return loupe
        }
    }
}
