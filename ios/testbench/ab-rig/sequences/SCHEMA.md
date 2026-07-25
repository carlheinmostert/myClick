# A-B Rig Sequence File Schema

## Table of Contents

1. [Purpose](#purpose)
2. [Top-level object](#top-level-object)
3. [Step object](#step-object)
4. [Enums (locked)](#enums-locked)
5. [Assert shapes](#assert-shapes)
6. [Fixture and person references](#fixture-and-person-references)
7. [The recognition threshold is not a field](#the-recognition-threshold-is-not-a-field)
8. [`check:"tree"` with no `assert`](#checktree-with-no-assert)
9. [`check:"eye"` steps](#checkeye-steps)
10. [The schema is closed — unknown keys fail](#the-schema-is-closed--unknown-keys-fail)
11. [Validating a sequence file](#validating-a-sequence-file)

## Purpose

A sequence file is a declarative script for one A-B rig flow (recognition,
Light Table publish/shred, or re-key). It lists the ordered steps a driver
executes across the two simulator accounts (A and B), what each step is
expected to produce, and how that expectation is checked — either
programmatically (`check:"tree"`, optionally with a typed `assert`) or by a
human/vision judgement (`check:"eye"`). The schema is intentionally small and
closed: every field is one of the enums below, and every object (the
top-level document, each step, each `assert`) accepts only its documented
keys — nothing outside them is valid, so a sequence file cannot grow
undocumented shapes over time. `scripts/ab-rig/validate-sequence.mjs`
enforces this schema, including the closed-key-set rule, and is the single
source of truth for what is legal — this document explains what the
validator checks and why.

## Top-level object

| Field | Type | Required | Notes |
|---|---|---|---|
| `flow` | string | yes | One of the flow enum (see [Enums](#enums-locked)). |
| `description` | string | yes | Non-empty prose summarising what the sequence proves. |
| `resetAccounts` | array of string | yes | Drawn from `["A","B"]`. Which simulator accounts the driver wipes/reseeds before running this sequence. |
| `steps` | array of [step object](#step-object) | yes | Non-empty. Executed in ascending `n` order. |

## Step object

| Field | Type | Required | Notes |
|---|---|---|---|
| `n` | integer | yes | Step number. Must be unique and strictly ascending across the file — the driver runs steps in file order, so `n` is a checked label, not a sort key. |
| `actor` | string | yes | One of the actor enum. `"none"` is for steps with no on-device actor (e.g. a timed wait for key propagation). |
| `action` | string | yes | One of the action enum. |
| `expect` | string | yes | Non-empty prose describing the expected outcome. Always present, even when a typed `assert` also exists — `expect` is the human-readable statement of intent; `assert` (when present) is the machine-checkable form of the same claim. |
| `check` | string | yes | One of the check enum: `"tree"` (accessibility-tree / programmatic check) or `"eye"` (visual judgement). |
| `args` | object | no | Action parameters (e.g. `role`, `clickName`, `person`, `peerEmail`, `fixture`). When present, must be a plain object (not an array, not null). |
| `assert` | object | no | A typed, load-bearing programmatic gate. When present, must have a valid `kind` (see [Assert shapes](#assert-shapes)) and the fields that kind requires. |

## Enums (locked)

These four enums are the frozen vocabulary of the schema. Nothing outside
them is valid; the validator rejects any other value.

- `flow`: `recognition`, `lighttable`, `rekey`
- `actor`: `A`, `B`, `none`
- `action`: `signIn`, `buildWorld`, `importFixture`, `openLightTable`, `enableProvenance`, `readProvenance`, `publishFlick`, `discardCut`, `rotateKey`, `wait`, `confirmRecognised`
- `check`: `tree`, `eye`
- `assert.kind`: `provenance`, `marker`, `pocketAbsent`, `onTableCount`, `keyVersionAdvanced`

## Assert shapes

Each `assert.kind` has its own required/optional fields, and each is read
from a specific on-screen source:

- **`provenance`** — `{ kept?, obscured?, removed?, comparator? }`. At least
  one of `kept`/`obscured`/`removed` must be present (integer counts).
  `comparator` is optional, one of `"eq"` (default meaning) or `"gte"`. Read
  from the `lt-band-provenance-label` accessibility identifier, which is
  always present on the control band (strip and loupe alike) — no toggle
  required to read it. The separate `lighttable.provenance.pill` on the
  loupe **is** gated by the Provenance toggle (`enableProvenance` /
  `session.showProvenance`); it is not what this assert kind reads, but
  sequence files still run `enableProvenance` before `readProvenance` so the
  pill is mounted for any `eye` sign-off that wants to look at it too.
- **`marker`** — `{ faceIndex, subject }`. `faceIndex` is a required integer
  (0-based, matches the face index in the fixture's `ground-truth/<n>.json`).
  `subject` is a required non-empty string: either a person's `NAME` or the
  literal `"stranger"`. Read from
  `lighttable.marker.subject.<faceIndex>` on the Light Table inspect
  surface.
- **`pocketAbsent`** — `{ of }`. `of` is a required non-empty string:
  `"original"` for the cleartext original, or an id string for a specific
  encrypted-scratch entry. Asserts the named item is absent from the
  encrypted pocket (crypto-shredded).
- **`onTableCount`** — `{ count }`. `count` is a required integer — how many
  develops are currently on the Light Table. Read from the
  `lt-band-status-chip` accessibility identifier.
- **`keyVersionAdvanced`** — `{ from? }`. `from` is an optional integer — the
  key version the rotation started from, if the sequence wants to pin it.
  Asserts the Click's group key version is strictly greater than `from` (or,
  when `from` is omitted, greater than its value before this step).

## Fixture and person references

- Fixtures are referenced in `args` by bench **test-case number** (the
  `number` field in `ios/testbench/testcases.json`) or by content **hash**
  (the matching `hash` field) — never by a bare filename, since the same
  photo can be re-encoded and the hash is the durable identity check.
- Persons are referenced by **NAME** string (e.g. `"lauren"`), resolved
  against the seeded roster in `ios/testbench/fixtures/roster.json` and
  cross-checked against the per-fixture expectations in
  `ios/testbench/ground-truth/<n>.json` (which records, per face index, the
  `expected_decision` and, when recognised, the `expected_person`).

## The recognition threshold is not a field

There is no threshold field anywhere in this schema. Whether a face reads
recognised or stranger is decided on-device against `Matcher.defaultThreshold`
at run time — the sequence file only asserts the resulting subject/marker, it
never encodes a similarity-score literal. This keeps the rig honest: it
proves what the real matcher decided, not what the sequence author expected
it to decide. This is not just a convention: the validator's closed `assert`
key sets (see [Assert shapes](#assert-shapes)) do not include a `threshold`
key under any `kind`, so a sequence file that adds one — e.g.
`{"kind":"marker","faceIndex":0,"subject":"lauren","threshold":0.4}` — fails
validation with an unknown-key error rather than being silently accepted.

## `check:"tree"` with no `assert`

A step may have `check:"tree"` and no `assert` object at all. This is a
free-text tree search: the driver looks for `expect`'s described state in the
accessibility tree without a typed, structured gate. This is used where no
typed `assert` kind applies (for example, "person appears in A's roster" is a
one-off presence check that doesn't warrant its own enum member). These
untyped `check:"tree"` steps are still automated — they are just less
structured than a typed `assert`.

The typed `assert` kinds are the load-bearing programmatic gates: they are
the steps a sequence's pass/fail verdict should be judged on. Untyped
`check:"tree"` steps are supporting evidence, not the primary gate.

## `check:"eye"` steps

A `+eye` visual judgement (does the blur look natural, does the melt read
correctly) is always its own separate step with `check:"eye"` — it is never
folded into a `check:"tree"` step's `assert`. This keeps the field set closed
(an `assert` object always means a programmatic, typed gate) and keeps the
one human-judgement call per step legible in the step table.

The validator enforces this directly: a step with `check:"eye"` must not
carry an `assert` object at all. A sequence author who attaches a typed
`assert` to an eye step (mixing a human judgement with a machine-checkable
gate on the same step) gets a `FAIL` naming the step, not a silently-ignored
field.

## The schema is closed — unknown keys fail

Every object in a sequence file accepts only its documented keys, and the
validator checks this, not just the values of the keys it recognises:

- The **top-level document** accepts only `flow`, `description`,
  `resetAccounts`, `steps`.
- Each **step object** accepts only `n`, `actor`, `action`, `expect`,
  `check`, `args`, `assert`.
- Each **`assert` object** accepts only `kind` plus the fields documented
  for that `kind` in [Assert shapes](#assert-shapes) — e.g. a `marker`
  assert accepts only `kind`, `faceIndex`, `subject`; a `provenance` assert
  accepts only `kind`, `kept`, `obscured`, `removed`, `comparator`.

Any key outside these lists — a typo, a copy-pasted field from a different
`assert.kind`, or a speculative addition like `threshold` — produces its own
`FAIL <path>: ... unknown key(s): <name>` line naming the offending step and
key. Nothing is silently dropped or ignored; an unrecognised key is always a
validation failure, never a no-op.

## Validating a sequence file

```bash
node scripts/ab-rig/validate-sequence.mjs <file.json> [<file.json> ...]
```

Exit 0 and an `OK   <path>` line per file means every file is schema-valid.
Any schema violation prints one or more `FAIL <path>: <reason>` lines to
stderr and the process exits 1 — fail loud, no silent fallback.
