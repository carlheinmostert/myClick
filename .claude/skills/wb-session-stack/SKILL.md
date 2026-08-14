---
name: wb-session-stack
description: Waveboard session stack — hold this session's ideas without executing them, and gate EVERY build behind a 95%-confidence analysis. MUST be invoked BEFORE starting any build — "build it", "go", "ship it", "implement", "fix", "make it", "do it", "start on", or any request to change code — whether or not a stack is involved, and INCLUDING when Carl directly tells you to build something, because a build instruction starts the gate rather than clearing it. Below 95% certainty of how to address the item, this skill is what stops the build and grills him instead. Also use when Carl says "stack this", "add to the stack", "park it on the stack", "show the stack", "graduate that", "wave board stack", or wants to collect items in stack mode without building anything yet.
argument-hint: "[what to stack, or 'show' / 'go <id>']"
---

# wb-session-stack

Keep this session's running **stack** — a held list of ideas and to-dos that are
captured but **not executed**. The helper stores the stack locally (no git
write); this skill keeps the feel conversational.

This mirrors Carl's stack-mode discipline: stacking **never executes, builds,
merges, or deploys**. "Looks good" / status acknowledgements are **not** a go.
Only an explicit "go" graduates an item — and a go **starts the confidence
gate**, it does not start the build.

**The stack belongs to this session's wave, and it does not outlive it.**
Parking an item is a "not yet, in this wave", never a "later, in some other
wave". Everything raised here is dealt with here: by the time the wave closes,
every item is finished, explicitly declared out of scope with a reason, or
dropped (see **wb-session-close**). Stack freely — but stack knowing the bill
comes due at the close.

## Two entry points

This skill does two jobs, and they have different preconditions:

1. **The stack** — add / set / list / reflect. Needs a registered wave, so it
   runs Step 0 first.
2. **The confidence gate** — fires before **any** build, stack or not. It needs
   **no** wave and **no** stack. Skip Step 0 and go straight to the gate; a
   build request that has nothing to do with a stack must never be met with a
   demand to register one. If a stack item *does* exist, record the verdict on it;
   if not, the gate still runs and simply has nowhere to persist the number.

## Step 0 — registration guard (stack operations only)

Not for the gate. Only when adding, setting, listing, or reflecting the stack:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

- `baseMismatch: true` → **STOP** and warn Carl.
- `registered: false` → run **wb-session-start**'s registration flow first
  (the stack needs a wave label), then continue.
- `registered: true` → proceed.

## Add an item

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-add --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --text "<the item>" --type "<idea|task|bug|question|…>"
```

The helper assigns the id `<label><n>` (e.g. `K4`) from the wave's label.

Adding never analyses and never builds. Parking is cheap and a fair share of
parked ideas get dropped without ever being built — so the gate below runs at
**go**, not at add.

## Set an item's state, confidence, or gap

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-set --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --id "<id>" [--state "<stacked|graduated|built|verified|dropped>"] \
  [--confidence <0-100|none>] [--gap "<intent|empirical>: <what's short>"]
```

Any one of the three is enough; a call that sets none of them fails loud.
`--confidence none` resets an item to never-analysed — do that whenever an
item's text is reworked, because the old score no longer describes the new item.

### The lifecycle

| state | means |
| --- | --- |
| `stacked` | parked. Not started, not analysed. |
| `graduated` | Carl said go, the gate cleared, it is being built. |
| `built` | the code landed. **Ready for testing** — this state IS that answer. |
| `verified` | its board test actually PASSED. The only state meaning finished. |
| `dropped` | abandoned, or superseded by a later item. |

**`built` and `verified` are different, and the gap between them is the point.**
They used to be one state (`done`), which let an item read as finished before
Carl had touched it — and if its test then failed, `done` had been a lie. Move an
item to `verified` when its board test passes, never when the build succeeds.

Legacy states (`done`, `building`, `superseded`) still read but are no longer
writable — the helper fails loud and names the replacement. Nothing validated the
state before, and it drifted: `building` and `superseded` were invented at call
sites and are sitting in live stacks. Historical items keep their old labels
rather than being re-labelled by guesswork; only Carl knows whether a given
`done` was ever actually tested.

## List

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-list --branch "$(git rev-parse --abbrev-ref HEAD)"
```

Stacks live one JSON file per wave at
`~/.claude/projects/-Users-chm-dev-myClick/stacks/<branch>.json`. Each item
carries `id, text, type, state, confidence, gap, link, ts`. The board itself
holds no stack items — only the summary counts.

## Reflect the stack after every change — the standard table

After **any** add / set / graduate, reflect the stack back as a markdown table.
This is the load-bearing habit.

### What to show by default: OPEN items, and what's ready for testing

**Do not dump every item.** Wave AF reached 56, and reflecting all of them
after each change is noise nobody reads — which kills the habit the table exists
to serve. Default to:

- **open** — `stacked` and `graduated`. Live work.
- **ready for testing** — everything `built`. Show these with their board test
  ids, because the only thing they need is Carl's verdict.

Leave out `verified` and `dropped`; they are history. `show all` prints
everything. If the open list is empty, say so plainly rather than padding the
table with closed items.

### The standard shape

Six columns, always these, always in this order:

| id | item | type | state | conf | gap |
| --- | --- | --- | --- | --- | --- |
| K1 | Bean single-tap ~0.25s latency | bug | stacked | 95% | — |
| K2 | Per-Click count badge on filter tiles | task | graduated | 60% | intent: hidden Click — 0 or count? |
| K3 | Autoplay plays 1.5s, never loops | bug | stacked | 40% | empirical: needs device trace |

Rendering rules:

- **item** — truncate to ~60 chars. Real stack items run to 300+ characters;
  pasting them whole makes the table unreadable, which defeats the habit.
- **conf** — `—` means **never analysed**, which is not a synonym for 0%. Never
  invent a number for an item no analysis has touched; the dash is the honest
  answer and the gate fills it in at "go".
- **gap** — `—` when nothing is outstanding. Otherwise lead with the kind,
  `intent:` or `empirical:`, because that word says who can close it: `intent`
  is Carl, `empirical` is evidence.

### Ready for testing — the second table

`built` items get their own table, because what they need is a verdict, not a
confidence score. Swap the `conf`/`gap` columns for the board test and what Carl
actually has to do:

| id | item | type | test | what to do |
| --- | --- | --- | --- | --- |
| K4 | STREAMS glaze should be a real blur | task | K-T7 | Open any toolbar level over STREAMS — the band goes fuzzy, near unreadable but still there |

The "what to do" text is **read from the board** (`tests[].text` — the acceptance
the gate authored), never recomposed. When Carl gives a verdict, record it on the
board and move the item to `verified`:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" --test "K-T7:Pass"
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-set  --branch "$(git rev-parse --abbrev-ref HEAD)" --id K4 --state verified
```

## The confidence gate — the only path to execution

**A "go" is permission to start the gate, not to build.**

Before **any** build, run a sub-agent analysis and reach **95% certainty of how
to address the item**. This binds a stack graduation *and* a bare "build X" in
any session — wherever a build is asked for, not only when this skill happens to
be loaded.

### 1. Analyse in a sub-agent

Dispatch a **read-only** sub-agent — it must not edit, build, merge, or commit.
It returns a structured verdict:

```
confidence   0-100    certainty of HOW TO ADDRESS it (not that it exists)
cause        bug: the proven root cause. task: the chosen approach + why.
files        the blast radius
acceptance   what PASS looks like, in plain language
gaps         [ { what, kind: intent | empirical, ask | probe } ]
```

Confidence is about **how to address the issue**. "I can see the symptom" is not
confidence. "I know the cause, the files, and what PASS looks like" is. An
analysis that cannot name its own gaps has not finished.

Record the verdict on the item as soon as it lands, so the number survives the
session and shows in every future table:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) stack-set --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --id "<id>" --confidence 60 --gap "intent: hidden Click — 0 or count?"
```

### 2. At or above 95% — build

Hand the item to the normal build flow, then reflect the stack.

The analysis's **`acceptance` is authored once, and it lands on the board** as
that wave's test. Never retype it as a markdown table in chat: a table typed into
chat evaporates with the session, and Carl's verdicts have to survive — they are
what he signs off, they render in the wave-board viewer, and they carry a
per-build trail ("still narrow on build 1140. Pass on build 1142") that the stack
has nowhere to hold. The stack is local scratch and never commits; the board is
committed at `docs/engineering/integration-wave-board.json`.

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --test-text "<label>-T<n>:<the acceptance statement> [<stack id>]"
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --test "<label>-T<n>:Pending:build <N>"
```

- **Test ids are `<label>-T<n>`** — `AF-T1`, never `AF1`. Stack items already own
  bare `<label><n>`, so an unprefixed test id collides with a stack item of the
  same name meaning something else entirely.
- **Tests are finer-grained than stack items.** One item routinely yields several:
  the fix, plus a regression check on the working behaviour it sits next to (AF52
  shipped "drag is smooth" *and* "double-tap still resets"). A regression row has
  no stack item and never will — tag its parent in `[…]` and move on.
- Each call runs a `git fetch`, so authoring a batch of tests is slow. Run it in
  the background rather than blocking on it.
- The table shown to Carl is a **render of the board**, not a fresh composition.

### The build's branch, if it gets its own

When a graduated item is built on its own branch rather than on the wave's head
branch, add it to the wave's branch set **as the branch is cut**, not later:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) branch-add \
  --branch "$(git rev-parse --abbrev-ref HEAD)" --spawn "<the new branch>" \
  --role spawn --stack-id "<the item id>"
```

Use `--role probe` for a throwaway: a spike, a bench run, a debug branch that
will never merge. A probe never blocks a close, which is what keeps the close
gate credible rather than noise to route around.

An unrecorded spawn is invisible to merge and close. Ten of the eleven
`feat/lt-*` branches were lost this way.

### 3. Below 95% — DO NOT BUILD

**Even if Carl said "build it".** A build instruction does not clear the gate;
it starts it. No wording of "build it" skips this.

**a. Tell him expressly, before anything else.** Lead with the number and the
gap:

> "K7 is at 60%, not 95%. I don't know whether a Click you've toggled off should
> badge 0 or keep its count. Before I build it —"

Never soften it into a proceed. Never build first and mention the doubt after.
Never let the gap surface only inside a sub-agent's report.

**b. Classify every gap and route it:**

| gap kind | what it is | what to do |
| --- | --- | --- |
| **intent** | design, semantics, priority, scope — what Carl *wants* | **Grill him** — compose the `grill-me` skill |
| **empirical** | root cause, measurement, real device behaviour | **Propose the probe** — a device trace, bench run, or throwaway spike |

**Never grill Carl about an empirical gap.** He cannot know why autoplay tore
its players down after ~1.5s — that took a device trace (`ap_create=35`,
`ap_gracefire=19`) to establish, and no amount of interviewing would have
produced it. Grilling him on what only evidence can answer is noise, and noise
teaches him to route around the gate. Say plainly that the gap needs evidence,
and propose the cheapest probe that closes it.

**c. Close the gaps, then re-analyse.** Loop until the verdict clears 95%.

### 4. Carl may knowingly accept less — but only after (a)

Once told expressly and grilled, if Carl says "proceed at 70%", that is his
informed call and the gate has done its job. Record the accepted number against
the item. This is the **only** bypass. It is never assumed, and never inferred
from impatience or from a plain "build it".

## Board summary

At a meaningful checkpoint (a handover, a close, or on demand) refresh the
board's summary count so the wave reflects reality:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) update-row --branch "$(git rev-parse --abbrev-ref HEAD)" \
  --stack-count <total> --stack-building <graduated>
```

Do this at checkpoints only — **not** on every stack edit (stack edits don't
touch the board).

## Rules

- **A "go" starts the gate, not the build.**
- **"Build it" is not a bypass.** Below 95%, say so first, then grill.
- **Never grill on an empirical gap** — propose the probe instead.
- **Stacking never executes.** No builds, no merges, no deploys until the gate
  clears. Feedback is not a go.
- Always reflect the full stack as a table after a change.
- The stack is local scratch — it never commits to main.
