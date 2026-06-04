# Bench Feedback & Collaboration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the test bench into a two-way feedback tool — permanently numbered test cases, per-face "should-be person" + free-text notes, and a whole-picture composition note — readable from disk by the agent.

**Architecture:** A `testcases.json` registry pins each input photo (by content hash) to a permanent number; the runner stamps that number onto each run's manifest and emits the roster names. Ground-truth records gain `expected_person` and are keyed by number; a separate `feedback/<n>.json` store holds prose. The verdict server gains a `/note` endpoint; the harness gains inline, auto-saving note fields and a roster dropdown. CI asserts the named person, not just "recognised".

**Tech Stack:** Swift (SwiftPM executable `TestBenchRunner`, links `RecognitionKit`), CoreFoundation sockets (verdict server), vanilla JS/HTML harness, Python static server for preview.

**Prerequisite:** The verdict-server reliability fixes (IPv6 dual-stack + full-request read) currently sit uncommitted on `fix/verdict-server-ipv6-dualstack`. Commit those first; branch this feature off `staging` after they merge (or branch off the fix branch). This plan modifies `VerdictServer.swift` and `web/index.html`, which those fixes also touch.

---

## File structure

- `ios/testbench/runner/Sources/TestBenchRunner/TestCaseRegistry.swift` — **new.** The number registry: model, load, save, and the pure number-assignment function.
- `ios/testbench/runner/Sources/TestBenchRunner/PipelineModels.swift` — **modify.** Add `testCase` to `ManifestEntry`; add `rosterNames` to `Manifest`.
- `ios/testbench/runner/Sources/TestBenchRunner/BatchRunner.swift` — **modify.** Load/maintain the registry, stamp numbers onto manifest entries, write roster names.
- `ios/testbench/runner/Sources/TestBenchRunner/VerdictServer.swift` — **modify.** Ground-truth model gains `expected_person` + `test_case`; load hash→number map; number-keyed ground-truth files; new `POST /note` writing `feedback/<n>.json`.
- `ios/testbench/runner/Sources/TestBenchRunner/FeedbackModels.swift` — **new.** `FeedbackRecord` (prose) + `NoteRequest`.
- `ios/testbench/runner/Sources/TestBenchRunner/CIReporter.swift` — **modify.** Assert `expected_person`; report by "test case N, face N.k".
- `ios/testbench/web/index.html` — **modify.** Show numbers; per-face note + dropdown; composition note; auto-save; source names from manifest.
- `ios/testbench/.gitignore` — **review.** Decide tracking for `testcases.json` / `feedback/` (default: track, consistent with `ground-truth/`).

---

## Slice 1 — Registry + numbering (numbers visible end to end)

### Task 1.1: TestCaseRegistry model + pure assignment

**Files:**
- Create: `ios/testbench/runner/Sources/TestBenchRunner/TestCaseRegistry.swift`

- [ ] **Step 1: Write the registry type with a pure assignment function**

```swift
import Foundation

// MARK: - Test-case registry
//
// Pins each input photo (by content hash) to a PERMANENT number. Numbers are
// assigned in sorted-filename order on first creation, and any new photo is
// appended as max(number)+1. Existing numbers are never changed or reused.

struct TestCase: Codable, Equatable {
    let number: Int
    let hash: String
    var photo: String   // current filename label; may be refreshed, number stays
}

struct TestCaseRegistry: Codable {
    var cases: [TestCase]

    static let empty = TestCaseRegistry(cases: [])

    /// The number for a hash, if already registered.
    func number(forHash hash: String) -> Int? {
        cases.first(where: { $0.hash == hash })?.number
    }

    /// Returns a registry that includes every (hash, photo) in `photos`, assigning
    /// new numbers as needed. Pure: no filesystem. `photos` should already be in
    /// sorted-filename order so first-time numbering is deterministic.
    func registering(_ photos: [(hash: String, photo: String)]) -> TestCaseRegistry {
        var result = self
        var nextNumber = (result.cases.map { $0.number }.max() ?? 0) + 1
        for p in photos {
            if let idx = result.cases.firstIndex(where: { $0.hash == p.hash }) {
                result.cases[idx].photo = p.photo   // refresh label, keep number
            } else {
                result.cases.append(TestCase(number: nextNumber, hash: p.hash, photo: p.photo))
                nextNumber += 1
            }
        }
        result.cases.sort { $0.number < $1.number }
        return result
    }
}

// MARK: - Persistence

extension TestCaseRegistry {
    static func load(testbenchRoot: URL) -> TestCaseRegistry {
        let url = testbenchRoot.appendingPathComponent("testcases.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(TestCaseRegistry.self, from: data)
        else { return .empty }
        return decoded
    }

    func save(testbenchRoot: URL) {
        let url = testbenchRoot.appendingPathComponent("testcases.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url)
        }
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `cd ios/testbench/runner && swift build`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add ios/testbench/runner/Sources/TestBenchRunner/TestCaseRegistry.swift
git commit -m "feat(testbench): test-case registry — pin photos to permanent numbers (Refs #4)"
```

### Task 1.2: Add number + roster names to the manifest models

**Files:**
- Modify: `ios/testbench/runner/Sources/TestBenchRunner/PipelineModels.swift`

- [ ] **Step 1: Add `testCase` to `ManifestEntry` and `rosterNames` to `Manifest`**

Replace the `ManifestEntry` and `Manifest` structs with:

```swift
struct ManifestEntry: Codable {
    let testCase: Int
    let photo: String
    let sidecarPath: String
    let viewfinderImagePath: String
    let postshutterImagePath: String
}

struct Manifest: Codable {
    let timestamp: String
    let rosterNames: [String]
    let entries: [ManifestEntry]
}
```

- [ ] **Step 2: Build (expect it to FAIL where BatchRunner constructs these)**

Run: `cd ios/testbench/runner && swift build`
Expected: FAIL — `BatchRunner.swift` missing `testCase:` / `rosterNames:` arguments. This is the next task.

### Task 1.3: Wire the registry into BatchRunner

**Files:**
- Modify: `ios/testbench/runner/Sources/TestBenchRunner/BatchRunner.swift`

- [ ] **Step 1: Load + update the registry after collecting photos**

In `run()`, immediately after the `guard !allItems.isEmpty` block (line ~46), insert:

```swift
        // Maintain the permanent test-case registry. Hash every input photo, then
        // register (assigning numbers to any new ones) in sorted-filename order.
        let photoHashes: [(url: URL, hash: String)] = allItems.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (url, sha256Hex(data))
        }
        var registry = TestCaseRegistry.load(testbenchRoot: testbenchRoot)
        registry = registry.registering(photoHashes.map { (hash: $0.hash, photo: $0.url.lastPathComponent) })
        registry.save(testbenchRoot: testbenchRoot)
        let numberForHash = Dictionary(uniqueKeysWithValues: registry.cases.map { ($0.hash, $0.number) })
```

- [ ] **Step 2: Reuse the precomputed hash and stamp the number into the manifest entry**

Inside the `for photoURL in allItems` loop, replace the per-photo hashing block (the `let photoData ... let hash = sha256Hex(photoData)` lines, ~73–81) with a lookup:

```swift
            // Hash already computed above for the registry.
            guard let hash = photoHashes.first(where: { $0.url == photoURL })?.hash,
                  let testCaseNumber = numberForHash[hash] else {
                fputs("    [WARN] No registry entry for \(photoURL.lastPathComponent) — skipping\n", stderr)
                continue
            }
```

Then change the `manifestEntries.append(ManifestEntry(...))` call (~159) to include the number:

```swift
            manifestEntries.append(ManifestEntry(
                testCase: testCaseNumber,
                photo: photoURL.lastPathComponent,
                sidecarPath: sidecarName,
                viewfinderImagePath: viewfinderImageName,
                postshutterImagePath: postShutterImageName
            ))
```

- [ ] **Step 3: Pass roster names into the manifest**

The roster is loaded at the top of `run()` as `roster`. Change the manifest construction (~168) to:

```swift
        let manifest = Manifest(
            timestamp: timestamp,
            rosterNames: roster.map { $0.name },
            entries: manifestEntries
        )
```

- [ ] **Step 4: Build**

Run: `cd ios/testbench/runner && swift build`
Expected: `Build complete!`

- [ ] **Step 5: Run a batch and verify the registry + manifest**

Run: `cd ios/testbench/runner && swift run TestBenchRunner ..`
Then:

```bash
cat ../testcases.json
LATEST=$(ls -d ../runs/2026* | tail -1)
python3 -c "import json;m=json.load(open('$LATEST/manifest.json'));print('rosterNames',m['rosterNames']);print([(e['testCase'],e['photo']) for e in m['entries']])"
```

Expected: `testcases.json` lists every input photo numbered 1..N in sorted-filename order; the manifest shows `rosterNames` (Carl, lauren, …) and each entry carries a `testCase` number matching the registry.

- [ ] **Step 6: Re-run and confirm numbers are stable**

Run the batch again; confirm `testcases.json` is byte-identical (no reshuffle). Add one new photo to `input/`, run again, confirm it appends as the next number and all prior numbers are unchanged. Then remove the test photo.

- [ ] **Step 7: Commit**

```bash
git add ios/testbench/runner/Sources/TestBenchRunner/PipelineModels.swift ios/testbench/runner/Sources/TestBenchRunner/BatchRunner.swift
git commit -m "feat(testbench): stamp permanent test-case numbers + roster names into the run manifest (Refs #4)"
```

### Task 1.4: Harness shows the test-case number

**Files:**
- Modify: `ios/testbench/web/index.html`

- [ ] **Step 1: Render "Test case N — filename" in the card header**

In `renderPhotoCard`, the header is built from `manifest.entries.find(...)`. Find the entry once and use its `testCase`. Replace the `header.innerHTML = ...` block with:

```javascript
  const entry = manifest.entries.find(e => e.photo === sidecar.photo);
  const caseNo = entry ? entry.testCase : '?';
  header.innerHTML = `
    <h3>Test case ${caseNo} — ${sidecar.photo}</h3>
    <span class="hash">${sidecar.hash.slice(0, 16)}...</span>
  `;
```

(`renderPhotoCard` already computes `entry` inside the pipelines loop; hoist that single lookup to the top of the function and reuse it.)

- [ ] **Step 2: Verify in the browser**

Ensure the static server is running (`preview_start` config `testbench`), reload `http://localhost:8080/web/`, and confirm each card header reads "Test case N — IMG_xxxx". (Use `preview_eval` to read `document.querySelector('.photo-card-header h3').textContent`.)

- [ ] **Step 3: Commit**

```bash
git add ios/testbench/web/index.html
git commit -m "feat(testbench): harness shows the permanent test-case number per card (Refs #4)"
```

---

## Slice 2 — Richer ground truth + smarter CI

### Task 2.1: Extend the ground-truth model (number-keyed, named person)

**Files:**
- Modify: `ios/testbench/runner/Sources/TestBenchRunner/VerdictServer.swift`

- [ ] **Step 1: Add `expected_person` to the face, `test_case` to the record**

Replace `GroundTruthFace` and `GroundTruthRecord` (top of the file) with:

```swift
struct GroundTruthFace: Codable {
    let index: Int
    let expectedDecision: String   // "recognised" | "stranger"
    let expectedPerson: String?    // roster name for recognised; nil for stranger
    let expectedScoreMin: Double

    enum CodingKeys: String, CodingKey {
        case index
        case expectedDecision = "expected_decision"
        case expectedPerson = "expected_person"
        case expectedScoreMin = "expected_score_min"
    }
}

struct GroundTruthRecord: Codable {
    let testCase: Int
    let hash: String
    let photo: String
    var faces: [GroundTruthFace]

    enum CodingKeys: String, CodingKey {
        case testCase = "test_case"
        case hash, photo, faces
    }
}
```

- [ ] **Step 2: Extend `VerdictRequest` with the named person**

Add to `VerdictRequest`:

```swift
    let expectedPerson: String?   // roster name when correcting to a recognised face
```

and in its `CodingKeys` add `case expectedPerson = "expected_person"`. Make the decoder tolerant of its absence by giving it a default: implement `init(from:)` or mark it optional (it already is via `String?` — `JSONDecoder` treats a missing optional key as nil).

### Task 2.2: Number-keyed ground-truth files + hash→number map in the server

**Files:**
- Modify: `ios/testbench/runner/Sources/TestBenchRunner/VerdictServer.swift`

- [ ] **Step 1: Load the registry's hash→number map at startup**

In `VerdictServer`, add a stored property and populate it in `loadHashIndex()` (or a sibling). Add:

```swift
    private var hashToNumber: [String: Int] = [:]
```

and inside `init`, after `loadHashIndex()`, add `loadNumberIndex()`:

```swift
    private func loadNumberIndex() {
        let registry = TestCaseRegistry.load(testbenchRoot: testbenchRoot)
        hashToNumber = Dictionary(uniqueKeysWithValues: registry.cases.map { ($0.hash, $0.number) })
        print("[VerdictServer] Indexed \(hashToNumber.count) test-case number(s) from testcases.json")
    }
```

- [ ] **Step 2: Write ground-truth keyed by number, carrying the named person**

Replace `persistVerdict` so the file is `ground-truth/<number>.json`, the record carries `testCase`, and the face carries `expectedPerson`:

```swift
    private func persistVerdict(_ verdict: VerdictRequest) throws {
        let gtDir = testbenchRoot.appendingPathComponent("ground-truth")
        try FileManager.default.createDirectory(at: gtDir, withIntermediateDirectories: true)

        guard let number = hashToNumber[verdict.photoHash] else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json) — run a batch first"])
        }

        let recordURL = gtDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        var record: GroundTruthRecord
        if let existing = try? Data(contentsOf: recordURL),
           let decoded = try? decoder.decode(GroundTruthRecord.self, from: existing) {
            record = decoded
        } else {
            let photoName = hashToPhotoName[verdict.photoHash] ?? "unknown"
            record = GroundTruthRecord(testCase: number, hash: verdict.photoHash, photo: photoName, faces: [])
        }

        let expectedDecision = verdict.correctedLabel
        let expectedPerson = expectedDecision == "recognised" ? verdict.expectedPerson : nil
        let faceEntry = GroundTruthFace(
            index: verdict.faceIndex,
            expectedDecision: expectedDecision,
            expectedPerson: expectedPerson,
            expectedScoreMin: expectedDecision == "recognised" ? RECOGNITION_THRESHOLD : 0.0
        )
        if let idx = record.faces.firstIndex(where: { $0.index == verdict.faceIndex }) {
            record.faces[idx] = faceEntry
        } else {
            record.faces.append(faceEntry)
        }
        record.faces.sort { $0.index < $1.index }

        let data = try encoder.encode(record)
        try data.write(to: recordURL)
        print("[VerdictServer] Persisted verdict for case \(number) face[\(verdict.faceIndex)]")
    }
```

- [ ] **Step 3: Build**

Run: `cd ios/testbench/runner && swift build`
Expected: FAIL in `CIReporter.swift` (it constructs/reads `GroundTruthRecord`/`GroundTruthFace` with the old shape). Fixed in Task 2.4.

### Task 2.3: Migrate the existing ground-truth record

**Files:**
- Modify (rename): the one existing `ios/testbench/ground-truth/<hash>.json`

- [ ] **Step 1: Rewrite the legacy record into number-keyed form**

Run a batch first so `testcases.json` exists, then run this migration (it reads the legacy hash-keyed file, looks up its number, writes `<number>.json`, and removes the old file):

```bash
cd ios/testbench
python3 - <<'PY'
import json, os, glob
reg = {c['hash']: c['number'] for c in json.load(open('testcases.json'))['cases']}
for f in glob.glob('ground-truth/*.json'):
    base = os.path.basename(f)
    if base[0].isdigit():   # already number-keyed
        continue
    rec = json.load(open(f))
    h = rec['hash']; n = reg.get(h)
    if n is None:
        print('SKIP (hash not in registry):', f); continue
    rec['test_case'] = n
    for face in rec['faces']:
        face.setdefault('expected_person', 'lauren' if face['expected_decision']=='recognised' else None)
    json.dump(rec, open(f'ground-truth/{n}.json','w'), indent=2, sort_keys=True)
    os.remove(f)
    print('migrated', base, '->', f'{n}.json')
PY
```

Note: the default `expected_person` for the one recognised legacy face is a guess — confirm it against the photo and correct via the harness if wrong.

### Task 2.4: CI asserts the named person, reports by case/face

**Files:**
- Modify: `ios/testbench/runner/Sources/TestBenchRunner/CIReporter.swift`

- [ ] **Step 1: Assert decision AND person; label failures by case/face**

In the per-face check loops, after the decision/score check passes for a recognised face, also require the name to match. Replace each `if actual.decision == expected.expectedDecision && actual.score >= expected.expectedScoreMin` branch with a helper and a person check. Add this helper inside `run()` (or as a private method):

```swift
            func faceMatches(_ actual: FaceResult, _ expected: GroundTruthFace) -> String? {
                if actual.decision != expected.expectedDecision {
                    return "expected=\(expected.expectedDecision) got=\(actual.decision)"
                }
                if actual.score < expected.expectedScoreMin {
                    return "score \(String(format: "%.2f", actual.score)) < \(String(format: "%.2f", expected.expectedScoreMin))"
                }
                if expected.expectedDecision == "recognised",
                   let want = expected.expectedPerson, actual.name != want {
                    return "expected person=\(want) got=\(actual.name ?? "nil")"
                }
                return nil
            }
```

Then rewrite the viewfinder and post-shutter checks to use it, labelling by `N.k` (face number = index + 1):

```swift
                // Viewfinder check
                viewfinderTotal += 1
                if idx < vfResults.count {
                    if let why = faceMatches(vfResults[idx], expected) {
                        failMessages.append("viewfinder face \(record.testCase).\(idx + 1): \(why)")
                    } else { viewfinderPass += 1 }
                } else {
                    failMessages.append("viewfinder face \(record.testCase).\(idx + 1): face no longer detected")
                }

                // Post-shutter check
                postShutterTotal += 1
                if idx < psResults.count {
                    if let why = faceMatches(psResults[idx], expected) {
                        failMessages.append("postshutter face \(record.testCase).\(idx + 1): \(why)")
                    } else { postShutterPass += 1 }
                } else {
                    failMessages.append("postshutter face \(record.testCase).\(idx + 1): face no longer detected")
                }
```

Update the `PASS:`/`FAIL:` prints to lead with the case number, e.g. `print("PASS: case \(record.testCase) (\(record.photo)) ...")`.

- [ ] **Step 2: Build**

Run: `cd ios/testbench/runner && swift build`
Expected: `Build complete!`

- [ ] **Step 3: Run the CI regression**

Run: `cd ios/testbench/runner && swift run TestBenchRunner .. --ci; echo "exit=$?"`
Expected: PASS lines for the migrated record(s); `exit=0` if the engine still matches the recorded truth. A name mismatch should now surface as `expected person=… got=…`.

- [ ] **Step 4: Commit**

```bash
git add ios/testbench/runner/Sources/TestBenchRunner/VerdictServer.swift ios/testbench/runner/Sources/TestBenchRunner/CIReporter.swift ios/testbench/ground-truth/
git commit -m "feat(testbench): ground truth carries expected person; CI asserts the named match (Refs #4)"
```

---

## Slice 3 — Prose feedback

### Task 3.1: Feedback models + `POST /note`

**Files:**
- Create: `ios/testbench/runner/Sources/TestBenchRunner/FeedbackModels.swift`
- Modify: `ios/testbench/runner/Sources/TestBenchRunner/VerdictServer.swift`

- [ ] **Step 1: Add the feedback models**

```swift
import Foundation

// MARK: - Prose feedback models (never read by CI)

struct FeedbackFaceNote: Codable {
    let index: Int
    var note: String
}

struct FeedbackRecord: Codable {
    let testCase: Int
    let photo: String
    var compositionNote: String
    var faces: [FeedbackFaceNote]
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case testCase = "test_case"
        case photo
        case compositionNote = "composition_note"
        case faces
        case updatedAt = "updated_at"
    }
}

struct NoteRequest: Codable {
    let photoHash: String
    let faceIndex: Int?       // nil => composition-level note
    let note: String

    enum CodingKeys: String, CodingKey {
        case photoHash = "photo_hash"
        case faceIndex = "face_index"
        case note
    }
}
```

- [ ] **Step 2: Handle `POST /note` in `handleConnection`**

In `handleConnection`, alongside the existing `POST /verdict` branch, add a `POST /note` branch (before the `else { 404 }`):

```swift
        } else if requestStr.hasPrefix("POST /note") {
            if let bodyRange = requestStr.range(of: "\r\n\r\n"),
               let bodyData = requestStr[bodyRange.upperBound...].data(using: .utf8) {
                do {
                    let note = try JSONDecoder().decode(NoteRequest.self, from: bodyData)
                    try persistNote(note)
                } catch {
                    responseStatus = "400 Bad Request"
                    responseBody = "{\"error\": \"\(error.localizedDescription)\"}"
                }
            } else {
                responseStatus = "400 Bad Request"
                responseBody = "{\"error\": \"could not parse body\"}"
            }
```

- [ ] **Step 3: Implement `persistNote` (upsert into `feedback/<n>.json`)**

```swift
    private func persistNote(_ req: NoteRequest) throws {
        let fbDir = testbenchRoot.appendingPathComponent("feedback")
        try FileManager.default.createDirectory(at: fbDir, withIntermediateDirectories: true)

        guard let number = hashToNumber[req.photoHash] else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json)"])
        }

        let url = fbDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        var record: FeedbackRecord
        if let existing = try? Data(contentsOf: url),
           let decoded = try? decoder.decode(FeedbackRecord.self, from: existing) {
            record = decoded
        } else {
            let photoName = hashToPhotoName[req.photoHash] ?? "unknown"
            record = FeedbackRecord(testCase: number, photo: photoName,
                                    compositionNote: "", faces: [], updatedAt: "")
        }

        if let faceIndex = req.faceIndex {
            if let i = record.faces.firstIndex(where: { $0.index == faceIndex }) {
                record.faces[i].note = req.note
            } else {
                record.faces.append(FeedbackFaceNote(index: faceIndex, note: req.note))
            }
            record.faces.sort { $0.index < $1.index }
        } else {
            record.compositionNote = req.note
        }
        record.updatedAt = ISO8601DateFormatter().string(from: Date())

        let data = try encoder.encode(record)
        try data.write(to: url)
        print("[VerdictServer] Persisted note for case \(number) \(req.faceIndex.map { "face[\($0)]" } ?? "composition")")
    }
```

- [ ] **Step 4: Build + restart + verify with curl**

```bash
cd ios/testbench/runner && swift build
# restart the server (pkill + swift run .. --server), wait for :8081, then:
HASH=$(python3 -c "import json;print(json.load(open('../testcases.json'))['cases'][0]['hash'])")
curl -s -X POST http://127.0.0.1:8081/note -H 'Content-Type: application/json' \
  -d "{\"photo_hash\":\"$HASH\",\"face_index\":0,\"note\":\"box too tight\"}"
curl -s -X POST http://127.0.0.1:8081/note -H 'Content-Type: application/json' \
  -d "{\"photo_hash\":\"$HASH\",\"note\":\"left person missed entirely\"}"
NUM=$(python3 -c "import json;print(json.load(open('../testcases.json'))['cases'][0]['number'])")
cat ../feedback/$NUM.json
```

Expected: `feedback/<n>.json` with the face note at index 0 and the composition note set; `{"ok": true}` from both POSTs.

- [ ] **Step 5: Commit**

```bash
git add ios/testbench/runner/Sources/TestBenchRunner/FeedbackModels.swift ios/testbench/runner/Sources/TestBenchRunner/VerdictServer.swift
git commit -m "feat(testbench): /note endpoint persists prose feedback per test case (Refs #4)"
```

### Task 3.2: Harness — per-face note + "should be" dropdown + composition note

**Files:**
- Modify: `ios/testbench/web/index.html`

- [ ] **Step 1: Add a `submitNote` helper next to `submitVerdict`**

```javascript
async function submitNote(photoHash, faceIndex, note) {
  const payload = { photo_hash: photoHash, note: note };
  if (faceIndex !== null && faceIndex !== undefined) payload.face_index = faceIndex;
  try {
    const res = await fetch(`${VERDICT_SERVER}/note`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
    if (!res.ok) throw new Error(`Server responded ${res.status}`);
    showToast('Note saved');
  } catch (err) {
    showToast(`Couldn't save note: ${err.message} — see console`, 4000);
    console.error('Note POST failed:', err);
  }
}
```

- [ ] **Step 2: Per-face note input + "should be" dropdown (inline, auto-save)**

In `renderFaceOverlay`, the function needs the roster names. Thread them in: change the signature to `renderFaceOverlay(container, imgEl, faces, photoHash, pipeline, rosterNames)` and pass `manifest.rosterNames` from `renderPhotoCard`. Inside the per-face `actions` block (after the approve/correct buttons), append a dropdown and a note field — no blank form, the note shows a placeholder and saves on blur:

```javascript
      // "Should be" dropdown — roster names + stranger + not a face.
      const select = document.createElement('select');
      select.className = 'face-should-be';
      ['(should be…)', ...rosterNames, 'stranger', 'not a face'].forEach((opt, oi) => {
        const o = document.createElement('option');
        o.value = oi === 0 ? '' : opt;
        o.textContent = opt;
        select.appendChild(o);
      });
      select.addEventListener('change', (e) => {
        e.stopPropagation();
        const v = select.value;
        if (!v) return;
        if (v === 'stranger' || v === 'not a face') {
          submitVerdict(photoHash, i, 'wrong', 'stranger');
        } else {
          submitVerdict(photoHash, i, 'wrong', 'recognised', v);  // named person
        }
      });
      actions.appendChild(select);

      // Free-text per-face note, auto-saving on blur.
      const noteInput = document.createElement('input');
      noteInput.type = 'text';
      noteInput.className = 'face-note';
      noteInput.placeholder = 'note…';
      noteInput.addEventListener('click', (e) => e.stopPropagation());
      noteInput.addEventListener('blur', () => {
        if (noteInput.value.trim()) submitNote(photoHash, i, noteInput.value.trim());
      });
      actions.appendChild(noteInput);
```

Also extend `submitVerdict` to accept and forward the optional named person:

```javascript
async function submitVerdict(photoHash, faceIndex, verdict, correctedLabel, expectedPerson) {
  const payload = {
    photo_hash: photoHash,
    face_index: faceIndex,
    verdict: verdict,
    corrected_label: correctedLabel
  };
  if (expectedPerson) payload.expected_person = expectedPerson;
  // …rest unchanged…
```

- [ ] **Step 3: Composition note at the card level (inline, auto-save)**

In `renderPhotoCard`, after the header, add a composition note input bound to `sidecar.hash` with `face_index` omitted:

```javascript
  const comp = document.createElement('input');
  comp.type = 'text';
  comp.className = 'composition-note';
  comp.placeholder = 'composition note for the whole picture…';
  comp.addEventListener('blur', () => {
    if (comp.value.trim()) submitNote(sidecar.hash, null, comp.value.trim());
  });
  card.appendChild(comp);   // insert between header and pipelines
```

- [ ] **Step 4: Minimal styling**

Add to the `<style>` block:

```css
.face-should-be, .face-note { font-size: 11px; margin-left: 4px; }
.composition-note { display:block; width:100%; margin:8px 0 0; padding:6px 8px;
  background:#161616; border:1px solid #333; color:#ddd; border-radius:4px; font-size:0.8rem; }
```

- [ ] **Step 5: Verify in the browser**

Restart the verdict server, reload `http://localhost:8080/web/`. Confirm: hovering a face shows the dropdown + note field; picking "stranger" or a name fires a verdict; typing a face note and blurring saves it; the composition box saves on blur. Confirm via `cat feedback/<n>.json` and `cat ground-truth/<n>.json`. Use `preview_eval` to drive the inputs if needed.

- [ ] **Step 6: Commit**

```bash
git add ios/testbench/web/index.html
git commit -m "feat(testbench): inline per-face notes, should-be dropdown, and composition note in the harness (Refs #4)"
```

### Task 3.3: Tracking decision for the new data files

**Files:**
- Modify: `ios/testbench/.gitignore` (only if changing the default)

- [ ] **Step 1: Decide and document tracking**

`ground-truth/` is already tracked (it is the regression corpus). Default: also track `testcases.json` and `feedback/` for the same reason (they are the test-set index and the recorded observations). They contain filenames + content hashes + prose notes with roster names — no embeddings, no images. If Carl wants the prose kept local, add `feedback/` to `.gitignore` instead. Confirm with Carl, then commit the decision.

```bash
git add ios/testbench/.gitignore
git commit -m "chore(testbench): track testcases.json + feedback/ as part of the regression corpus (Refs #4)"
```

---

## Self-review notes

- **Spec coverage:** numbering (Tasks 1.1–1.4), per-face note + named person (2.1–2.2, 3.1–3.2), composition note (3.1–3.2), two-stores separation (ground-truth vs feedback, 2.x vs 3.x), smarter CI (2.4), roster-names-not-embeddings (1.3 manifest, 3.2 dropdown), migration (2.3). All covered.
- **Type consistency:** `testCase`/`test_case`, `expectedPerson`/`expected_person`, `hashToNumber`, `submitVerdict(…, expectedPerson)`, `submitNote(…, faceIndex|null)` used consistently across Swift and JS tasks.
- **Known soft spot:** the harness JS tasks are verified in-browser (no JS unit harness exists); that matches how the bench is tested today. The migration's `expected_person` default (Task 2.3) is an explicit guess to confirm against the photo.
