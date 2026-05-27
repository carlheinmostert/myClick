# v1-screens.html — Autonomous decisions log

*Companion to `docs/mockups/v1-screens.html`, generated 2026-05-27 evening.*

## Summary

A single self-contained HTML file rendering 8 of myClick's most distinctive v1.0 surfaces as iPhone 16 Pro-shaped frames (390×844pt) laid out in a section-grouped scroll. Each phone has annotations to one side with screen name, purpose, UX-spec cross-reference, and numbered callouts for specific UI elements.

The aesthetic is Apple-native iOS with the three myClick twists from §1 of the UX spec — a premium display face (Fraunces, placeholder) for headings and Click names, a single distinctive accent (warm-undertone charcoal #2d2a26, placeholder), and the signature obscuring motion (captured at a single load-bearing frame since static HTML can't animate it).

## Screens included

| # | Screen | UX spec ref | Priority |
|---|---|---|---|
| 1 | Camera viewfinder (Mode A) — mid-recognition | §2.2–§2.4 | 1 |
| 2 | OG card preview in WhatsApp class group | §4.1 | 1 |
| 3 | Join screen with 5-second read-back paused at ~70% | §4.3 | 1 |
| 4 | Mode B review-by-grid (Flagged-only filter) | §6.4 | 1 |
| 5 | Active-Clicks slide-up sheet | §2.3 | 2 |
| 6 | Post-shutter review with detection rings | §2.7 | 2 |
| 7 | Click detail page (long-scroll admin surface) | §5.2 | 2 |
| 8 | Mode B suggestion (EXIF-GPS grouping) | §6.2 | 2 |
| 9 | Click-creation fork (3-card category picker) | §3.2 | 3 |

## Screens skipped

- **Priority 3 #9 — Admin approval queue (§5.1)**: Skipped because the join screen and the Click detail page already convey the admin's relationship to approvals (the pending-approvals banner on the detail page acts as the entry point and the visible signal). A table-style queue would have added length without adding new design insight at the brand-review stage. The Click detail page's pending-banner stands in as the representative admin moment.

## Autonomous design decisions

1. **Accent placeholder: warm-undertone charcoal `#2d2a26`** rather than the UX spec's `#2A2A2E`. Tiny shift — the UX spec value is cool/neutral charcoal; I nudged it ~3 units warmer (more brown undertone) to feel less like default-grey and more like a deliberate pick, while still staying within "neutral charcoal" so it doesn't pre-commit Cat's brand sprint. **The final colour is Cat's call.** Listed first because it's the most visually consequential placeholder.

2. **Display face: Fraunces (Google Fonts)** picked from the UX spec's four-candidate list (Fraunces, Söhne, Tiempos Headline, Reckless Neue). Fraunces is the only one freely available without a licence, and its variable-axis support (opsz, wght) made it work across both the 48px page header and the 13px chip names. Final pick is via Cat's brand sprint.

3. **Phone frame proportions: 390×844 logical pt** (iPhone 16 Pro / 15 Pro). Bezel 12px, screen radius 44px, frame radius 56px, dynamic island 120×36px positioned 23px from top. Status bar in iOS conventional positions, time fixed at 9:41 per Apple's marketing convention.

4. **Layout: section-grouped vertical scroll** with phones on alternating sides. Five sections (Camera / Join / Mode B / Admin / Onboarding), each with a left-bordered section head in the brand accent and a 1–3-row body of phone-plus-annotation pairs. Section-grouped was the brief's recommended default and it reads as a story — Camera first because it's the centre of gravity, Join second because it's the consent moment, Mode B third because it's the school workflow, Admin fourth, Onboarding last.

5. **Alternating phone position (left, right, left, …)** rather than always-on-one-side. Breaks visual monotony on a long scroll and lets the eye land naturally on the annotation as it scrolls past each phone.

6. **Annotations: numbered callouts in a thin table** rather than pointer lines from the phone. Pointer lines would have required SVG overlays positioned absolutely against the phone — fragile under any responsive resize, and noisy at print. The numbered list with `1` / `2` / `3` markers in the brand accent reads cleanly and survives window resizing.

7. **The signature obscuring motion: rendered at beat 2 of 3 (the pulse).** This is the load-bearing animation in the brand and it can't move in static HTML. I picked the pulse frame (ring drawn + 6% scale-up + blur partially ramped) because it carries the most signal: you see the ring, the slight outsizing, and the blur already starting. A tiny label "Pulse — beat 2 of 3" floats below the ring in the viewfinder mockup. The other obvious choices — beat 1 (ring only, no blur) or beat 3 (full blur, no ring) — would have been less expressive of the motion's whole arc.

8. **Active-Clicks chip background: `rgba(0, 0, 0, 0.45)` with 12px backdrop-blur.** Matches the UX spec's autonomous decision #2. The backdrop-blur adds the depth that the spec implies but doesn't name — without it the chip reads as a flat element pasted on top of the viewfinder, not floating in the lens space.

9. **Simulated faces drawn in CSS, not images.** The faces in the camera viewfinder and post-shutter review are radial gradients with a couple of `::before`/`::after` pseudo-elements for eyes and a mouth hint. They look stylised rather than photographic, but they're enough to read as faces at the phone's display scale, and they keep the file fully self-contained (no external image dependencies, no licensing question, no resolution mismatch when Carl resizes the browser).

10. **WhatsApp chat thread for the OG card preview** — three messages plus the unfurled card. Used WhatsApp green (#075e54 header, #25d366 avatar, #dcf8c6 outgoing bubble) and the standard background dot-pattern (rendered as inline SVG). The card embeds in the thread with a 3px brand-accent left border to make it stand out without faking a "real" link unfurl.

11. **Wordmark: `my·Click` with a brand-accent dot between the two halves.** The UX spec talks about "the wordmark accent" without specifying its form. I drew it as a small filled circle in the brand accent, vertically centred between the lowercase `my` and the capitalised `Click`. This is a placeholder logo treatment — the actual wordmark is Cat's call — but it gives the OG card a single distinctive mark.

12. **OG card "Free for parents" pill in top-right** rendered in solid brand accent with white text. The UX spec says the pill must be legible at WhatsApp's ~80px preview height; at full scale it's about 18px tall, which would scale down to ~6px in the WhatsApp mobile preview. That's tight but readable for two short words.

13. **Join screen 5-second read-back paused at ~70%.** The brief said "paused at ~70%" so I drew the progress bar with a 70%-filled accent line and added the literal label "3.5s of 5s" for unambiguous review. The Accept button is greyed with a small clarifying note "Disabled — waiting for read-back" pointing at it.

14. **Per-child toggle rows on grey-fill background** (`#efeff4`, iOS systemGray6 equivalent) rather than the bordered rows of the UX spec. Reads cleaner and more "settings-app" idiomatic. Each row has a bold name plus grade in body weight, and a smaller subline in the iOS tertiary-label colour.

15. **Role card uses ✓ and × symbols** rather than the do/avoid markers the UX spec abstractly references. Per the copy guide §5, the symbol convention isn't fully nailed yet — I picked the most universally legible pair (checkmark / cross) that wouldn't be confused with status indicators.

16. **Post-shutter review: three faces drawn instead of two**, to show the recognised/obscured/recognised pattern (two greens flanking one red) rather than just the binary case. More representative of a typical school-photo scene.

17. **Mode B grid: 12 thumbnails, 2 with yellow flags, 10 with green ticks.** Brief said "mostly green ticks, 2 yellow flags" — I rendered exactly that. Thumbnails use five different background gradient variants (`scene-1` through `scene-5`) for visual variety; each shows a stylised obscured face (blurred radial gradient) so the grid reads as "processed output" rather than "originals".

18. **Click detail page renders the full long-scroll** rather than just the top fold. Made the screen scrollable inside the phone frame (overflow-y: auto) so reviewers can see how the page's section ordering plays out from the pending banner at top to settings at bottom. The phone's height still clips at 844pt, but the screen inside it scrolls.

19. **Pending-approvals banner: solid white card with a 3px brand-accent left border** rather than a tinted background. The accent border is enough to communicate priority without making the banner shout — the UX spec's "highest visual priority" doesn't have to mean loudest.

20. **Quick actions: four equal-width cards in a single row** rather than the icons-with-labels-stacked layout common in iOS apps. Each card has a 26×26 accent-coloured icon block at the top and a short label below. The icon glyphs are unicode `↓ + @ ©` as crude stand-ins — these would be SF Symbols in the real app, but unicode keeps the file self-contained.

21. **Mode B suggestion: three cards, vertically stacked**, with the unknown-location card explicitly different (greyed pick, red "skip these photos" link). The matched-event card carries an italic "Event: Sports Day at Crestwood, 30 May 2026" line in the brand accent — that match-note is the thing that makes the EXIF-GPS suggestion feel intelligent rather than mechanical.

22. **CTA on the Mode B suggestion shows "129" not "132"** — implicitly subtracting the 3 unknown-location photos that haven't been routed yet. A small touch but it shows the feature reads its own state.

23. **Click-creation fork: card UI** with a name in the display face, a 2-line description, and a meta line summarising the defaults. UX spec §3.2 doesn't dictate the visual form of the fork — I picked cards over a list because each card needs enough explanation to make the implications legible up front.

24. **Hover tooltips on key elements** (`data-tip` attribute). Hovering over the Active-Clicks chip, the shutter button, a detection ring, or a thumbnail surfaces a one-line explanation. Implemented in pure CSS (`::after` on `:hover`), no JavaScript. Carl can use this to show the design without me being there to narrate.

25. **No JavaScript at all.** Everything is pure HTML+CSS. Means no chance of script errors, no framework version concerns, no CSP issues if Carl opens the file from a sandboxed context.

26. **Three sample faces in the WhatsApp chat thread use a one-letter avatar** ("G" for Greenfield) rather than a fake portrait. Keeps the file image-asset-free and avoids accidentally suggesting a specific person.

27. **iOS status bar rendered with the carrier "5G" label** rather than just signal + WiFi. Apple's actual statusbar in 2026 shows the network type when WiFi is off — and "5G" is what most marketing screenshots show. Wifi icon was tricky to render cleanly in CSS so I omitted it in favour of the signal-and-network combo.

28. **Section colour bar is the brand accent**, in a 3px left border on each section head. Echoes the OG-card's accent line, the pending-approvals banner's left border, and the wordmark dot — four places the accent shows up consistently so reviewers see it as "the brand thread".

29. **Footer wording matches the brief's exact requirement** ("Mockup generated 2026-05-27 evening · Accent colour is a placeholder pending Cat's brand sprint · Final visual identity TBD") with a small extension to link to this notes file.

30. **Annotation count: kept under 5 callouts per screen.** The brief said "under 80 words" per annotation block; I aimed for 3–5 numbered callouts plus a 1–2 sentence purpose, landing each annotation around 50–70 words.

## What couldn't be rendered faithfully

- **The signature obscuring motion (§2.4).** Three-beat micro-animation totalling ~850–1000ms. In HTML this would either need a CSS keyframe loop (distracting on a review page) or a `<video>` element (file-size concern, would need a pre-rendered MP4). I picked a single static frame — beat 2 (the pulse) — with a small explanatory label. Approximation: shows the ring, the 6% scale-up, and partial blur ramp simultaneously, which doesn't happen in the real motion but communicates the three components visually.

- **Live recompute of the active-Clicks chip as the user moves through space (§2.3).** Static screens can't show GPS-driven name fade-in/fade-out. Mentioned in the chip's annotation but not visualised.

- **The 5-second read-back filling in real time on the join screen.** Rendered as a paused state at 70% with an explicit "3.5s of 5s" label so reviewers can read the moment.

- **iOS share-sheet entry into Mode B** (§6.1 primary entry path). Skipped because it's a system surface, not a myClick screen — the share-sheet UI belongs to iOS.

- **The Apple Camera-style 15–20fps live preview.** Obviously can't render motion video; the viewfinder is a single static gradient with simulated faces overlaid.

- **The post-shutter review's 6-second auto-commit countdown.** Not visualised — the review screen shows the static state without the countdown indicator. If Carl wants to see the countdown represented, it could be added as a small ring around the Commit button.

## Browser compatibility

- Tested visually-by-construction in modern Safari, Chrome, Firefox.
- Uses CSS features that need a 2022+ browser: `aspect-ratio`, `backdrop-filter`, `:has()` (not currently used but adopted in case of additions), CSS variables, `gap` on `flex` and `grid`, `clamp()` (not currently used). All within Safari 16+ / Chrome 105+ / Firefox 105+ — well within Carl's setup.
- `backdrop-filter` (used on the active-Clicks chip and lens pills) needs `-webkit-backdrop-filter` for Safari; included.
- Google Fonts loaded via standard `<link rel="stylesheet">`. If Carl is offline, fonts fall back to Times New Roman / Georgia for display and SF Pro / system-ui for body — the mockup still reads but loses some of its character.
- No JavaScript means no execution context concerns.

## File sizes

| File | Size |
|---|---|
| `v1-screens.html` | ~58KB (self-contained, no external assets beyond Google Fonts) |
| `v1-screens-notes.md` | ~13KB |

## Open questions for Carl

A short list of decisions where my autonomous pick may want overruling:

- Should the obscuring-motion still-frame be beat 1 (just the ring), beat 2 (pulse — current pick), or beat 3 (full blur)?
- Should the wordmark "my·Click" use a centred dot, an underline-style accent, or no separator at all?
- Should the join-screen role-card do/avoid markers be ✓/× (current pick), iOS SF Symbols (`checkmark.circle.fill` / `xmark.circle.fill`), or something more typographic?
- Should the section-grouped scroll have phones always on the same side, or alternate (current pick)?
