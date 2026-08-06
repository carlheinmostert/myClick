// MyClick/Review/LightTable/LoupeEditStackResync.swift
//
// THE LOUPE'S RE-SEED AFTER A HOST UNDO (ADR-0035 photo-level edit stack).
//
// The loupe (`LightTableInspectEditor`) is not a window onto the session — it holds a WORKING COPY: its own
// `editFaces` mirror plus a cached `display` render and the five cache keys that decide when that render is
// rebuilt. Every edit the loupe itself performs writes both sides, so the copy and the session agree.
//
// The host toolbar's Undo does NOT go through the loupe. It calls `LightTableSession.undoEdit`, which rewrites
// the session's frame (faces + render + thumbnail) underneath a loupe that is still drawing its own cached copy.
// For a style / DoF / focus-stroke undo the loupe noticed by luck: those ops invert into session state the loupe
// already watches (`styleOverrides`, `dofPhotos`, `dofBrush`). A REMOVAL inverts into `frames[i].faces[].isRemoved`
// — which the loupe MIRRORS — so nothing the loupe watched ever changed and the erased person did not come back.
//
// Worse than the invisible repaint: the stale mirror still said `isRemoved`, so the NEXT loupe edit re-rendered
// from it and SILENTLY RE-ERASED the person, persisting it with no new stack op — the stack read empty while the
// pixels were gone. So the answer is not "repaint the cache", it is "adopt the session's state wholesale".
//
// This file is that adoption, as a pure value so it can be proven without a SwiftUI host:
//   - `popped(from:to:)`  — was a stack depth change an UNDO on the photo on screen (not a page to another one)?
//   - `workingCopy(for:…)` — the whole working copy the loupe must adopt from the restored frame.
//
// TWO INVARIANTS ARE LOAD-BEARING HERE, and both were wrong in the dead `performRemovalUndo` this replaces:
//   1. `display` comes from `frame.render` — the FULL-RES render — NEVER `frame.displayRender`, which falls back
//      to the THUMBNAIL. `editFaces[].rect` live in full-res pixel coordinates, so installing a thumbnail as the
//      drawn image breaks the marker projection and the tap un-projection (the loupe's `displayedImage` contract).
//      A dehydrated frame therefore yields `display == nil` + `needsRebuild`, and the caller re-obscures from the
//      decrypted original instead of drawing something smaller than the coordinate space.
//   2. ALL FIVE display-cache keys are restamped. Leaving `displayBrushKey` / `displayRemovedKey` behind (as the
//      dead function did) leaves the cache claiming to be rendered under state it is not.

import Foundation
import CoreGraphics

/// The loupe's cached working copy of one photo, as a value: the face mirror, the drawn render, and the five
/// keys that gate `refreshDisplay()`'s rebuild. Not `Equatable` — `CGImage` isn't; tests compare the fields.
struct LoupeWorkingCopy {
    let faces: [ReviewFace]
    /// The full-res render to draw, or nil when the frame is dehydrated (see `needsRebuild`).
    let display: CGImage?
    let blurKey: [CGRect]
    let styleToken: String
    let dofKey: Bool
    let brushKey: Int
    let removedKey: Int

    /// The frame carried no full-res render: the caller MUST rebuild `display` from the decrypted original.
    /// Never satisfy this by reaching for the thumbnail — see invariant 1 in the file header.
    var needsRebuild: Bool { display == nil }
}

/// Pure rules for re-seeding the loupe when the host pops an op off the inspected photo's edit stack.
enum LoupeEditStackResync {

    /// A photo id paired with its edit-stack depth. The PAIR is what the loupe watches: depth alone changes when
    /// the user simply PAGES to a neighbouring negative (a different photo with a different stack), and treating
    /// that as an undo would fight `seed()` for the freshly-opened frame.
    struct StackDepth: Equatable {
        let photoID: UUID
        let depth: Int
    }

    /// True when `new` represents an op being POPPED off the SAME photo's stack — the one signal that means
    /// "the session just rewrote this photo's faces and render under me". A page (different id) is false, and so
    /// is a PUSH (an edit the loupe itself just made, which already wrote both sides).
    static func popped(from old: StackDepth, to new: StackDepth) -> Bool {
        old.photoID == new.photoID && new.depth < old.depth
    }

    /// The working copy the loupe must adopt from the session's restored frame. `styleToken` / `dof` /
    /// `brushFingerprint` are passed in rather than read here because they live on the session's per-photo maps,
    /// not on the frame — the caller resolves them through the same session accessors `refreshDisplay()` uses, so
    /// the keys stamped here are byte-identical to the ones a rebuild would stamp.
    static func workingCopy(for frame: LightTableFrame, styleToken: String, dof: Bool,
                            brushFingerprint: Int) -> LoupeWorkingCopy {
        let faces = frame.faces.map(FaceBridge.face)
        return LoupeWorkingCopy(
            faces: faces,
            // Invariant 1: the FULL-RES render only. `frame.displayRender` would hand back the thumbnail here.
            display: frame.render,
            // Must match the editor's `blurRects` exactly, or the rebuild guard mis-fires.
            blurKey: faces.filter { $0.isHidden }.map { $0.rect },
            styleToken: styleToken,
            dofKey: dof,
            brushKey: brushFingerprint,
            removedKey: faces.filter { $0.isRemoved }.count)
    }
}
