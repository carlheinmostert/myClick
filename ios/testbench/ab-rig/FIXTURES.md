# A-B rig fixtures — provenance

## Table of Contents

1. [What is this?](#what-is-this)
2. [The two Carl-supplied inputs](#the-two-carl-supplied-inputs)
3. [roster.json — reproducing it](#rosterjson--reproducing-it)
4. [IMG_1844.HEIC — bench case 5](#img_1844heic--bench-case-5)
5. [Staging into the sims](#staging-into-the-sims)
6. [The name must match: config.personName](#the-name-must-match-configpersonname)
7. [Never committed](#never-committed)

---

## What is this?

The A-B rig (Group C) needs two real, face-bearing files on disk before a run: an enrolment
**roster** for Sim A and an import **fixture** for Sim B. Both carry real biometric data, so
neither ships in the repo — this document is the provenance record: where each file comes from,
the exact command(s) to (re)produce it on a fresh clone, and where `scripts/ab-rig/stage-files.sh`
puts it once produced.

There is **no separate enrol portrait**. An earlier design enrolled person P from a single staged
photo; that was superseded — the on-device world builder (`ABWorldBuilder`) now enrols P **from
the staged roster's own rich, pose-diverse captures**, the same way a real device enrolment works.
`ABRigStaging.enrolImageURL` still exists in code (asserted by one legacy test) but the rig's
current path does not use it.

---

## The two Carl-supplied inputs

| File | Lives at | Staged into | Contains |
|---|---|---|---|
| `roster.json` | `ios/testbench/fixtures/roster.json` | Sim A, `Documents/ab-rig/roster.json` | A `[EnrolledPerson]` array, real face embeddings + names — must include a well-enrolled `lauren` |
| `IMG_1844.HEIC` | `ios/testbench/input/IMG_1844.HEIC` | Sim B, `Documents/ab-rig/fixtures/IMG_1844.HEIC` | A real photo containing `lauren` and one stranger — bench test case 5, already labelled |

Both paths are the bench's own existing fixture locations (`ios/testbench/fixtures/`,
`ios/testbench/input/`) — the rig does not keep a second copy anywhere in the repo. It reads them
from there and relays them onto the sims with `stage-files.sh`.

---

## roster.json — reproducing it

`roster.json` is a JSON array of `EnrolledPerson` records (see
`RecognitionKit/Sources/RecognitionKit/EnrolledPerson.swift`) — id, name, and a set of
pose-diverse `QualityCapture`s (each carrying a real face embedding). The A-B rig needs one entry
named `lauren` with a proper multi-pose enrolment (roughly 10 captures across the standard pose
sweep), so P is enrolled from bench-quality data rather than a single frame.

Two ways to produce it, both already used by the recognition bench (see
`ios/testbench/README.md` and `project_recognition_bench_workflow` for the wider workflow):

**A. On-device export (source of truth for a fresh `lauren` enrolment)**

1. On a real device or a sim with `lauren` already enrolled: Settings -> Developer tools ->
   **"Export roster (JSON)"**. This dumps the *live* `RosterStore` — exactly what's enrolled right
   now — to a plaintext `[EnrolledPerson]` JSON file.
2. AirDrop (or Files "Save to") the exported file to this Mac.
3. Save it as `ios/testbench/fixtures/roster.json`.

**B. Sync from a paired device**

```bash
scripts/sync-bench-roster.sh "iPhone CHM"
```

Pulls `Library/Application Support/roster.json` off the named device straight into
`ios/testbench/fixtures/roster.json` via `xcrun devicectl`. Prints a per-person summary
(name + pose count) on success — confirm `lauren` is listed there.

Either path lands the same shape at the same destination; use whichever device already has
`lauren` enrolled.

---

## IMG_1844.HEIC — bench case 5

`IMG_1844.HEIC` is **not a new fixture** — it is the recognition bench's existing test case 5,
already labelled ground truth at `ios/testbench/ground-truth/5.json`:

```json
{
  "photo": "IMG_1844.HEIC",
  "test_case": 5,
  "faces": [
    { "index": 0, "expected_decision": "stranger" },
    { "index": 1, "expected_decision": "recognised", "expected_person": "lauren" }
  ]
}
```

One face is `lauren` (the same identity as `roster.json`'s enrolment), the other is an
unenrolled stranger — exactly the shape the A-B rig's `recognition.json` sequence needs to
exercise both the "kept" and "obscured" paths in one photo. The bench already has this photo (or
Carl already has a copy); if `ios/testbench/input/IMG_1844.HEIC` is missing on a fresh clone, drop
the same source photo back into that path — `ground-truth/5.json`'s `hash` field lets the bench
runner confirm it's byte-identical to the labelled original.

---

## Staging into the sims

Once both files exist at their bench paths, `scripts/ab-rig/stage-files.sh` relays them onto the
booted rig sims (UDIDs from `scripts/ab-rig/boot-two-sims.sh`'s `.sims.env`):

```bash
scripts/ab-rig/stage-files.sh push-roster  "$AB_SIM_A_UDID" ios/testbench/fixtures/roster.json
scripts/ab-rig/stage-files.sh push-fixture "$AB_SIM_B_UDID" ios/testbench/input/IMG_1844.HEIC
```

`push-roster` requires the debug app already installed on Sim A (`scripts/ab-rig/install.sh`) —
it resolves the app's container via `xcrun simctl get_app_container` and fails loud if the
container can't be found. See `stage-files.sh`'s header for the third subcommand
(`relay-handoff`, which moves A's invite hand-off to B and touches neither of these two files).

---

## The name must match: config.personName

The world builder enrols P by name lookup, case-insensitively, against whatever `roster.json` was
staged (`ABWorldBuilder.ensureEnrolledAndShared`) — it throws `personNotInRoster` (fail-loud, no
silent fallback) if the requested name isn't in the roster. The name comes from the `-ABPersonName`
launch argument, parsed into `ABTestConfig.personName`.

So whatever sequence/launch-arg config drives a run, its person name **must exactly match** (case
aside) a name actually present in the staged `roster.json` — currently `lauren`. If `roster.json`
is regenerated from a different enrolled name, either re-enrol as `lauren` before exporting, or
update the launch args / sequence config to match — never leave the two silently out of sync.

---

## Never committed

Both files carry real biometric data and real names. Neither is ever committed:

- `ios/testbench/fixtures/roster.json` — ignored by `ios/testbench/.gitignore`
  (`fixtures/roster.json`).
- `ios/testbench/input/IMG_1844.HEIC` — ignored by `ios/testbench/.gitignore`'s `input/*` rule
  (only `input/.gitkeep` is tracked).

A fresh clone starts with neither file present. Follow [roster.json](#rosterjson--reproducing-it)
and [IMG_1844.HEIC](#img_1844heic--bench-case-5) above before the first rig run.
