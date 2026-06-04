# Test bench feedback & collaboration — design

## Table of contents

1. [Problem](#problem)
2. [Goals and non-goals](#goals-and-non-goals)
3. [The model](#the-model)
4. [Data formats](#data-formats)
5. [Components touched](#components-touched)
6. [The collaboration loop](#the-collaboration-loop)
7. [Decisions and edge cases](#decisions-and-edge-cases)
8. [Out of scope](#out-of-scope)
9. [Migration](#migration)
10. [Build slices](#build-slices)

---

## Problem

Today the bench is a one-way, binary instrument. Carl can mark a face "correct" or
"wrong" (which only flips recognised vs stranger), the result lands in a hash-named
file, and there is no way to say *why* something is wrong, *who* a missed face
actually is, or anything about the picture as a whole. There is also no shared
vocabulary: Carl and the agent cannot point at "test case 3" and mean the same thing.

We want the bench to become a **two-way conversation**: Carl reviews numbered cases in
the browser, leaves rich feedback in his own words, and the agent reads that feedback
from disk, analyses it, and answers him *by number*.

## Goals and non-goals

**Goals**

- Every photo is a **test case with a permanent number**, stable across runs and
  shown in the harness.
- Per-face feedback can carry a **free-text note** and a **"should be" person** chosen
  from the enrolled roster (not typed).
- Each test case carries a **whole-picture composition note** (free text).
- Carl's prose never pollutes the machine-readable pass/fail signal.
- The regression check upgrades from "did it recognise *someone*?" to "did it
  recognise *the right* someone?".

**Non-goals**

- No live push/notifications to the agent; the agent reads files when asked.
- No auth, no multi-user, no remote hosting — this is a local dev tool.
- No renumbering / merging / deleting of test cases in the UI.

## The model

- A **test case** is one input photo, identified by a **permanent number** pinned to
  the photo's content hash. Adding a photo later assigns the next free number; numbers
  never reshuffle.
- **Faces** within a case are addressed as **`N.1`, `N.2`** (top to bottom). `N.k`
  maps to detected face `index = k - 1`.
- Two kinds of feedback, stored apart on purpose:
  - **Ground truth** (machine-readable) — what *should* happen per face. Drives CI.
  - **Feedback** (prose) — Carl's notes per face and per picture. Drives the agent's
    reasoning.

## Data formats

### Registry — `ios/testbench/testcases.json`

The single source of the number-to-photo mapping.

```json
{
  "cases": [
    { "number": 1, "hash": "8ddc…", "photo": "8DDCAEAD-73F8-4FD8-BB3B-24D7EDD44B2C.JPG" },
    { "number": 2, "hash": "1a2b…", "photo": "IMG_1764.JPG" }
  ]
}
```

Assignment rule: on first creation, number the known photos in sorted-filename order
for determinism. On every later run, any photo whose hash is absent gets
`max(number) + 1` appended. Existing numbers are never changed.

### Ground truth — `ios/testbench/ground-truth/<number>.json`

Number-keyed for legibility (was hash-keyed). The record still carries the hash so it
can be matched to a run's sidecar.

```json
{
  "test_case": 3,
  "hash": "…",
  "photo": "IMG_1849.JPG",
  "faces": [
    { "index": 0, "expected_decision": "recognised", "expected_person": "lauren", "expected_score_min": 0.7 },
    { "index": 1, "expected_decision": "stranger",   "expected_person": null,     "expected_score_min": 0.0 }
  ]
}
```

`expected_person` is a roster name for a recognised face, `null` for a stranger. For a
recognised face, CI now asserts both the decision **and** that the matched name equals
`expected_person`.

### Feedback — `ios/testbench/feedback/<number>.json`

Prose, for the agent to read. Never read by CI.

```json
{
  "test_case": 3,
  "photo": "IMG_1849.JPG",
  "composition_note": "Carl on the left is missed entirely; blur on the kid is too aggressive.",
  "faces": [
    { "index": 0, "note": "right person, but the box is too tight" }
  ],
  "updated_at": "2026-06-04T18:40:00Z"
}
```

### Roster names — surfaced to the harness

The "should be" dropdown needs the enrolled names (Carl, lauren, Adams, gem, cat).
Only the **names** are exposed to the harness — never embeddings. The runner writes a
names-only list into the run (e.g. a `rosterNames` array on the manifest), which the
harness reads. `roster.json` (names + embeddings) remains gitignored and never served.

## Components touched

1. **Runner / registry (`EngineDriver` + a new `TestCaseRegistry`)** — load/maintain
   `testcases.json`, assign numbers, stamp `testCase` onto each manifest entry, emit
   `rosterNames`.
2. **Verdict server (`VerdictServer`)** — load the hash-to-number map at startup
   (alongside the existing hash-to-photo index). Extend `POST /verdict` to accept
   `expected_person` and write number-keyed ground truth. Add `POST /note` to write the
   prose feedback file (per-face note and/or composition note). Keeps the CORS +
   full-request-read fixes already shipped.
3. **Harness (`web/index.html`)** — show "Test case N — filename" on each card;
   per-face inline note + "should be" dropdown; card-level composition note. All inline,
   no blank forms, auto-saving on change/blur (no Save button).
4. **CI reporter (`CIReporter`)** — read ground truth by number, match to the latest run
   by hash, assert decision **and** `expected_person`, report failures as "test case N,
   face N.k".

## The collaboration loop

1. Batch run processes the photos; harness shows numbered cards.
2. Carl reviews in his browser: approve / mark wrong, pick the person it should be, type
   per-face notes and a composition note. Everything auto-saves.
3. Carl tells the agent: "look at cases 2, 4, 6."
4. The agent reads `ground-truth/<n>.json` and `feedback/<n>.json`, analyses, and
   answers by number ("case 4, face 4.2: you said Lauren, it scored 0.49 — the
   angled-face limitation").
5. Either change the engine and re-run, or just bank the truth and move on.

## Decisions and edge cases

- **"Missed entirely"** (a real person with no detected box) has no face row to mark,
  so it is captured in the **composition note**, not the per-face dropdown. The per-face
  "should be" options are therefore: each roster name, `stranger`, and `not a face`
  (a false-positive box). *(This is a refinement of the earlier sketch, which listed
  "missed" at the face level — flag for Carl.)*
- **Number stability** is guaranteed because numbers key off the content hash and are
  only ever appended.
- **Face ordering** must be deterministic (top-to-bottom by box position) so `N.k` is
  stable for a given run; noted as a requirement on the harness/runner ordering.
- **Auto-save** uses change/blur with light debounce; the now-reliable verdict server is
  the write path.
- **The two stores share a number, not a file**, so prose can never break CI.

## Out of scope

- Live notifications, auth, remote hosting.
- UI renumbering/merging/deleting of cases.
- A structured "missed entirely" face row (deferred; composition note covers it).
- The minor "connection: close" server nicety (tracked separately if Carl wants it).

## Migration

- Build the registry from the current input set, then rewrite the one existing
  hash-keyed ground-truth record (`e9198…json`) as its number-keyed equivalent with the
  new `expected_person` field (defaulted from the existing decision).

## Build slices

1. **Registry + numbering** — `TestCaseRegistry`, `testcases.json`, manifest stamping,
   harness shows numbers. (Vertical slice: numbers visible end to end.)
2. **Richer ground truth + smarter CI** — `expected_person` through the server and
   `CIReporter`; number-keyed files; migrate the existing record.
3. **Prose feedback** — `POST /note`, feedback files, harness per-face notes +
   composition note + roster dropdown.
