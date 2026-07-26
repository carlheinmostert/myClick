# Light Table layout spec

> The locked layout ratios for the Light Table — myClick's post-capture review and publish surface. Every band is a share of screen height, so the layout scales across devices. Locked 2026-07-01 from the build-1102 device-feedback session with Carl. Revised 2026-07-12 (the balance-around-laser revision, from the build-1650 device-feedback session): B1 grows from 2% to 7% so the laser table is centred between the Dynamic Island and the film strip, and the Streams UI drops from 38% to 33% to make room — this supersedes the 2026-07-01 B1 = b1 lock for the vertical rhythm. Also supersedes the earlier "raise stripLiftForStreams" approach (F5), which lifted the film strip but left a dead gap below it.

## Table of contents

1. [Summary](#summary)
2. [The five vertical bands](#the-five-vertical-bands)
3. [The Laser-balance principle](#the-laser-balance-principle)
4. [Inside the Streams UI](#inside-the-streams-ui)
5. [Behavioural rules](#behavioural-rules)
6. [Diagram](#diagram)
7. [Open dials](#open-dials)
8. [Provenance](#provenance)

## Summary

The Light Table divides the screen into five vertical bands, top to bottom: No Man's Land, a gap (B1), the film strip, a tight gap (b1), and the Streams UI. The governing rule (revised 2026-07-12) balances the laser table: it sits at the bottom of No Man's Land, so it already has 7% of air above it, and B1 grows to 7% so it has equal air below it — the laser is centred between the Dynamic Island and the film strip. The roughly 5% that B1 gains comes out of the Streams UI (38% to 33%), not the film strip; the strip keeps its full height and simply slides down. This supersedes the 2026-07-01 B1 = b1 lock, which centred the film strip between its two gaps rather than the laser.

## The five vertical bands

| Band | From to | Share of screen height |
|---|---|---|
| No Man's Land | top of screen to just below the Dynamic Island | 7% |
| B1 | the laser table to the top of the film strip | 7% |
| Film strip | the film strip itself (height preserved) | 51% |
| b1 | the bottom of the film strip to the Streams UI | 2% |
| Streams UI | the rest | 33% |

The laser table sits just below the Dynamic Island (not underneath it), now with equal air above and below it. The film strip keeps its current height and slides down to sit below the enlarged B1 gap.

## The Laser-balance principle

The laser table sits at the bottom of No Man's Land, so it already carries 7% of air above it, between it and the Dynamic Island. The governing rule is that B1 — the gap below the laser — equals that air: B1 = No Man's Land = 7%. With equal air on both sides, the laser is centred between the Dynamic Island and the film strip. (b1, the tight gap below the film strip, stays at 2% and is deliberately not part of this balance.)

This supersedes the 2026-07-01 B1 = b1 lock. That rule centred the *film strip* between its two gaps (B1 = b1 = 2%); the new rule centres the *laser* (B1 = No Man's Land = 7%, b1 unchanged at 2%). The roughly 5% that B1 grows by is taken from the Streams UI (38% to 33%), not from the film strip. The film strip earns its height: a portrait photo fills it edge to edge, and a landscape photo letterboxes — but that letterboxing is the photo's own aspect ratio, not a wasted band, so the strip keeps its full 51% and simply slides down below the enlarged B1 gap. (Device-feedback observation, Carl, from the portrait and landscape Light Table screenshots, 2026-07-12.)

## Inside the Streams UI

The Streams UI (33% of the screen) is a header plus two equal halves. The internal 16 / 50 / 50 split is unchanged; only the base it is measured against dropped from 38% to 33%:

| Region | Share of the Streams UI | Approx. share of screen |
|---|---|---|
| Header (the status text, pinned to the top of the pad) | 16% | ~5% |
| Streams animation | 50% of the space below the header | ~14% |
| Click polls | 50% of the space below the header | ~14% |

The status text ("STREAMS  Live Clicks rise · flick photo down to publish") is anchored to the top of the pad. Below it, the remaining space is split 50/50 between the streams animation (the matrix-waterfall, always present even when idle) and the click polls (the Click destination chips).

> **Corrected 2026-07-26.** This line previously quoted a caption reading "toggle to arm · pin to hold · flick photo down to publish". There is no pin affordance and no pin state on the publish surface — the manual pin was retired, Live (arm) is the sole promotion signal, and chip order is derived rather than held. See [ADR-0028 §8](adr/0028-light-table-publish-consolidated-streaming-line.md#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal). Other uses of "pinned" in this spec are geometry (an element anchored to an edge), not the retired control.

## Behavioural rules

- The laser table sits below the Dynamic Island, not under it, and is centred in its air — the gap above it (No Man's Land) equals the gap below it (B1).
- The status text is pinned to the top of the Streams pad.
- The streams animation is always present, even when idle.
- The tool pill is excluded from the layout math it floats wherever the user pulls it, so it is not part of any band.
- No colour-coding; the app UI stays monochrome with a single accent. The colours in the diagram below are annotation only.

## Diagram

See the companion visual: [Light Table layout spec  diagram](mockups/light-table-layout-spec.html). (In the Document Library, open it directly at [#docs-mockups-light-table-layout-spec-html](#docs-mockups-light-table-layout-spec-html).)

## Open dials

- The header (16% of the Streams UI) could slim to about 12% to give the two halves more room.
- b1 (2%, the tight gap below the film strip) could grow for more breathing room, at the cost of the Streams UI or film strip height. B1 is now pinned to No Man's Land (7%) by the laser-balance rule, so it moves only if No Man's Land does.

## Provenance

Locked 2026-07-01 from the build-1102 device-feedback session with Carl. Implemented on the branch `feat/light-table-layout-ratios` (off `integ/feedback-build-2`). This spec supersedes the F5 "raise stripLiftForStreams" approach for the Light Table vertical layout.

Revised 2026-07-12 — the balance-around-laser revision, from the build-1650 device-feedback session with Carl. B1 grows from 2% to 7% so the laser table is centred between the Dynamic Island and the film strip; the roughly 5% comes out of the Streams UI (38% to 33%), not the film strip, which earns its height. This supersedes the 2026-07-01 B1 = b1 lock for the vertical rhythm.
