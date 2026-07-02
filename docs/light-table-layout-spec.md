# Light Table layout spec

> The locked layout ratios for the Light Table — myClick's post-capture review and publish surface. Every band is a share of screen height, so the layout scales across devices. Locked 2026-07-01 from the build-1102 device-feedback session with Carl. Supersedes the earlier "raise stripLiftForStreams" approach (F5), which lifted the film strip but left a dead gap below it.

## Table of contents

1. [Summary](#summary)
2. [The five vertical bands](#the-five-vertical-bands)
3. [The B1 = b1 principle](#the-b1--b1-principle)
4. [Inside the Streams UI](#inside-the-streams-ui)
5. [Behavioural rules](#behavioural-rules)
6. [Diagram](#diagram)
7. [Open dials](#open-dials)
8. [Provenance](#provenance)

## Summary

The Light Table divides the screen into five vertical bands, top to bottom: No Man's Land, a gap (B1), the film strip, an equal gap (b1), and the Streams UI. The governing rule is that the gap above the film strip equals the gap below it (B1 = b1). On build 1102 the gap below the strip was far larger than the gap above it, and that asymmetry was the dead gap Carl flagged. Making the two gaps equal pulls the Streams UI up to meet the strip and closes the void.

## The five vertical bands

| Band | From to | Share of screen height |
|---|---|---|
| No Man's Land | top of screen to just below the Dynamic Island | 7% |
| B1 | the laser table to the top of the film strip | 2% |
| Film strip | the film strip itself (height preserved) | 51% |
| b1 | the bottom of the film strip to the Streams UI (equal to B1) | 2% |
| Streams UI | the rest | 38% |

The laser table sits just below the Dynamic Island (not underneath it). The film strip keeps its current height.

## The B1 = b1 principle

B1 (the gap above the strip) and b1 (the gap below it) must be equal. On build 1102, B1 was about 2% while b1 was about 19% that asymmetry was the dead gap. Setting b1 equal to B1 pulls the top of the Streams UI up from about 79% to about 62% of the screen, growing the Streams UI from about 21% to 38% and absorbing the empty space. The film strip stays exactly where it is; only the Streams UI moves up to meet it.

## Inside the Streams UI

The Streams UI (38% of the screen) is a header plus two equal halves:

| Region | Share of the Streams UI | Approx. share of screen |
|---|---|---|
| Header (the status text, pinned to the top of the pad) | 16% | ~6% |
| Streams animation | 50% of the space below the header | ~16% |
| Click polls | 50% of the space below the header | ~16% |

The status text ("STREAMS  toggle to arm  pin to hold  flick photo down to publish") is pinned to the top of the pad. Below it, the remaining space is split 50/50 between the streams animation (the matrix-waterfall, always present even when idle) and the click polls (the pinned Click destination toggles).

### Click-polls grid (LT-2b)

The click-polls grid wraps **row-major**: chips fill left-to-right across the row, then wrap onto a new row when the next chip would not fit. Two-to-three chips fit a single row on a normal phone width; further destinations wrap to additional rows that **scroll vertically** within the click-polls half. The band-height contract is preserved — the Streams UI stays 38% of the screen and the click-polls half stays 50% of the space below the header; only the grid's row count grows, and the overflow scrolls inside the fixed half. This replaces the earlier column-major packing (up to three rows per column, horizontal scroll for additional columns).

## Behavioural rules

- The laser table sits below the Dynamic Island, not under it.
- The status text is pinned to the top of the Streams pad.
- The streams animation is always present, even when idle.
- The click-polls grid wraps row-major and scrolls vertically within its half; it never scrolls horizontally.
- The tool pill is excluded from the layout math it floats wherever the user pulls it, so it is not part of any band.
- No colour-coding; the app UI stays monochrome with a single accent. The colours in the diagram below are annotation only.

## Diagram

See the companion visual: [Light Table layout spec  diagram](mockups/light-table-layout-spec.html). (In the Document Library, open it directly at [#docs-mockups-light-table-layout-spec-html](#docs-mockups-light-table-layout-spec-html).)

## Open dials

- The header (16% of the Streams UI) could slim to about 12% to give the two halves more room.
- B1 and b1 (2% each) could grow (say 4 to 5% each) for more breathing room around the film strip, at the cost of the Streams UI or film strip height.
- The adaptive minimum chip width for the row-major grid is a first-cut constant; Carl tunes it on real glass.

## Provenance

Locked 2026-07-01 from the build-1102 device-feedback session with Carl. Implemented on the branch `feat/light-table-layout-ratios` (off `integ/feedback-build-2`). This spec supersedes the F5 "raise stripLiftForStreams" approach for the Light Table vertical layout. The LT-2b click-polls grid direction (row-major wrap, vertical scroll) was locked 2026-07-01 on the same branch, replacing the earlier column-major packing.
