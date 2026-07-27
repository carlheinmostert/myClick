# myClick Face Detection Test Bench

## Table of Contents

1. [What is this?](#what-is-this)
2. [Directory layout](#directory-layout)
3. [Setup](#setup)
4. [Running the batch runner](#running-the-batch-runner)
5. [Opening the HTML harness](#opening-the-html-harness)
6. [Approving and correcting verdicts](#approving-and-correcting-verdicts)
7. [Running CI regression](#running-ci-regression)
8. [Generating your dev-account embedding](#generating-your-dev-account-embedding)

---

## What is this?

A local test bench for validating the myClick face-recognition pipeline. It runs sample photos through both the **viewfinder** (realtime, `VNDetectFaceRectanglesRequest`) and **post-shutter** (precise, `VNDetectFaceLandmarksRequest`) pipelines, draws bounding boxes on the output images, writes JSON sidecars with recognition decisions, and serves a static HTML harness where you can browse results and record ground-truth verdicts. Accumulated verdicts power a CI regression flag that exits non-zero on any pipeline change that breaks expected behaviour.

This bench recognises against the roster exported from the device (`fixtures/roster.json`) — the same multi-person, multi-pose shape the app carries. Every detected face that does not match anyone on it is labelled `stranger`. A single dev-account embedding (`fixtures/embedding.json`) is the legacy one-person fallback from before the device could export a roster at all; it is read only when `roster.json` cannot serve.

---

## Directory layout

```
ios/testbench/
  input/               Drop sample photos here (.jpg / .heic / .png)
  fixtures/            Recognition roster + reference frames (gitignored)
    roster.json        THE roster: a device export, `[EnrolledPerson]` with id / name / captures
    embedding.json     LEGACY single-person fallback — 512-float array; read only when
                       roster.json is absent, empty, or malformed
    embedding.json.example  Zero-filled example showing expected format
  runs/                Per-run output folders (gitignored)
    <timestamp>/
      <photo>_viewfinder.jpg
      <photo>_postshutter.jpg
      <photo>.json
      manifest.json
  ground-truth/        Persisted verdicts keyed by photo content hash (committed)
  runner/              Swift Package executable
  web/
    index.html         Self-contained HTML harness
  README.md            This file
```

---

## Setup

1. Clone the repo and open a terminal at the repo root.
2. **Get a roster in.** Export one from the device (Settings → Developer → Export roster), AirDrop it across, and put it at `ios/testbench/fixtures/roster.json` — or run `scripts/sync-bench-roster.sh`. This is the normal path and it is all you need.
   *Only if you have no roster yet:* copy `ios/testbench/fixtures/embedding.json.example` to `ios/testbench/fixtures/embedding.json` and replace the zero array with your real dev-account embedding (see [Generating your dev-account embedding](#generating-your-dev-account-embedding)). That file is the LEGACY single-person fallback and is read only when `roster.json` cannot serve — it is not a precondition for a run, and you do not need a zero-filled copy of it sitting next to a working roster. With neither source present the runner fails loud and says so, rather than recognising against nobody and calling every face a stranger.
3. Drop one or more sample photos (`.jpg`, `.png`, or `.heic`) into `ios/testbench/input/`.

Requirements: macOS 12+, Xcode 14+ (for the Swift toolchain), Python 3 (for the HTTP server).

---

## Running the batch runner

```bash
cd ios/testbench/runner
swift run TestBenchRunner ..
```

The single argument is the path to the testbench root (the directory containing `input/`, `fixtures/`, `runs/`, etc.). Relative paths work fine.

The runner will:
- Walk `input/` for `.jpg`, `.png`, `.heic` files
- Run each photo through both the viewfinder and post-shutter pipelines
- Crop each detected face and embed it with RecognitionKit's real MobileFaceNet model, then match against the roster from `fixtures/roster.json` (cosine similarity; the threshold is `Matcher.defaultThreshold` — RecognitionKit's single source of truth, which the app's `RecognitionConfig.matchThreshold` derives from too, so the bench tracks the app rather than a constant copied into this file)
- Write treated images and JSON sidecars to `runs/<timestamp>/`
- Write `runs/<timestamp>/manifest.json`

### Starting the verdict server

To accept approve/correct verdicts from the HTML harness, start the runner in server mode:

```bash
swift run TestBenchRunner .. --server
```

This opens a lightweight HTTP server on `localhost:8081` and waits for POST `/verdict` calls from the browser UI.

---

## Opening the HTML harness

Because `fetch()` is blocked on `file://` URLs, the harness needs a local HTTP server:

```bash
cd ios/testbench
python3 -m http.server 8080
```

Then open `http://localhost:8080/web/` in Safari or Chrome.

The harness lists all run folders (latest at top). Select a run to see each photo with its two treated images side-by-side. Face tags are overlaid showing the decision and match score.

---

## Approving and correcting verdicts

With the verdict server running (`swift run TestBenchRunner .. --server`):

- Click the green checkmark on a face tag to **approve** (pipeline was correct).
- Click the red X to **correct** (mark the decision wrong and enter the right label: `recognised` or `stranger`).

Verdicts are persisted to `ground-truth/<photo_hash>.json` and committed to git so they accumulate across sessions.

---

## Running CI regression

```bash
cd ios/testbench/runner
swift run TestBenchRunner .. --ci
```

The runner will:
- Read all files from `ground-truth/`
- Re-run both pipelines on each labelled photo (photos must still be present in `input/`)
- Compare fresh decisions against stored expected decisions
- Print a pass/fail report to stdout:
  ```
  PASS: photo1.jpg (viewfinder: 2/2, postshutter: 2/2)
  FAIL: photo2.jpg postshutter face[1]: expected=recognised got=stranger (score 0.61 < 0.70)
  ```
- Exit 0 if all pass, exit 1 if any regression.

---

## Generating your dev-account embedding

The `fixtures/embedding.json` file must be a JSON array of exactly 512 floats — the MobileFaceNet embedding for the dev account's enrolled face. (512 FP32 values are the same 2048-byte blob the model emits on device; the bench reads the float array.)

The iOS app has an enrolment flow plus a debug export. Enrol yourself in the app (People -> Enrol a new person), then long-press your row in the People list and choose **Copy embedding (debug)** — that puts the 512-float JSON array on the clipboard in exactly the shape this loader reads. Paste it into `fixtures/embedding.json`. Until you have a real embedding, use the zero-filled example to confirm the runner plumbing works end-to-end (all faces will score ~0.0 and be labelled `stranger`).

The embedding file is gitignored. Never commit a real face embedding to version control.
