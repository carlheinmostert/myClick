import SwiftUI

/// The full-screen INSPECT + manual face-fix editor for one persisted Light Table frame.
///
/// This is the Light Table's counterpart to `ReviewView`'s interactive card: it drives the SAME
/// `ZoomableImageView` + `MarkerAnnotationView` machinery (native pinch / pan / double-tap, the marker
/// add / select / move / resize / delete + reverse-detect-on-tap editing), but against a frame that
/// already lives in the encrypted pocket rather than an in-memory `ReviewQueue` item.
///
/// FLOW (mirrors `ReviewView`, substituting the pocket for `ReviewQueue`):
///  - Working copy. On appear it seeds a mutable `editFaces: [ReviewFace]` from the frame's persisted
///    `FaceRecord`s (via `FaceBridge.face`). All edits mutate this local copy, exactly as `ReviewQueue`
///    mutates its item's `faces`.
///  - The original on demand. It decrypts the frame's original once (`session.original(of:)`) into
///    `original`. The throw is handled LOUD, not swallowed: on failure the editor stays VIEW-ONLY
///    (markers render but are non-interactive, no add/edit/persist) and logs — there is no original to
///    re-obscure against, so editing is impossible and we never silently pretend otherwise.
///  - Re-obscured display render. Whenever `editFaces` changes it recomputes the obscured render from
///    the original + the hidden faces' rects using the SAME `SegmentationObscurer` the review tray uses
///    (the `ImageObscuring` protocol), so the user sees the effect of each edit immediately. Cached in
///    `display` and rebuilt only when the blur set changes (mirrors `ReviewView.refreshObscuredCache`).
///  - Persist on close. If `editFaces` changed from the seed, the final render is re-obscured and
///    persisted via `session.applyFaceFix(id:render:faces:)`. A persist throw is logged LOUD.
///
/// Coordinate spaces + marker hit-testing are entirely owned by `ZoomableImageView` /
/// `MarkerAnnotationView` (image-pixel space, top-left origin) and are reused verbatim — the same code
/// that is on-device-validated for `ReviewView`.
struct LightTableInspectEditor: View {
    @ObservedObject var session: LightTableSession
    /// The frame the editor opened on. While in focus mode the user can page left/right between photos
    /// (at fit), which advances `session.currentIndex`; the live frame is then resolved from the session
    /// by index (see `frame`), not from this fixed value — so it only seeds the FIRST appearance.
    let initialFrame: LightTableFrame
    /// Label builders, evaluated live against `session.currentIndex` so they stay correct as the user
    /// pages. (The table owns the "3B · NN" / "NN / total" formatting; the editor just calls these.)
    let frameNumberFor: (LightTableFrame) -> String
    let positionLabelFor: (LightTableFrame) -> String
    var onClose: () -> Void

    /// The frame currently shown — resolved LIVE from the session index so paging in focus mode tracks.
    /// `session.currentIndex` pages the NEGATIVES strip (undecided frames), which is where inspect is
    /// entered from, so it resolves against `negativeFrames`. Falls back to the frame the editor opened on
    /// if the index is somehow out of range.
    private var frame: LightTableFrame {
        let f = session.negativeFrames
        if session.currentIndex >= 0, session.currentIndex < f.count { return f[session.currentIndex] }
        return initialFrame
    }
    private var frameNumber: String { frameNumberFor(frame) }
    private var positionLabel: String { positionLabelFor(frame) }

    // Zoom feel, matching ReviewView's inspect surface.
    private let maxZoom: CGFloat = 5
    private let doubleTapZoom: CGFloat = 2.5

    // The SAME obscurer the review tray uses (the ImageObscuring protocol). Re-obscures the original
    // against the current hidden-face rects so the user sees each edit's effect.
    private let obscurer: ImageObscuring = SegmentationObscurer()
    // Reverse-detection for tap-to-add (the human backstop), exactly as ReviewQueue uses it.
    private let manualCapture = ManualFaceCapture()

    // The mutable working copy of the frame's faces — seeded from the persisted records on appear. All
    // edits mutate this; on close it is bridged back to FaceRecords and persisted.
    @State private var editFaces: [ReviewFace] = []
    // A fingerprint of the faces as first seeded (rect + hidden-state per face, in order), so close()
    // can tell whether anything actually changed -> whether to persist. Captures a hidden-state toggle
    // on a detected face (rect unchanged) as well as a moved/added/removed manual face.
    @State private var seedFingerprint: [FaceFingerprint] = []
    // The frame's decrypted original (the re-obscure basis). nil until decrypted; stays nil (view-only)
    // if the decrypt threw.
    @State private var original: CGImage?
    // The cached re-obscured render shown in the scroll view. Recomputed only when the blur set changes.
    @State private var display: CGImage?
    @State private var displayBlurKey: [CGRect] = []

    @State private var selectedFaceId: UUID?
    @State private var inspectZoom: CGFloat = 1
    @State private var resetToken = 0

    /// Editing is only possible once the original decrypted. Without it there is nothing to re-obscure
    /// against, so markers render for context but do not accept taps/handles (fail-loud, not fake).
    private var editable: Bool { original != nil }

    /// The blur rects (hidden faces) — the obscurer input, and the change key for the display cache.
    private var blurRects: [CGRect] { editFaces.filter { $0.isHidden }.map { $0.rect } }

    var body: some View {
        let trimHidden = inspectZoom > 1.001
        // Show the live re-obscured edit render once we have it; until the original decrypts, fall back
        // to the persisted render so the frame is never blank.
        let shown = display ?? frame.render
        return ZStack {
            Color.black.ignoresSafeArea()
            NegativeTrimFrame(frameNumber: frameNumber,
                              positionLabel: positionLabel,
                              trimHidden: trimHidden) {
                ZoomableImageView(image: shown,
                                  imageSize: CGSize(width: shown.width, height: shown.height),
                                  maxZoom: maxZoom,
                                  doubleTapZoom: doubleTapZoom,
                                  resetToken: resetToken,
                                  markers: markerSpecs,
                                  selectedFaceId: selectedFaceId,
                                  // Markers are interactive ONLY once the original is in hand (issue
                                  // #153 slice-1 follow-up): editing re-obscures against the original,
                                  // so with no original there is nothing to edit and the layer stays
                                  // display-only (fail-loud on the decrypt, not a fake editor).
                                  markersInteractive: editable,
                                  zoomScale: $inspectZoom,
                                  onAddFace: { imagePoint in
                                      if let newId = addManualFace(atImagePoint: imagePoint) {
                                          var t = Transaction(); t.disablesAnimations = true
                                          withTransaction(t) { selectedFaceId = newId }
                                      }
                                  },
                                  onSelectFace: { id in
                                      var t = Transaction(); t.disablesAnimations = true
                                      withTransaction(t) { selectedFaceId = id }
                                  },
                                  onToggleDetected: { id in toggleDetected(id: id) },
                                  onUpdateFace: { id, rect in updateManualFace(id: id, rect: rect) },
                                  onRemoveFace: { id in
                                      removeFace(id: id)
                                      if selectedFaceId == id { selectedFaceId = nil }
                                  },
                                  onDeselect: {
                                      var t = Transaction(); t.disablesAnimations = true
                                      withTransaction(t) { selectedFaceId = nil }
                                  },
                                  // Focus-mode paging: at FIT a horizontal swipe pages to the prev/next
                                  // photo and stays in focus on the new one (issue #153). The browse pan
                                  // is the SAME fit-gated horizontal recogniser ReviewView uses; while
                                  // zoomed it never fires (the scroll view owns the pan), so a zoomed-in
                                  // horizontal drag still pans the image — no paging while zoomed.
                                  onBrowseEnded: { dx in pageInFocus(dx) })
            }
            // The reset-zoom control stays in-flow (only present while zoomed). The CLOSE control is
            // pinned in the safe area below (mirrors the table's Switch off fix), so it can never tuck
            // under the status bar / Dynamic Island.
            resetControl(trimHidden: trimHidden)
        }
        // The way OUT of focus mode — a high-contrast dark circle + white xmark, pinned top-leading in the
        // safe area so it can NEVER tuck behind the status bar / Dynamic Island (same fix as the table's
        // Switch off button). Clearly tappable; always visible.
        .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
            Button { close() } label: {
                Image(systemName: "xmark")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(.black.opacity(0.5), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
            }
            .padding(.leading, 18)
            .padding(.top, 6)
        }
        .onAppear { seed() }
        // Paging in focus mode swaps `frame` (a new id). Re-seed the working copy + decrypt the new
        // original for the frame now centred. The previous frame's pending edit was already persisted in
        // `pageInFocus` BEFORE the index advanced, so this only ever seeds a clean new frame.
        .onChange(of: frame.id) { _, _ in seed() }
    }

    // MARK: chrome

    /// The reset-to-fit control, shown only while zoomed past fit. Pinned trailing in the safe area so it
    /// mirrors the close control and never tucks under the Dynamic Island.
    @ViewBuilder
    private func resetControl(trimHidden: Bool) -> some View {
        if trimHidden {
            VStack {
                HStack {
                    Spacer()
                    Button { resetToken += 1 } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(.black.opacity(0.5), in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
                    }
                    .padding(.trailing, 18)
                    .padding(.top, 6)
                }
                Spacer()
            }
        }
    }

    /// Project the working faces into the annotation layer's display specs. Identical projection to
    /// `ReviewView.markerSpecs` (caption recognised people only).
    private var markerSpecs: [MarkerSpec] {
        editFaces.map { face in
            let recognised = face.source == .detected && face.isMatch && !face.isHidden
            return MarkerSpec(id: face.id,
                              imageRect: face.rect,
                              isManual: face.source == .manual,
                              isHidden: face.isHidden,
                              caption: recognised ? face.name : "")
        }
    }

    // MARK: lifecycle

    /// Seed the working copy + decrypt the original (loud on failure), then build the first edit render.
    /// Re-runnable: paging in focus mode calls this for the newly-centred frame, so it clears the previous
    /// frame's display cache first (otherwise `refreshDisplay`'s blur-set guard could keep the old render).
    private func seed() {
        // Clear the previous frame's cache so the new frame always re-renders from its own original.
        display = nil
        displayBlurKey = []
        original = nil
        resetToken += 1   // drop any leftover zoom from the previous frame so the new one opens at fit
        editFaces = frame.faces.map(FaceBridge.face)
        seedFingerprint = editFaces.map(FaceFingerprint.init)
        do {
            // Decrypt the pocket original for the re-obscure basis. A throw means we cannot edit this
            // frame (no original to obscure against) — stay view-only and say so in the log, never
            // pretend the edit took.
            original = try session.original(of: frame.id)
            refreshDisplay()
        } catch {
            original = nil
            print("[LightTable] inspect: could not decrypt original for \(frame.id): \(error). Inspect is view-only.")
        }
    }

    /// Rebuild the cached re-obscured render from the original + the current hidden-face rects, but only
    /// when the blur set actually changed (mirrors ReviewView.refreshObscuredCache: keeps the heavy
    /// SegmentationObscurer pass off redundant calls). No original -> nothing to render (view-only).
    private func refreshDisplay() {
        guard let original else { return }
        let rects = blurRects
        guard rects != displayBlurKey || display == nil else { return }
        // The obscurer blurs exactly the rects passed; an empty set returns the original unchanged.
        // A nil render (obscurer failure) is logged loud and leaves the previous frame shown rather than
        // a blank — fail-loud, no silent swap.
        if let out = obscurer.obscure(original, blurring: rects) {
            display = out
            displayBlurKey = rects
        } else {
            print("[LightTable] inspect: re-obscure failed for \(frame.id) — keeping the previous render.")
        }
    }

    // MARK: editing model (mirrors ReviewQueue's face-editing surface, against editFaces)

    /// Reverse-detect a face at `imagePoint` (image px) on the decrypted original and append the hidden,
    /// blur-only ReviewFace. Returns its id so the caller can auto-select it. Mirrors
    /// `ReviewQueue.addManualFace`. No-op (nil) when view-only.
    private func addManualFace(atImagePoint imagePoint: CGPoint) -> UUID? {
        guard let original else { return nil }
        let face = manualCapture.face(atImagePoint: imagePoint, in: original)
        editFaces.append(face)
        refreshDisplay()
        return face.id
    }

    /// Flip a detected face's hide/show state. Mirrors `ReviewQueue.toggleFace` (here keyed by id).
    private func toggleDetected(id: UUID) {
        guard let i = editFaces.firstIndex(where: { $0.id == id }) else { return }
        editFaces[i].isHidden.toggle()
        refreshDisplay()
    }

    /// Move/resize a MANUAL face by id. Detected faces are not adjustable. Mirrors
    /// `ReviewQueue.updateManualFace`.
    private func updateManualFace(id: UUID, rect: CGRect) {
        guard let i = editFaces.firstIndex(where: { $0.id == id }), editFaces[i].source == .manual else { return }
        editFaces[i].rect = rect
        refreshDisplay()
    }

    /// Remove a face by id. Mirrors `ReviewQueue.removeFace`.
    private func removeFace(id: UUID) {
        editFaces.removeAll { $0.id == id }
        refreshDisplay()
    }

    // MARK: focus-mode paging

    /// Page to the prev/next photo and stay in focus mode (issue #153). The browse pan only fires at fit
    /// (the scroll view owns horizontal drag while zoomed), so this never pages a zoomed image. ANY pending
    /// face-fix on the current frame is persisted FIRST (against the frame id captured BEFORE the index
    /// moves), then the index advances — `.onChange(of: frame.id)` re-seeds the editor for the new frame.
    private func pageInFocus(_ dx: CGFloat) {
        let threshold: CGFloat = 48
        guard abs(dx) > threshold else { return }   // a stray tiny drag shouldn't page
        let n = session.negativeFrames.count
        guard n > 0 else { return }
        let dir = dx < 0 ? 1 : -1                    // swipe LEFT -> next; swipe RIGHT -> prev
        let next = min(max(0, session.currentIndex + dir), n - 1)
        guard next != session.currentIndex else { return }   // at an end: nothing to do
        // Persist the current frame's edits before we leave it, against the id we're STILL on.
        persistIfChanged(for: frame)
        // Advancing the index swaps `frame`; the onChange re-seeds (decrypts the new original) + resets
        // selection so a stale selection can't leak onto the new frame.
        selectedFaceId = nil
        session.currentIndex = next
    }

    // MARK: persist on close

    /// Persist the face-fix if anything changed, then dismiss. Delegates to `persistIfChanged` against the
    /// frame currently in hand.
    private func close() {
        persistIfChanged(for: frame)
        onClose()
    }

    /// Persist the face-fix for `target` if anything changed. "Changed" is any difference in the ordered
    /// (rect + hidden-state) fingerprint — an add, a remove, a moved/resized manual ellipse, or a
    /// detected-face hide/show toggle. On no change we skip the write entirely. Called on close AND before
    /// paging away, so an edit is never lost when the user swipes to the next photo.
    private func persistIfChanged(for target: LightTableFrame) {
        guard let original else { return }   // view-only: nothing was editable, nothing to persist
        guard editFaces.map(FaceFingerprint.init) != seedFingerprint else { return }
        // Re-obscure the FINAL render from the original + the final hidden rects, then persist the
        // corrected faces. The store call is load-bearing — a throw is logged LOUD, never swallowed.
        guard let finalRender = obscurer.obscure(original, blurring: blurRects) else {
            print("[LightTable] inspect: final re-obscure failed for \(target.id) — face-fix NOT persisted.")
            return
        }
        do {
            try session.applyFaceFix(id: target.id, render: finalRender, faces: editFaces)
        } catch {
            print("[LightTable] inspect: applyFaceFix failed for \(target.id): \(error). Face-fix NOT persisted.")
        }
    }
}

/// A change fingerprint of one face: its rect + whether it is obscured. Equatable so close() can detect
/// any edit (move/resize/add/remove/toggle) by comparing the ordered list against the seed snapshot.
private struct FaceFingerprint: Equatable {
    let rect: CGRect
    let isHidden: Bool
    init(_ f: ReviewFace) { rect = f.rect; isHidden = f.isHidden }
}
