# Stream video cap — countdown, distribution-only limit, publish-trim gate

## Table of contents

1. [Status](#status)
2. [Problem](#problem)
3. [Core model — the cap is a distribution rule, not a capture rule](#core-model)
4. [Recording HUD](#recording-hud)
5. [Develop to My Photos](#develop-to-my-photos)
6. [Publish gate](#publish-gate)
7. [One cap constant](#one-cap-constant)
8. [Future — the bolt-on and pick-your-10s](#future)
9. [Non-goals](#non-goals)
10. [Testing](#testing)

## Status

Spec approved by Carl 2026-07-12. **Implement AFTER the Stream continuous-grid batch (build 1645).** Likely picked up via a session handover — this doc is the durable record.

## Problem

Publishing a 10.4s video to a Click failed with `streamVideoPublicationBlocked` surfaced as a dishonest "the upload didn't finish… Retry" sheet — a hard §11.2.1 cap (10s / 1080p / 16MB / avc1|hvc1) dressed up as a transient network error, with a Retry that can never succeed. Two wrongs: the user isn't warned while filming, and the failure lies about why.

## Core model

The §11.2.1 caps (10s, 1080p, 16MB) are a **distribution** rule — they bite ONLY on the Stream publish path (the clip goes E2EE over the wire to other people). They do **not** cap capture or the user's own copy. Recording is never cut; the limit is communicated at the door (publish), with a graceful choice.

## Recording HUD

While recording video in the viewfinder, show BOTH limits, clearly:
- **Countdown timer:** counts `0:10 → 0:00`, then continues into **negative red** (`-0:03`, `-0:12`…). The clip is never auto-stopped — a parent can film as long as they like; the red only signals "past here it won't distribute in full."
- **Resolution badge:** a clear `1080p` label beside the countdown.
Both labels are the natural place the future bolt-on shows its lift (longer countdown, higher-res badge).

## Develop to My Photos

The user's own copy (Apple Photos, Mode A develop) is **always the full clip** — full length, obscured, at the capture resolution (≤1080p free tier). No length cap, because nothing leaves the device. Their memory is never truncated.

Capture is **pinned to ≤1080p** on the free tier, at a bitrate where a 10s slice stays under the 16MB wire cap — so the published/trimmed copy fits, and the free tier is honestly "1080p".

## Publish gate

On the Stream publish path, if the clip exceeds 10s, present an honest gate BEFORE publishing (never the old fake-Retry):
- Copy is reassuring, not a scold, e.g. *"Your full video is saved to your Photos. Streams include the first 10 seconds — publish that, or unlock full-length sharing."*
- Options: **Publish the first 10 seconds** (trim to first 10s, then publish — the trimmed 10s@≤1080p is within all caps) · **Upgrade** (stub hook for the bolt-on) · back out.
- The dishonest `streamVideoPublicationBlocked` → "upload didn't finish / Retry" copy is removed; the honest reason only ever appears as a genuine rare fallback.

## One cap constant

The 10s duration cap (and the ≤1080p / 16MB caps) live as ONE named source of truth read by (a) the recording countdown, (b) the publish gate/trim, and (c) the publish validator. This makes the bolt-on a single clean change and, later, a per-account override.

## Future

- **Bolt-on subscription:** lifts resolution AND distribution length together — one upgrade, both benefits. The HUD's two labels are where it shows.
- **Pick-your-10s (not MVP):** let the user scrub which 10s window to publish instead of always the first 10s. First-10s is the MVP.

## Non-goals

- No change to the Mode A obscuring/provenance guarantees. No change to the §11.2.1 protocol caps' VALUES now (10s stays). Raising them is the future bolt-on / a protocol-spec change at that time.

## Testing

- Recording HUD: countdown reaches 0 and goes negative-red; `1080p` badge shows; recording is NOT auto-stopped.
- Develop: a >10s recording saves the FULL clip to Apple Photos, obscured, ≤1080p.
- Publish: a >10s clip hits the honest gate (not the fake Retry); "publish first 10s" trims + publishes a compliant clip; a ≤10s clip publishes normally.
- Cap constant: countdown, gate, and validator all read the same value (change it once, all three move).
