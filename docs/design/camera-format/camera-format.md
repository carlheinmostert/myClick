# Camera Format — aspect ratio & quality

## Table of contents

- [Status](#status)
- [Problem](#problem)
- [Decisions (locked 2026-07-23)](#decisions-locked-2026-07-23)
- [Product model](#product-model)
- [UI](#ui)
- [Persistence](#persistence)
- [Capture pipeline implications](#capture-pipeline-implications)
- [Live Photo](#live-photo)
- [Out of scope (v1 of this feature)](#out-of-scope-v1-of-this-feature)
- [Acceptance checks](#acceptance-checks)
- [Artifacts](#artifacts)
- [Floating toolbar model updates](#floating-toolbar-model-updates)
- [Implementation notes for agents](#implementation-notes-for-agents)

## Status

**Locked for implementation** on workline **AR** (`feat/camera-aspect-ratio-and-quality`), targeting `integ/light-table-wave-july`.

Workshop date: 2026-07-23. Implement against this doc + the interactive mockup.

## Problem

Apple’s Camera app splits controls oddly: aspect ratio on stills, resolution × frame rate on video, almost nothing unified for Live Photos. myClick wants one **Format** control that covers framing and fidelity across Photo, Video, and Live Photo — without lying about what Live Photo motion quality can do.

## Decisions (locked 2026-07-23)

| # | Topic | Decision |
| --- | --- | --- |
| 1 | Aspect set | **4:3 · 16:9 · 1:1** only |
| 2 | Non-native aspect | **Viewfinder full width; letterbox only** (portrait: edge-to-edge horizontally, dim top/bottom; landscape symmetry: full height, mask sides). **Saved file is a tight crop** — no burned-in black bars |
| 3 | Live movie quality | **Hidden** — fixed under the hood; no user fps/resolution dial for the paired movie |
| 4 | Photo quality | Two steps: **Standard / High**. Bracket copy **B**: estimated HEIF size in MB, e.g. `Standard (~2.1 MB)` / `High (~3.8 MB)` (tilde OK — from max still pixels × quality bpp heuristic) |
| 5 | Video quality | Presets: **Good (1080p30)** · **Better (1080p60)** · **Best (4K30)** |
| 6 | Defaults | Photo quality **Standard**; Video quality **Good**; Photo/Live aspect **4:3**; Video aspect **16:9** |
| 7 | Persistence | Aspect and quality are **per-mode**, survive app relaunch |
| 8 | Live Photo aspect / still quality | Follow **Photo**’s aspect and still-quality settings (one framing for still + movie) |
| 9 | Chrome placement | Floating toolbar **L1** chip → sheet with Aspect + Quality rows (**placement C**) |
| 10 | L1 chrome | **Icon-only** — SF Symbol `slider.horizontal.3` |
| 11 | Sheet title | **Format** |
| 12 | Sheet layout | **Clouds** — wrapping pill chips for Aspect and for Quality (mockup variant B) |
| 13 | While recording | **No changes** — Format interactions locked until stop |

## Product model

Two layers, one entry point:

```
Format (L1)
├─ Aspect     → geometry (shared concept; per-mode memory)
└─ Quality    → fidelity (mode-shaped contents; per-mode memory)
```

| Mode | Aspect memory key | Quality contents |
| --- | --- | --- |
| Photo | `photo` | Standard / High (+ MB brackets rule B) |
| Live Photo | uses `photo` | Still: same as Photo. Movie: not shown |
| Video | `video` | Good / Better / Best |

## UI

### L1 chip

- Surface: Viewfinder floating toolbar
- Chrome: icon-only circle (same as other L1 tools)
- Icon: `slider.horizontal.3` (export PNG into `docs/engineering/floating-toolbar-icons/` as `slider_horizontal_3.png` when wiring the model)
- Accessibility label: **Format**
- Open state: inverted chip (white fill), sheet expanded above the pill
- Disabled / non-interactive while Video is recording (may still open to show lock affordance, but values must not change)

### Format sheet

- Title: **Format**
- Subtitle / hint: current mode name; when locked, e.g. `Video · locked`
- Row **Aspect**: cloud of three chips — `4:3` · `16:9` · `1:1`
- Row **Quality**: cloud of mode-shaped chips — labels include brackets, e.g. `Good (1080p30)`
- Selecting a chip applies immediately and persists; sheet may stay open until dismissed
- Visual language: match floating-toolbar glass (dark pill, white selected chips) — see mockup

### Viewfinder masks

- Preview chrome is always **full viewfinder width** in portrait (aspect adjusts height — letterbox top/bottom only; never pillarbox the live preview). Landscape by symmetry: full height, mask left/right.
- Outside the active aspect: dimmed mask. Live image is scaled so the export crop fills that active frame.
- Thin frame optional on the active rectangle (mockup has a light border)
- Masks are preview-only; they must not be baked into the exported still/movie

### Capture mode relationship

- **Capture mode** (`#67`) stays its own L1 control
- Format does not change Photo / Video / Live
- Switching Capture mode swaps which persisted Format values are active and which Quality chips appear

## Persistence

Store on-device (UserDefaults or existing settings store — prefer the same pattern as “Show zoom pill” / viewfinder prefs):

| Key (logical) | Values | Default |
| --- | --- | --- |
| `format.aspect.photo` | `4:3` \| `16:9` \| `1:1` | `4:3` |
| `format.aspect.video` | same | `16:9` |
| `format.quality.photo` | `standard` \| `high` | `standard` |
| `format.quality.video` | `good` \| `better` \| `best` | `good` |

Live Photo reads/writes the **photo** keys only.

Cold start before any user change: defaults above. After a change: last value wins across launches.

## Capture pipeline implications

### Aspect (crop)

- Apply the active aspect as a **center crop** (or upright-aware crop consistent with ADR-0002 orientation) on:
  - Mode A still buffer before obscure/save
  - Video sample buffers / final movie dimensions
  - Live Photo: **same crop** on still and paired movie so the pair stays aligned
- Preview masks must match the crop that will be applied at shutter/stop
- Recognition / face boxes: run in the space that matches what the user sees in the active frame (or transform boxes if detection runs on full sensor — fail-closed; do not leave markers in the masked region as if they were in-frame)

### Photo quality

| Option | Intent |
| --- | --- |
| Standard | Smaller files / faster path — prefer speed prioritization / higher compression where the stack allows |
| High | Full detail — max available still resolution / quality prioritization |

Bracket strings:

- Always show estimated resultant size: `Standard (~N.N MB)` / `High (~M.M MB)`
- Estimate from max still pixel count × HEIF heuristic bpp (Standard lower than High — they often share dimensions but differ in `photoQualityPrioritization`)
- When dimensions are unknown, fall back to a ~12 MP default estimate (not “smaller files” / “full detail”)

### Video quality

| Preset | Resolution | Frame rate |
| --- | --- | --- |
| Good | 1080p | 30 |
| Better | 1080p | 60 |
| Best | 4K | 30 |

If a device cannot deliver a preset (e.g. no 1080p60 on that camera), fail loud in UI (disable that chip or show unavailable) — **no silent downgrade** to a different labeled preset.

### Recording lock

While `CaptureMode.video` is recording: ignore Format changes; do not reconfigure session mid-clip.

## Live Photo

- Aspect + still quality = Photo settings
- Paired movie quality/fps/resolution: **not user-facing**; pick a fixed pipeline default that keeps still/movie framing identical and stays within existing Live Photo pocket/render contracts
- Do not expose 4K60 (or any) Live movie picker in this feature

## Out of scope (v1 of this feature)

- 9:16 / cinematic aspects
- Cinema preset (4K24) and 4K60
- Burned-in letterbox in saved files
- Custom resolution × fps matrix
- Front/back independent Format memories (one memory per capture mode is enough)
- Changing Format mid-recording
- Surfacing Live movie temporal quality

## Acceptance checks

1. Viewfinder L1 shows Format as **sliders** icon (not the word “Format”).
2. Opening Format shows Aspect cloud + Quality cloud; sheet title Format.
3. Photo: aspect default 4:3, quality default Standard; both persist across kill/relaunch.
4. Video: aspect default 16:9, quality default Good; both persist; Quality shows Good/Better/Best with tech in brackets.
5. Switching Photo → Video restores each mode’s last Format values (not a single global aspect).
6. Live Photo uses Photo aspect + Photo still quality; no movie-quality row.
7. Viewfinder masks match selected aspect; saved still/video is cropped (no black bars in Photos).
8. During video recording, Format cannot change session geometry or quality.
9. Device that cannot do Better (1080p60) does not silently ship 1080p30 labeled as Better.

## Artifacts

| File | Role |
| --- | --- |
| This doc | Locked decisions + build spec |
| [`docs/mockups/camera-format-sheet-prototype.html`](../../mockups/camera-format-sheet-prototype.html) | Interactive mock — L1 icon, sheet variant B (Clouds), masks, recording lock |
| Workline | `AR-feat/camera-aspect-ratio-and-quality` |
| Feature branch | `feat/camera-aspect-ratio-and-quality` (base/merge: `integ/light-table-wave-july`) |

## Floating toolbar model updates

Update `docs/engineering/floating-toolbar-model.json` (and rebuild viewer artifacts if required by that workflow):

- New L1 under `pill.surface.viewfinder.l1`: **Format** (assign next free `#N`)
- Icon: `sfSymbol` `slider.horizontal.3`
- Presentation: L1 `iconOnly`; L2/sheet content is the Format clouds (document as custom sheet / in-pill expand consistent with Capture mode grow-a-row grammar — prefer growing a Format row/sheet from the pill, not a system sheet that fights the toolbar)
- Composition: include Format on viewfinder default and video compositions (alongside Misc + Capture mode; Mic promotion unchanged)
- Note recording lock in `notes`

## Implementation notes for agents

- **Workspace:** `/Users/chm/dev/myclick-camera-aspect-ratio-and-quality` on `feat/camera-aspect-ratio-and-quality`.
- Generate Xcode project already present; re-run `xcodegen generate` in `ios/` if project.yml gains files.
- Prefer extending existing Viewfinder + `FloatingToolPill` + `CameraSession` paths over parallel chrome.
- Settings persistence: mirror existing viewfinder preference patterns (search for Show zoom pill / `UserDefaults` viewfinder keys).
- Tests: unit-test crop math, preset mapping, persistence defaults, recording lock; UI tests only if the suite already covers pill L1 similarly.
- Do not install to device without Carl’s explicit ask.
- Confidence bar: do not ship speculative AV session reconfiguration — read current photo/video/Live capture paths before changing outputs.
- Mockup path for visual reference: `docs/mockups/camera-format-sheet-prototype.html` (`?variant=b&icon=slider`).
