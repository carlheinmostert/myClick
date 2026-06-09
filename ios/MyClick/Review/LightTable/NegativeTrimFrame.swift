import SwiftUI

/// The static film-frame plate: a black filmstrip rebate above and below the content, each rebate
/// carrying a row of clear sprocket rectangles and a monospaced frame-number label. The whole frame
/// has a 6pt corner radius and clips its content (the `--film-edge` look from the mockup).
///
/// `trimHidden` drops the rebates and renders the content full-bleed — the zoom-inspect mode, where the
/// film trim gets out of the way so the photo can fill the plate.
struct NegativeTrimFrame<Content: View>: View {
    let frameNumber: String
    let positionLabel: String
    var trimHidden: Bool = false
    @ViewBuilder var content: () -> Content

    private let rebate: CGFloat = 26

    var body: some View {
        if trimHidden {
            content().clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            ZStack {
                content()
                    .padding(.vertical, rebate)
                VStack(spacing: 0) {
                    rebateRow(number: frameNumber, alignTrailing: true)
                    Spacer(minLength: 0)
                    rebateRow(number: positionLabel, alignTrailing: false)
                }
            }
            .background(Color(white: 0.05))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func rebateRow(number: String, alignTrailing: Bool) -> some View {
        HStack(spacing: 9) {
            if alignTrailing { Spacer(minLength: 0) }
            ForEach(0..<6, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.91))
                    .frame(width: 13, height: 10)
            }
            Text(number).font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(white: 0.82))
            if !alignTrailing { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 12)
        .frame(height: rebate)
    }
}
