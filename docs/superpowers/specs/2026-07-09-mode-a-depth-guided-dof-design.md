# Mode A depth-guided DoF quality tier — design addendum

*Status: Accepted product locks (Carl, 2026-07-09). Addendum to [Obscure styles & destination lenses](2026-07-07-obscure-styles-and-destination-lenses-design.md) §4.1 / §7. Implements the quality-tier note that named `AVDepthData` for Mode A. Normative data-flow: myclick-protocol `PROTOCOL.md` §8.8 / §8.9 (encrypted depth sidecar) and §7.12 (conditional anonymity — unchanged).*

## Table of contents

1. [Why this exists](#1-why-this-exists)
2. [Product locks](#2-product-locks)
3. [Capture — when we request AVDepthData](#3-capture--when-we-request-avdepthdata)
4. [Persist — encrypted depth sidecar](#4-persist--encrypted-depth-sidecar)
5. [Render — tier selection](#5-render--tier-selection)
6. [Provenance](#6-provenance)
7. [Fail-closed fallback](#7-fail-closed-fallback)
8. [Brush / refine-focus](#8-brush--refine-focus)
9. [Non-goals](#9-non-goals)
10. [Implementation slices](#10-implementation-slices)
11. [Device verification (when Carl asks to install)](#11-device-verification-when-carl-asks-to-install)

## 1. Why this exists

The shipped fake depth-of-field option keeps recognised people sharp via person-**instance** segmentation and melts everything else with a **flat** Gaussian scene blur. That is honest and privacy-safe, but optically flat: every non-kept pixel gets the same radius, so near and far background read the same.

The 2026-07-07 workshop already named a higher-quality tier: Mode A can use true capture-time depth (`AVDepthData`) so per-pixel depth drives bokeh falloff. Phase 3 of the DoF plan explicitly left that out of scope. This addendum locks the product rules and the on-device data flow so the feature can land on `feat/upgraded-dof` without inventing privacy posture mid-implementation.

## 2. Product locks

Accepted 2026-07-09:

1. **Mode A only for true depth.** Mode B (import) stays on today's segmentation + flat-Gaussian path. No monocular / estimated depth for imports.
2. **Depth is stored encrypted with the original** as a pocket blob sidecar — never as a clear biometric of strangers, never synced, never transmitted.
3. **Instance mask still answers "who stays sharp."** Depth only answers **"how much blur"** outside that mask. Depth never promotes a stranger into the sharp set.
4. **Fail closed.** No depth, bad depth, or a depth map that fails validation → **current segmentation DoF** (flat Gaussian), never a half-broken hybrid that under-blurs strangers.

## 3. Capture — when we request AVDepthData

**When.** Mode A still capture on `AVCapturePhotoOutput`, only when the active photo format / output reports depth delivery as supported (`isDepthDataDeliverySupported` / enabled on the output, and the photo settings can request it).

**How.**

- At session configure time: if the photo output supports depth delivery for the current device/format, enable `isDepthDataDeliveryEnabled` on the output.
- At shutter: set `AVCapturePhotoSettings.isDepthDataDeliveryEnabled = true` when the output still reports support; otherwise leave it off (no error — capture proceeds without depth).
- On `didFinishProcessingPhoto`: read `photo.depthData` (`AVDepthData`). If present, convert to a stable on-device representation (see §4) **in memory** and attach it to the capture handoff alongside the compressed still. If absent or conversion fails, the capture continues with **no** depth payload (loud log; not a failed shutter).

**What we do not do.**

- Do not block shutter on depth.
- Do not request depth on Mode B import paths.
- Do not persist depth in the clear, in EXIF of the developed JPEG, or in any server-bound payload.
- Do not treat depth as a recognition signal (no depth-based face matching, no stranger biometric).

**Hardware honesty.** Dual-camera / TrueDepth / LiDAR availability varies by device and active lens. Absence is normal; the product promise is "use depth when the phone gave us a trustworthy map," not "every Mode A shot has cinematic DoF."

## 4. Persist — encrypted depth sidecar

Depth rides with the pocket item under the **same** per-item content key and device-store-key wrapping as the original and render (ADR-0006 / ADR-0008 / PROTOCOL §8.8). No new key material.

| Piece | Shape |
|-------|--------|
| Blob file | `<id>.depth.enc` — AES-256-GCM sealed under the item's content key; `NSFileProtectionComplete`; excluded from backup |
| Journal field | `PocketRecord.depthBlob: String?` — optional blob name; `nil` / missing = no depth (legacy and Mode B) |
| Payload format | Versioned binary envelope: magic + version + width + height + pixel format tag + raw depth/disparity samples (float32 disparity or depth, documented in code). Orientation already applied so samples align with the upright original `CGImage` used by the Light Table |
| Lifetime | Same as the encrypted original: written at `putUndecided`, crypto-shredded with the item on discard / develop shred; orphan blobs swept by reconcile |
| Atomicity | Blobs first (original, render, thumb, **depth if present**), sidecar last (commit marker). A torn write with depth blob but no sidecar is orphan-deleted; a sidecar naming a missing depth blob is treated as **no depth** (fail closed to segmentation tier — never a crash, never a hybrid) |

**Privacy class.** Depth is a geometric map of the scene, not an embedding, but it can outline people. It is therefore treated as **sensitive capture residue**: device-local, encrypted, never clear on disk, never leaving the device, shredded with the original. It is **not** a persistent biometric of unconsented faces in the PROTOCOL §7.2 sense (we do not store stranger embeddings), and it must never be used to identify or enrol anyone.

**Mode B.** Import `putUndecided` never writes a depth blob. `depthBlob` stays nil.

## 5. Render — tier selection

The DoF renderer gains an explicit tier:

| Tier | When | Scene blur |
|------|------|------------|
| **Depth-guided** | Mode A pocket item has a decryptable, validated depth map **and** a kept-person instance mask | Variable blur radius from depth relative to the kept subjects' focal depth (e.g. `CIMaskedVariableBlur` or equivalent multi-band composite), **clipped by the kept-instance mask** so kept people stay tack sharp |
| **Segmentation** (today) | No depth, bad depth, Mode B, or validation failure | Flat Gaussian over everything outside the kept-instance mask (current `DepthOfFieldRenderer`) |

**Division of labour (load-bearing):**

- **Instance mask** → who is sharp (union of recognised / brush-kept people; stranger knockout; PROTOCOL §7.12 kept-mask completion).
- **Depth** → how strong the bokeh is in the melted region only. Depth samples under the kept mask are ignored for sharpness (mask wins). Depth never expands the sharp set.

**Conditional anonymity (PROTOCOL §7.12) is unchanged.** For depth-guided tier, "local scene blur at that head" is the **depth-derived radius at the head's location** (e.g. median depth in the face rect mapped through the same radius curve). Fail-closed: if local radius cannot be confirmed ≥ floor, obscure before blur.

**API shape (implementation target).** Extend the render seam so callers can pass optional depth (e.g. `depthMap: DepthMap?`). Session wiring decrypts `depthBlob` when DoF is on; nil → segmentation tier. No silent mix of flat + partial depth.

## 6. Provenance

Developed photos already stamp `"dof": true` when the option was on (additive field). Depth-guided vs segmentation is a **quality tier of the same option**, not a new user-facing style.

| Field | Rule |
|-------|------|
| `dof` | Unchanged — true when the DoF option was applied |
| `dofTier` (additive, optional) | Present only when `dof` is true **and** the burned render used depth-guided blur. Wire values: `"depth"` (Mode A true-depth) or omit / `"seg"` for segmentation. Absent on pre-tier stamps = treat as segmentation. Identity-free; no schema bump |

On-device report copy may say "Depth of field" today; when `dofTier == depth`, surface **"Depth-guided depth of field"** vs **"Depth of field"** (segmentation) so Carl can audit which path burned. No server field; stamp stays in-file only (ADR-0014).

## 7. Fail-closed fallback

Any of the following → **segmentation tier** for that render (and no `dofTier: depth` on develop):

- No `depthBlob` on the record
- Decrypt / decode failure
- Dimension mismatch vs original (after orientation)
- Non-finite / empty / all-zero depth samples
- Instance mask unavailable (option still refuses entirely — same as today; depth cannot rescue a missing mask)
- Depth-guided Core Image path returns nil

**Never:**

- Sharp strangers because depth said they were "far"
- A hybrid that blurs only part of the background with depth and leaves the rest sharp
- Persisting clear depth after a failed seal
- Inferring depth for Mode B

Failures log loud. User-visible behaviour for "DoF on" remains: option applies; quality may be the flat path without a blocking error (depth is opportunistic). Mask failure still refuses the option.

## 8. Brush / refine-focus

The existing refine-focus brush still edits **who is in the kept set** (instance / face resolution). Depth is not brushable in v1. Brush + depth-guided tier: re-render with the updated kept mask and the same stored depth map. Stranger privacy rules (PROTOCOL §7.12) still apply after every brush stroke.

## 9. Non-goals

- Mode B monocular / ML depth estimation
- Using depth for recognition, enrolment, or stranger biometrics
- Shipping depth in developed JPEG EXIF/XMP beyond the identity-free `dof` / `dofTier` tokens
- Server sync or relay of depth blobs
- Replacing instance segmentation with depth-only subject selection
- Video / Live Photo depth-guided DoF (stills first; named follow-on)
- Requiring LiDAR or dual cameras for the DoF option to appear

## 10. Implementation slices

Ordered for `feat/upgraded-dof` (merge target `feat/general2`, wave `light-table-wave-july`):

1. **Capture** — enable depth delivery where supported; attach depth to the Mode A capture handoff.
2. **Persist** — optional `depthBlob` + sealed `<id>.depth.enc`; shred / reconcile / `putUndecided` wiring.
3. **Render** — tier selection; depth-driven variable blur clipped by kept mask; fallback to flat Gaussian.
4. **Session + provenance** — decrypt depth on DoF re-render; additive `dofTier`; report copy.
5. **Tests** — tier selection, fallback, mask+depth composite, pocket round-trip without device.

## 11. Device verification (when Carl asks to install)

1. Dual-wide / depth-capable rear camera: capture with DoF on — background falloff looks depth-graded, kept subject sharp.
2. Same photo: refine-focus brush add/remove a person — sharp set follows brush; strangers never go sharp.
3. Front camera / format without depth: DoF still applies via segmentation path; no crash; stamp has `dof` without `dofTier: depth` (or equivalent).
4. Mode B import: DoF uses segmentation only; no depth blob in pocket.
5. Kill app mid-burst with depth-capable capture: relaunch reconcile leaves no clear depth files; DoF still works from sealed blob or falls back cleanly.
6. Develop: provenance report shows depth-guided vs segmentation wording correctly; strangers remain anonymised under §7.12.
7. Discard / shred: `.depth.enc` gone with the item.
