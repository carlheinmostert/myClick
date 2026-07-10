# Help whiteboard diagram — style lock

## Table of contents

1. [Status](#status)
2. [Intent](#intent)
3. [Tokens](#tokens)
4. [Typography](#typography)
5. [Stroke vocabulary](#stroke-vocabulary)
6. [Composition rules](#composition-rules)
7. [Media split](#media-split)
8. [Accessibility](#accessibility)
9. [Iteration protocol](#iteration-protocol)
10. [Canonical mockup](#canonical-mockup)

## Status

**Locked for now** (2026-07-09, workline AB) — iterate via the `help-whiteboard-diagram` skill; do not invent a parallel look.

## Intent

Diagrams teach **relationships and flows** in a lo-fi **hand-drawn whiteboard** voice. They support the product guide’s teaching theme. They are not marketing illustration and not a substitute for device screenshots.

## Tokens

Use variables — never scatter one-off hex in path styles.

| Token | Role | Current value | Notes |
| --- | --- | --- | --- |
| `--board` | Board surface | `#f7f4ec` | Warm paper/whiteboard |
| `--board-edge` | Frame edge | `#e4dfd2` | |
| `--ink` | Primary marker | `#2a2a28` | |
| `--ink-soft` | Secondary labels | `#5a5850` | |
| `--marker` | Accent marker | `#2f6f6a` | **Temporary** — replace when brand lands; not coral |
| `--marker-warm` | Contrast marker | `#b45a2a` | Use sparingly (e.g. “stranger / obscured”) |
| `--eraser` | Inner board fill | `#ffffff` | |
| `--page` | Page behind board | `#ece8df` | Preview chrome only |
| `--rule` | Faint grid | `#d4cfc3` | Optional; keep subtle |

**Forbidden:** coral / `#FF6B35` (homefit), purple glow stacks, pure black heavy UI chrome.

## Typography

| Use | Face | Notes |
| --- | --- | --- |
| Diagram labels | **Caveat** (or equivalent handwritten) | Weight 500–700; keep legible |
| Surrounding Help chrome / body | Product / web UI fonts (e.g. Source Sans 3) | Not handwritten |

Do not mix five script fonts. One handwritten face for labels.

## Stroke vocabulary

See [kit.svg](kit.svg) for copy-paste primitives.

- Stroke width ~2.2–2.8 viewBox units on a ~640-wide canvas
- `stroke-linecap: round`; `stroke-linejoin: round`
- Paths slightly **wobbly** (hand-drawn), not perfect `rect`/`circle` unless tiny icons
- Accent strokes use `--marker`; warnings / “out of set” may use `--marker-warm`
- Soft fills: accent at ~8% opacity max

## Composition rules

1. **One teaching point** per diagram
2. **Max ~5–7 labels**
3. No decorative doodles, emoji, stickers, or badges on the art
4. No fake iPhone / iPad bezels, no fake shutter, no fake tab bars
5. Prefer landscape viewBox ~640×280–320 for article width
6. Leave margin — labels must not clip

## Media split

| Need | Medium |
| --- | --- |
| How pieces relate (Click, premises, stream path) | **Whiteboard SVG** (this style) |
| Which control to tap on a real build | **Screenshot** (sparingly) with `screen:`, `capture-build:`, rot metadata in the help pack |

## Accessibility

Every diagram SVG must include a meaningful accessible name (`aria-label` or `<title>`) that states the teaching point in plain English. The Assistant later may only see that text + surrounding atom prose.

## Iteration protocol

1. Change **STYLE.md + lock mockup** when the *method* changes
2. Redraw affected SVGs with the `help-whiteboard-diagram` skill
3. Brand pass = token update first; redraw shapes only if wrong
4. Keep skill, STYLE.md, and mockup in agreement — never three sources of truth

## Canonical mockup

`docs/mockups/help-whiteboard-diagram-style.html`

Serve from `docs/mockups/` (e.g. `python3 -m http.server 8765`) and open `http://127.0.0.1:8765/help-whiteboard-diagram-style.html` in Cursor’s browser.
