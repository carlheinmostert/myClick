# Video capture geometry deferral — stop rendering on the camera's queue

Workline AN4, item A24. The video recorder used to orient, crop and scale every frame in real
time, inside a 33 ms budget it did not fit. That work now happens once, later, in the render
pass that was already decoding and re-encoding every frame anyway.

The change is cheap to describe and has one consequence that is not: the encrypted original we
keep for the Light-Table dwell is now the camera's full field of view, which is **wider than the
shot the photographer composed**. Carl accepted that trade explicitly. This document records the
reasoning, because it otherwise exists only in a chat session.

Written 2026-07-28 against `feat/video-audio-capture`. The sibling document is
[Video audio — capture the track, and control it on playback](video-audio-capture-and-playback-spec.md),
the AN4 spec this change rides alongside; it covers the audio track and the playback sound
control and is not repeated here.

## Table of contents

1. [The symptom](#1-the-symptom)
2. [Why the work moved](#2-why-the-work-moved)
3. [How the geometry travels](#3-how-the-geometry-travels)
4. [Legacy clips — refuse, and make the refusal true](#4-legacy-clips--refuse-and-make-the-refusal-true)
5. [The bitrate trade](#5-the-bitrate-trade)
6. [The privacy consequence, stated plainly](#6-the-privacy-consequence-stated-plainly)
7. [What did not change](#7-what-did-not-change)
8. [Where this is written down normatively](#8-where-this-is-written-down-normatively)

## 1. The symptom

A 30 fps capture gives you 33 milliseconds per frame. Inside that budget the old recorder ran a
full CoreImage pass on the camera's sample-buffer queue for every single frame: orient the buffer
upright, centre-crop it to the photographer's chosen aspect, scale the result down to the
quality ceiling, render it into a pooled pixel buffer, and append it through a pixel-buffer
adaptor.

It did not fit. The hardware delivered about 30 frames per second and only about 22 of them
reached the file. Every loss came back from AVFoundation stamped with the drop reason
`kCMSampleBufferDroppedFrameReason_FrameWasLate` — not out of buffers, not a discontinuity,
simply late. The recorder was the bottleneck, and the clip the photographer got was missing
roughly a quarter of its frames.

That is the measurable version. The plain version: we were doing develop-time housekeeping while
the camera was still running, and the camera lost.

## 2. Why the work moved

None of those three operations is needed until develop time. Nothing between the shutter and the
render looks at the movie's pixels — the clip goes straight into the encrypted pocket and sits
there until the render worker picks it up.

And the render pass is already paying the whole cost. To obscure faces it must decode every
frame and re-encode every frame regardless. Orienting, cropping and scaling inside a decode it
was performing anyway is close to free, whereas doing the same three things on the camera's queue
cost us a quarter of the frames.

So the capture path now hands the writer input the sample buffer untouched, and the identical
three operations happen later, in order, in the render worker's frame loop. The live camera keeps
the frame rate, stabilisation and thermal envelope the OS gives it — which is the same argument
[ADR-0034](../adr/0034-video-and-live-photo-async-pocket-render.md) already made when it moved
face-obscuring off the real-time path. This change applies that reasoning to the last piece of
per-frame work still standing in the camera's way.

## 3. How the geometry travels

The render has to learn what the capture no longer did. Two carriers exist, and only one of them
is authoritative.

**The writer transform is a courtesy to the file.** The recorder still sets a rotation transform
on the asset-writer input, derived from the upright orientation frozen at record time. That makes
the scratch movie self-describing: any player that opens it — QuickTime, a debugging tool, a
future us — sees it the right way up rather than sideways.

**The sealed sidecar record is the authority.** The render must not read the writer transform
back, and this is worth being blunt about. A display transform expresses rotation and nothing
else. It cannot express the aspect crop, and it cannot express the quality downscale. Splitting
one geometry across two carriers, where each carrier knows a different part of it, is exactly how
a 90-degree bug is born. So the whole geometry — upright orientation, target aspect, and the long
and short edge ceilings — travels together as a single value in the item's encrypted pocket
sidecar, and the render reads that one record once.

The record has two cases. The ordinary one says the sealed original is raw sensor pixels and the
render owes it orientation, then crop, then scale, in that order. The other case says the movie is
already in its final geometry and the render owes it nothing.

## 4. Legacy clips — refuse, and make the refusal true

Every clip captured before this change already has orientation, crop and scale baked into its
pixels. Running the render's new geometry pass over one of those would apply the whole thing
twice.

The instinct is to treat a missing geometry record as "must be an old clip, leave it alone." That
is the wrong shape, because it makes a genuine bug — a record written without its geometry —
indistinguishable from an old clip, and silently mis-renders it. A missing record should be a
loud refusal.

A refusal is only fair if nothing legitimate can trip it, so the two halves ship together:

- **The refusal.** The render treats a missing geometry record as an assertion failure rather
  than a case to handle.
- **The one-time migration.** On the next reconcile pass, every pre-existing video record is
  stamped explicitly as already-baked. After that pass, an unstamped video record is a record
  written wrong, not a record written early — and the refusal becomes a true assertion rather
  than collateral damage on the back catalogue.

Three things carry the already-baked stamp, and none of them is a fallback: a clip captured
before the deferral, an already-rendered movie fed back through the render for a Stream
recipient re-mask, and the synthetic identity-transform movies the tests build.

Two details of the migration are deliberate. It keys off the presence of an original movie blob,
never off the record's age — asking the age would stamp a meaningless geometry onto every still
in the pocket and rewrite every sidecar to do it, whereas the movie blob is the exact and only
question being asked. And it rides the loop that was already loading and rewriting sidecars, so
it adds no extra pass over the store.

## 5. The bitrate trade

The video bitrate pin stays where it was, at 10 Mbps. It is not raised to compensate for the
larger frame.

That means the same bit budget now covers the full sensor frame instead of the cropped one, so
the sealed original is slightly softer than the old pre-cropped scratch was. Accepted, for two
reasons. The scratch lives in the encrypted pocket, is never developed, and is never what the
photographer sees. And the movie they do get comes out of the render at the same dimensions as
before, so the delivered result is unchanged.

Raising the pin was considered and rejected: it would buy quality in a file that exists only to
be rendered from and then destroyed, at the cost of more encrypted bytes on disk for the whole
dwell.

## 6. The privacy consequence, stated plainly

This is the part that changed a public promise, not just an implementation.

The sealed original used to hold exactly the frame the photographer composed. It now holds the
camera's full field of view — which is **wider**, and can therefore contain faces the
photographer deliberately framed out of the shot. Someone who stepped out of frame before the
shutter, or who was cropped away by a 4:3 or 16:9 choice, may be present in the retained original
even though they were never in the picture as composed.

Three things bound it, and one thing does not:

- **The delivered render is unchanged.** What reaches Apple Photos, a Click, or any other
  surface is cropped and oriented exactly as before. The widened field of view exists only in the
  sealed original.
- **The custody terms are unchanged.** Same Data Protection class, same per-item key, same
  exclusion from backup, same wrapping under a device-only store key that is never escrowed, same
  crypto-shred on develop or discard.
- **What is not bounded is the duration.** The widened original is not a render-lifetime artifact.
  It is a pocket item, and pocket items are kept until decided — the whole Light-Table dwell,
  across launches, until the photographer develops or discards. A clip left undecided for a week
  holds a week's worth of out-of-frame faces. That is not new retention behaviour, but it is a
  wider thing being retained, and it would be dishonest to describe the exposure as lasting only
  as long as the render.

The trade was put to Carl in those terms and accepted. The alternative — keeping the real-time
crop purely to narrow the scratch — costs a quarter of the frames in every clip we record, which
is a visible product defect traded against a residual that already sits inside the
compromised-device concession the protocol makes elsewhere.

## 7. What did not change

Worth listing, because the blast radius reads larger than it is:

- The obscured render's dimensions, orientation and crop.
- Face obscuring, per-track decisions, and the fail-closed posture.
- The audio track and the playback sound control — that is the sibling AN4 spec.
- The pocket lane, its keys, its journal, and the develop-or-discard shred.
- Still capture. Stills are a separate path and are untouched by all of this.

## 8. Where this is written down normatively

This document is the reasoning. The binding statements live elsewhere and were updated with this
change, not after it:

- [ADR-0005 — Capture on-disk posture](../adr/0005-capture-on-disk-posture.md), amended with the
  widened-scratch trade.
- `PROTOCOL.md` section 8 in the public
  [myclick-protocol](https://github.com/carlheinmostert/myclick-protocol) repo — sections 8.13 and
  8.19, which are the normative and public statement of what the retained video original contains.
