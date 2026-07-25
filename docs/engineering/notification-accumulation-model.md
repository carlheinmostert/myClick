# Notification accumulation model

Interactive specification of every **logical UI target** where notifications can accumulate in myClick — not a pixel inventory of every control.

## Artifacts

| File | Role |
|---|---|
| [`notification-accumulation-model.json`](./notification-accumulation-model.json) | **Source of truth** — hierarchical tree, notification kinds, push routing, drill-down examples |
| [`notification-accumulation-viewer.html`](./notification-accumulation-viewer.html) | Interactive expandable tree (open in Cursor / browser) |

Open the viewer from the same folder so it can `fetch` the JSON sibling.

## How to talk about targets

Cite a node by its stable **dot-path id**:

```text
camera.myClicks.click.members
lightTable.filmStrip.negative
camera.handle.stream
```

Example: *“Pending admits should resolve at `camera.myClicks.click.members.pending` and roll up (sum) through Members → Click row → My Clicks button → app icon.”*

## Technical model

```text
App (icon badge)
└── Ring shell (#2)
    ├── Stream (#3)              ← unseen inbound (dots on photos)
    ├── Camera (#11, home)       ← peanuts
    ├── Light Table (#38)        ← review count + publish failures
    └── Floating Tool Pill (#50) ← ONE shared pill at ring level (not under any surface)
        ├── My Clicks button (#14) → hub (#15) → Click rows…
        └── Unseen filter (#51)    ← Stream-context count / filter
```

### Node fields (JSON)

| Field | Meaning |
|---|---|
| `id` | Stable cite key |
| `role` | `root` · `surface` · `overlay` · `handle` · `card` · `row` · `band` · `leaf` |
| `rollup` | `sum` · `any` · `passthrough` · `none` — how child attention climbs |
| `accepts` | List of `{kind, visual}` — kind family + how it is drawn **at this node** |
| `status` | `implemented` · `partial` · `planned` |
| `children` | Nested targets (cards / panels only — not every label) |

### Accumulation kinds vs delivery channels

**Accumulation kinds** sit on tree nodes and can roll up:

| Kind | Colour language | Meaning |
|---|---|---|
| `action` | Filled red capsule | An action you still owe (admits + approvals) |
| `action.stale` | Hollow red | Last-known action count (offline) |
| `review` | Count circle | Undecided Light Table captures |
| `unseen` | White dot / count circle | Inbound with no attention yet — clears when ViewTime > 0, or when hidden, or when loved. Visual depends on node. |
| `publish.fail` | Alert red | Publish to a Click failed |

**Delivery channels** are *not* badge kinds. They interrupt the user and route into a node (`pushRouting`):

| Channel | Meaning |
|---|---|
| `push` | OS notification while the app is closed |
| `toast` | Short in-app companion when a push-class event fires in foreground |

A push may land on a node that already has an accumulation kind (e.g. batch complete → `review`), or be informational only (no badge rollup — just navigation).

### Rollup rules

- **sum** — child counts add into this badge (Click row, My Clicks button, app icon).
- **any** — presence marks the parent (Stream feed → peanut).
- **passthrough** — peanut shows a destination count owned elsewhere.
- **none** — not an accumulator (grouping headers). The shared Floating Tool Pill (#50) uses **passthrough** for surface-aware counts it hosts.

## Editing the model

1. Edit `notification-accumulation-model.json` (add/move nodes, change `accepts` / `rollup`).
2. Reload the HTML viewer — no build step.
3. Keep ids stable once cited in tickets or agent instructions; rename labels freely.

## Related

- `ActionableCountsModel` / `CountBadge` — social action family
- `RingNavShell` peanuts — cross-surface passthrough counts
- `docs/v1-ux-spec.md` §7 — push triggers (mirrored in `pushRouting`)
