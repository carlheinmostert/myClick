// MyClick/Enrolment/PoseConstellation.swift
import SwiftUI

/// The SHARED pose-constellation geometry: every grid cell pinned at its true angular position around a
/// centre (`EnrolmentPose.unitOffset` scaled onto a ring), so a left-profile sits left, a down-left
/// diagonal lower-left, the frontal cells near the centre. One layout, two surfaces: the live enrolment
/// overlay (cells ring the live face) and the person screen's sidecar-crop gallery (cells ring the
/// per-set constellation) — extracted so the angle map can never drift between them.
///
/// Pure layout: what each cell SHOWS is the caller's `cell` builder; this type only places it.
struct PoseConstellationLayout<Cell: View>: View {
    /// How far out the cardinal cells sit, as a fraction of the smaller half-extent of the area.
    /// Tuned so the ring clears a centred face but stays inside the container. A pure layout knob.
    let ringFraction: CGFloat
    @ViewBuilder let cell: (EnrolmentPose) -> Cell

    init(ringFraction: CGFloat = 0.74, @ViewBuilder cell: @escaping (EnrolmentPose) -> Cell) {
        self.ringFraction = ringFraction
        self.cell = cell
    }

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            // The ring radius is a fraction of the smaller half-extent so the constellation stays square
            // and inside the container on any aspect; each cell's unit offset scales by this radius.
            let radius = min(geo.size.width, geo.size.height) / 2 * ringFraction
            ForEach(EnrolmentModel.allPoses) { pose in
                let off = pose.unitOffset
                cell(pose)
                    .position(x: center.x + off.x * radius,
                              y: center.y + off.y * radius)
            }
        }
    }
}
