import CoreGraphics

/// The ONE place a detected face becomes a model-ready crop. Both recognition paths and
/// enrolment call this, so the crop fed to MobileFaceNet is standardised identically on
/// every path — templates and probes live in the same canonical space, and a looser or
/// tighter detection box no longer changes the embedding.
///
/// Two levers, same root (issue #44):
///
///  1. **Landmark alignment (preferred).** When the face carries eye-centre landmarks, a
///     similarity transform (rotate + uniform scale + translate) maps the two eyes onto fixed
///     canonical positions in the 112x112 input. This is the pose normalisation MobileFaceNet's
///     ~0.70 threshold assumes; it lifts genuine off-frontal matches (which otherwise graze or
///     miss the threshold) and makes the score robust to box looseness AND head tilt.
///
///  2. **Standardised square-margin crop (fallback).** When eye landmarks are absent (e.g. the
///     Simulator's Revision2 detector, or a non-Vision detector), expand the box by a fixed
///     margin fraction, square it about the face centre, clamp to the image, and crop. A looser
///     and a tighter box of the same face then yield the same effective framing.
///
/// Output is always rendered at the model's native `outputSize` (112x112) so the embedder's own
/// resize is a 1:1 copy — there is no second resample to soften the aligned pixels.
public enum FaceAlignment {

    /// MobileFaceNet / ArcFace input edge. The canonical eye targets below are expressed in this
    /// space; rendering at the same size means the embedder receives the face already framed.
    public static let outputSize: Int = 112

    /// Canonical eye-centre targets in the 112x112 output, top-left origin. These are the standard
    /// ArcFace 5-point template's eye columns (left eye then right eye), the reference positions
    /// MobileFaceNet was trained against. Aligning real eyes onto these is what the threshold expects.
    public static let canonicalLeftEye = CGPoint(x: 38.2946, y: 51.6963)
    public static let canonicalRightEye = CGPoint(x: 73.5318, y: 51.6963)

    /// Fixed margin fraction for the fallback square-margin crop: how far each side of the detected
    /// box is expanded before squaring. 0.25 = grow the box by 25% of its size on every side, so a
    /// tight box and a ~9% looser box of the same face converge to a comparable face framing.
    public static let marginFraction: CGFloat = 0.25

    /// Produce a model-ready, standardised crop for `box` in `upright` (top-left pixel space).
    /// Returns nil only if neither alignment nor the fallback crop can be rendered (the caller then
    /// treats the face as undecidable and fails closed).
    public static func alignedCrop(_ upright: CGImage, _ box: FaceBox) -> CGImage? {
        alignedCropReportingEyeAlignment(upright, box)?.crop
    }

    /// Like `alignedCrop`, but also reports WHICH path produced the crop: `eyesAligned == true` for the
    /// landmark (eye) alignment path, `false` for the square-margin fallback. Callers that infer eye
    /// occlusion conservatively from alignment feasibility (the §4.7 correction path: "eye landmarks could
    /// not be placed" -> store the capture eyes-occluded, which only ever TIGHTENS its matching bar) need
    /// the path, not just the pixels.
    public static func alignedCropReportingEyeAlignment(_ upright: CGImage,
                                                        _ box: FaceBox) -> (crop: CGImage, eyesAligned: Bool)? {
        if let left = box.leftEye, let right = box.rightEye,
           let aligned = alignByEyes(upright, leftEye: left, rightEye: right) {
            return (aligned, true)
        }
        return squareMarginCrop(upright, rect: box.rect).map { ($0, false) }
    }

    // MARK: - Landmark alignment

    /// Render the face into the 112x112 output via the similarity transform that places `leftEye`
    /// and `rightEye` exactly onto the canonical targets. nil if the context cannot be made or the
    /// two eyes coincide (degenerate, no scale defined).
    static func alignByEyes(_ upright: CGImage, leftEye: CGPoint, rightEye: CGPoint) -> CGImage? {
        // We want an affine map T such that T(srcEye) == dstEye for both eyes. A 2-point similarity
        // (uniform scale s, rotation theta, translation t) has exactly 4 DOF and is fully determined
        // by the two correspondences. Derive it in closed form.
        //
        // Source vector between eyes and destination vector between the canonical targets:
        let sdx = rightEye.x - leftEye.x
        let sdy = rightEye.y - leftEye.y
        let ddx = canonicalRightEye.x - canonicalLeftEye.x
        let ddy = canonicalRightEye.y - canonicalLeftEye.y

        let srcLen2 = sdx * sdx + sdy * sdy
        guard srcLen2 > 1e-6 else { return nil }   // eyes coincide -> no transform

        // Similarity = scale * rotation. Writing R*s as the 2x2 [[a, -b],[b, a]], the mapping of the
        // eye-to-eye vector (sdx,sdy) -> (ddx,ddy) solves to:
        //     a = (sdx*ddx + sdy*ddy) / |src|^2
        //     b = (sdx*ddy - sdy*ddx) / |src|^2
        // (a encodes scale*cos(theta), b encodes scale*sin(theta).)
        let a = (sdx * ddx + sdy * ddy) / srcLen2
        let b = (sdx * ddy - sdy * ddx) / srcLen2

        // Translation so the LEFT eye lands on its canonical target:
        //     dst = M * src + t   =>   t = dstLeft - M * srcLeft
        let tx = canonicalLeftEye.x - (a * leftEye.x - b * leftEye.y)
        let ty = canonicalLeftEye.y - (b * leftEye.x + a * leftEye.y)

        // CGContext has a bottom-left origin and applies the CTM to model coords; our points are in
        // top-left pixel space. Drawing the source image at its full height into a top-left context
        // and reading back is handled by flipping the context vertically once, so the transform we
        // built in top-left space applies directly to top-left pixel coordinates.
        let out = outputSize
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrderDefault.rawValue
        guard let ctx = CGContext(data: nil,
                                  width: out, height: out,
                                  bitsPerComponent: 8,
                                  bytesPerRow: out * 4,
                                  space: colorSpace,
                                  bitmapInfo: bitmapInfo) else { return nil }
        ctx.interpolationQuality = .high

        // Map top-left destination space onto CGContext's bottom-left model space: flip Y about the
        // output centre. Then apply the similarity transform (built in top-left coords). Finally draw
        // the upright image, itself flipped back to top-left so its pixels land where the transform
        // expects them.
        ctx.translateBy(x: 0, y: CGFloat(out))
        ctx.scaleBy(x: 1, y: -1)                 // now drawing in a top-left destination frame
        ctx.concatenate(CGAffineTransform(a: a, b: b, c: -b, d: a, tx: tx, ty: ty))
        let imgH = CGFloat(upright.height)
        ctx.translateBy(x: 0, y: imgH)
        ctx.scaleBy(x: 1, y: -1)                 // undo CG's bottom-left for the source draw
        ctx.draw(upright, in: CGRect(x: 0, y: 0, width: CGFloat(upright.width), height: imgH))

        return ctx.makeImage()
    }

    // MARK: - Standardised square-margin crop (fallback)

    /// Expand `rect` by `marginFraction` on every side, square it about the face centre, clamp to the
    /// image, and crop. Rendered to the 112x112 output so it matches the aligned path's framing scale.
    /// nil if the squared rect lands empty or the crop/render fails.
    static func squareMarginCrop(_ upright: CGImage, rect: CGRect) -> CGImage? {
        let imgBounds = CGRect(x: 0, y: 0, width: CGFloat(upright.width), height: CGFloat(upright.height))

        // Margin: grow by marginFraction of the box size on each side.
        let mx = rect.width * marginFraction
        let my = rect.height * marginFraction
        let expanded = rect.insetBy(dx: -mx, dy: -my)

        // Square about the centre using the larger side, so the face keeps its aspect and fills the
        // square consistently whether the detector handed us a tight or a loose box.
        let side = max(expanded.width, expanded.height)
        let cx = expanded.midX, cy = expanded.midY
        let square = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)

        let clamped = square.intersection(imgBounds).integral
        guard !clamped.isEmpty, let crop = upright.cropping(to: clamped) else { return nil }

        // Render to the model's native size so the embedder's own resize is a 1:1 copy.
        //
        // FAIL LOUD, not wrong-size: if the render context can't be made or `makeImage()` returns nil
        // (both can happen under memory pressure), return nil rather than the full-resolution `crop`.
        // A full-res crop fed to the embedder is resampled through an UNCONTROLLED path — the pixel
        // distribution entering MobileFaceNet differs from its 112x112 training distribution, so the
        // resulting embedding is semantically invalid and craters cosine similarity, silently
        // classifying an enrolled child as a stranger. nil lets the caller fail closed (obscure the
        // face) instead of matching against a garbage embedding (issue #615).
        let out = outputSize
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrderDefault.rawValue
        guard let ctx = CGContext(data: nil,
                                  width: out, height: out,
                                  bitsPerComponent: 8,
                                  bytesPerRow: out * 4,
                                  space: colorSpace,
                                  bitmapInfo: bitmapInfo) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: CGFloat(out), height: CGFloat(out)))
        return ctx.makeImage()
    }
}
