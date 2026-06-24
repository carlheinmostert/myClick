#if DEBUG
import SwiftUI

/// THROWAWAY PROTOTYPE — the PUBLISH (Light Table) surface.
///
/// One large photo, paged sideways through the mock captures. Destination BANDS run along the bottom —
/// the photo's contributing Clicks plus a "My Photos" band. Arming lives on the bands (tap to arm/disarm;
/// the strictly-highest-coverage Click is pre-armed; an exact top-coverage tie arms nothing; My Photos off
/// by default). ONE downward flick of the photo publishes to every armed band at once (a glyph drops into
/// each). Up-flick = Shred. Retract = tap a glyph in a band. A no-armed flick fails loud (bounce + haptic +
/// "Pick a stream to publish to"). A zero-Click photo shows only My Photos + an inert
/// "No Click to publish into" placeholder.
struct PublishPrototypeView: View {
    @StateObject private var model = PublishModel()
    let onBack: () -> Void

    /// Live drag offset of the large photo (so the flick reads as the photo moving in the hand).
    @State private var dragOffset: CGSize = .zero
    /// One-shot bounce trigger for a rejected flick.
    @State private var bounceX: CGFloat = 0

    private let commitDistance: CGFloat = 90

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                ProtoColor.bg.ignoresSafeArea()

                VStack(spacing: 0) {
                    header
                    photoStage(geo: geo)
                    bandRack
                }

                // Shred hint while dragging the photo up.
                if dragOffset.height < -30 {
                    shredHint
                        .transition(.opacity)
                }

                // Status line (fail-loud / confirmations), surfaced at the bottom over the bands.
                if let status = model.status {
                    VStack {
                        Spacer()
                        Text(.init(status))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ProtoColor.ink)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.78)))
                            .padding(.bottom, 8)
                            .accessibilityIdentifier("proto-publish-status")
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: model.status)
            .animation(.easeInOut(duration: 0.15), value: dragOffset)
        }
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Button(action: onBack) {
                Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ProtoColor.inkDim)
            }
            .accessibilityIdentifier("proto-publish-back")
            Text("Light Table").font(.system(size: 15, weight: .semibold)).foregroundStyle(ProtoColor.ink)
            Spacer()
            Text("flick down = publish · up = shred").font(.system(size: 11)).foregroundStyle(ProtoColor.inkFaint)
            Spacer().frame(width: 6)
            Button(action: { withAnimation { model.reset() } }) {
                Text("Reset").font(.system(size: 12)).foregroundStyle(ProtoColor.inkFaint)
            }
            .accessibilityIdentifier("proto-publish-reset")
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .overlay(Rectangle().fill(ProtoColor.hairline2).frame(height: 1), alignment: .bottom)
    }

    // MARK: the one large photo (page sideways, flick down/up)

    private func photoStage(geo: GeometryProxy) -> some View {
        ZStack {
            if let capture = model.current {
                photoCard(capture)
                    .offset(x: dragOffset.width + bounceX, y: max(dragOffset.height, -120))
                    .gesture(photoDrag)
                    .accessibilityIdentifier("proto-publish-photo")
            } else {
                Text("Nothing on the table").foregroundStyle(ProtoColor.inkFaint)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: geo.size.height * 0.52)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { pagerDots }
    }

    private func photoCard(_ capture: ProtoCapture) -> some View {
        ZStack(alignment: .bottomLeading) {
            ProtoScene(seed: capture.seed, faceCount: capture.faceCount, big: true)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(ProtoColor.hairline, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 18, y: 10)

            HStack(spacing: 6) {
                if capture.clickNames.isEmpty {
                    Text("solo · no Click").font(.system(size: 11)).foregroundStyle(ProtoColor.inkDim)
                } else {
                    ForEach(capture.clickNames, id: \.self) { n in
                        Text(PublishModel.abbr(n))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ProtoColor.ink)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.4)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                    }
                }
            }
            .padding(12)
        }
    }

    private var pagerDots: some View {
        HStack(spacing: 6) {
            ForEach(Array(model.captures.enumerated()), id: \.element.id) { (i, cap) in
                Circle()
                    .fill(i == model.index ? ProtoColor.lit : ProtoColor.inkFaint.opacity(0.5))
                    .frame(width: i == model.index ? 7 : 5, height: i == model.index ? 7 : 5)
                    .opacity(model.shredded.contains(cap.id) ? 0.25 : 1)
            }
        }
        .padding(.bottom, 2)
    }

    private var photoDrag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { v in dragOffset = v.translation }
            .onEnded { v in
                let dx = v.translation.width, dy = v.translation.height
                if dy < -commitDistance && abs(dy) > abs(dx) {
                    // up-flick = Shred
                    withAnimation { model.shredCurrent() }
                    dragOffset = .zero
                } else if dy > commitDistance && abs(dy) > abs(dx) {
                    // down-flick = Publish to every armed band (fail-loud if none)
                    let hadArmed = !model.armed.isEmpty
                    model.flickPublish()
                    if !hadArmed { bounce() }
                    dragOffset = .zero
                } else if abs(dx) > 60 && abs(dx) > abs(dy) {
                    // sideways = page
                    model.page(to: model.index + (dx < 0 ? 1 : -1))
                    dragOffset = .zero
                } else {
                    dragOffset = .zero
                }
            }
    }

    private func bounce() {
        withAnimation(.interpolatingSpring(stiffness: 600, damping: 8)) { bounceX = 14 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.interpolatingSpring(stiffness: 600, damping: 8)) { bounceX = 0 }
        }
    }

    private var shredHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up")
            Text("release to Shred")
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(ProtoColor.inkDim)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
        .background(
            LinearGradient(colors: [Color.white.opacity(0.10), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
                .allowsHitTesting(false), alignment: .top
        )
        .allowsHitTesting(false)
    }

    // MARK: the destination bands

    private var bandRack: some View {
        let valid = model.validClicks(for: model.current)
        let zeroClick = (model.current?.clickNames.isEmpty ?? true)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("STREAMS").font(.system(size: 10, weight: .semibold)).tracking(1)
                    .foregroundStyle(ProtoColor.inkFaint)
                Spacer()
                Text("tap to arm · flick photo to send").font(.system(size: 10)).foregroundStyle(ProtoColor.inkFaint)
            }
            .padding(.horizontal, 2)

            ForEach(valid) { click in
                band(click)
            }

            if zeroClick {
                // Inert placeholder — non-arming, dashed, no colour.
                HStack {
                    Text("No Click to publish into")
                        .font(.system(size: 12)).italic()
                        .foregroundStyle(ProtoColor.inkFaint)
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(ProtoColor.hairline)
                )
                .accessibilityIdentifier("proto-band-noclick")
            }
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(
            Color.black.opacity(0.25)
                .overlay(Rectangle().fill(ProtoColor.hairline).frame(height: 1), alignment: .top)
        )
    }

    private func band(_ click: ProtoClick) -> some View {
        let isArmed = model.armed.contains(click.name)
        let isTiePulse = model.rejectionPulse // re-render trigger
        let glyphs = model.deposits[click.name] ?? []
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(click.name).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isArmed ? ProtoColor.ink : ProtoColor.inkDim)
                Text(click.isMyPhotos ? "save to Photos" : "\(glyphs.count) shared")
                    .font(.system(size: 9.5)).foregroundStyle(ProtoColor.inkFaint)
            }
            .frame(width: 84, alignment: .leading)

            // Published glyphs (tap to retract).
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    if glyphs.isEmpty {
                        Text("—").font(.system(size: 11)).foregroundStyle(ProtoColor.inkFaint)
                    } else {
                        ForEach(glyphs, id: \.self) { id in
                            depositGlyph(id: id, band: click.name)
                        }
                    }
                }
            }
            Spacer(minLength: 0)

            // Arm indicator dot.
            Circle()
                .strokeBorder(isArmed ? ProtoColor.lit : ProtoColor.inkFaint, lineWidth: 1.5)
                .background(Circle().fill(isArmed ? ProtoColor.lit : .clear))
                .frame(width: 9, height: 9)
        }
        .padding(.horizontal, 10).frame(height: 60)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(isArmed ? ProtoColor.panel2 : ProtoColor.panel)
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(isArmed ? ProtoColor.lit : ProtoColor.hairline2, lineWidth: isArmed ? 1.5 : 1)
                )
                .shadow(color: isArmed ? Color.white.opacity(0.08) : .clear, radius: 10)
        )
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.12)) { model.toggleArm(click.name) } }
        .opacity(isTiePulse >= 0 ? 1 : 1) // keep dependency on rejectionPulse without visual change
        .accessibilityIdentifier("proto-band-\(PublishModel.abbr(click.name))")
    }

    private func depositGlyph(id: UUID, band: String) -> some View {
        let cap = model.captures.first { $0.id == id }
        return ZStack {
            if let cap {
                ProtoScene(seed: cap.seed, faceCount: cap.faceCount, big: false)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ProtoColor.hairline, lineWidth: 1))
            }
            // Retract affordance (the inverse arrow).
            Image(systemName: "arrow.uturn.left")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.45)))
                .opacity(0.0001) // tappable but visually subtle until pressed; kept simple for the prototype
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { model.retract(captureID: id, from: band) } }
        .accessibilityIdentifier("proto-glyph-\(band)")
        .transition(.scale.combined(with: .opacity))
    }
}
#endif
