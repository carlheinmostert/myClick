import Foundation
import RecognitionKit

// MARK: - Batch runner

final class BatchRunner {
    let testbenchRoot: URL

    init(testbenchRoot: URL) {
        self.testbenchRoot = testbenchRoot
    }

    func run() {
        // Load dev-account embedding (fail loud if missing or malformed). This is
        // the fallback roster source when fixtures/roster.json is absent.
        let devEmbedding: DevEmbedding
        do {
            devEmbedding = try DevEmbedding(testbenchRoot: testbenchRoot)
        } catch {
            fputs("[TestBench] ERROR: could not load fixtures/embedding.json: \(error)\n", stderr)
            fputs("[TestBench] Copy fixtures/embedding.json.example to fixtures/embedding.json and populate it with your dev-account embedding.\n", stderr)
            exit(1)
        }

        // Prefer the real device roster (fixtures/roster.json); fall back to the
        // single-person dev roster built from the embedding above.
        let roster = loadRoster(testbenchRoot: testbenchRoot, devEmbedding: devEmbedding)
        print("[TestBench] Roster: \(roster.count) person(s) — \(roster.map { $0.name }.joined(separator: ", "))")

        // Collect input photos.
        let inputDir = testbenchRoot.appendingPathComponent("input")
        let supportedExtensions: Set<String> = ["jpg", "jpeg", "png", "heic"]
        let allItems: [URL]
        do {
            allItems = try FileManager.default
                .contentsOfDirectory(at: inputDir, includingPropertiesForKeys: nil)
                .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            fputs("[TestBench] ERROR: could not read input/: \(error)\n", stderr)
            exit(1)
        }

        guard !allItems.isEmpty else {
            print("[TestBench] No photos found in input/. Drop some .jpg/.png/.heic files there and re-run.")
            return
        }

        // Maintain the permanent test-case registry. Hash every input photo, then
        // register (assigning numbers to any new ones) in sorted-filename order.
        let photoHashes: [(url: URL, hash: String)] = allItems.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (url, sha256Hex(data))
        }
        var registry = TestCaseRegistry.load(testbenchRoot: testbenchRoot)
        registry = registry.registering(photoHashes.map { (hash: $0.hash, photo: $0.url.lastPathComponent) })
        do {
            try registry.save(testbenchRoot: testbenchRoot)
        } catch {
            fputs("[TestBench] ERROR: could not write testcases.json: \(error)\n", stderr)
            exit(1)
        }
        let numberForHash = Dictionary(uniqueKeysWithValues: registry.cases.map { ($0.hash, $0.number) })
        let hashForURL = Dictionary(uniqueKeysWithValues: photoHashes.map { ($0.url, $0.hash) })

        // Create run output folder.
        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let runDir = testbenchRoot
            .appendingPathComponent("runs")
            .appendingPathComponent(timestamp)
        do {
            try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        } catch {
            fputs("[TestBench] ERROR: could not create run directory \(runDir.path): \(error)\n", stderr)
            exit(1)
        }

        print("[TestBench] Run: \(timestamp)")
        print("[TestBench] Processing \(allItems.count) photo(s)...")

        var manifestEntries: [ManifestEntry] = []
        // Per-test-case pipeline results, kept so the threshold sweep can join them against ground
        // truth after the batch loop. Detection + embedding run ONCE here; the sweep is pure
        // arithmetic over the recorded per-face best scores.
        var resultsByCase: [Int: (viewfinder: [FaceResult], postshutter: [FaceResult])] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        for photoURL in allItems {
            // Per-image autorelease pool. Without it, every image's CoreGraphics / CoreImage /
            // Vision / CoreML temporaries autorelease into the top-level pool and are never drained
            // during the run — and NEVER in --server mode, where RunLoop.main.run() follows and the
            // top-level pool lives for the whole process. The bench ballooned to ~27GB (which the
            // long-lived verdict server then held idle, causing OOM). Draining per image bounds the
            // footprint to one image's working set. NOTE: inside this closure, use `return` (not
            // `continue`) to skip to the next image.
            autoreleasepool {
            let photoName = photoURL.deletingPathExtension().lastPathComponent
            print("  -> \(photoURL.lastPathComponent)")

            // Hash already computed above for the registry.
            guard let hash = hashForURL[photoURL],
                  let testCaseNumber = numberForHash[hash] else {
                fputs("    [WARN] No registry entry for \(photoURL.lastPathComponent) — skipping\n", stderr)
                return
            }

            // Run viewfinder pipeline.
            let viewfinderResults: [FaceResult]
            do {
                viewfinderResults = try runViewfinderPipeline(
                    imageURL: photoURL,
                    roster: roster
                )
            } catch {
                fputs("    [WARN] Viewfinder pipeline failed: \(error)\n", stderr)
                return
            }

            // Run post-shutter pipeline.
            let postShutterResults: [FaceResult]
            do {
                postShutterResults = try runPostShutterPipeline(
                    imageURL: photoURL,
                    roster: roster
                )
            } catch {
                fputs("    [WARN] Post-shutter pipeline failed: \(error)\n", stderr)
                return
            }

            func describe(_ faces: [FaceResult]) -> String {
                guard !faces.isEmpty else { return "none" }
                return faces.map { f in
                    let label = f.decision == "recognised" ? (f.name ?? "recognised") : "stranger"
                    return "\(label)(\(String(format: "%.2f", f.score)))"
                }.joined(separator: ", ")
            }
            print("    viewfinder: \(viewfinderResults.count) face(s) [\(describe(viewfinderResults))]")
            print("    postshutter: \(postShutterResults.count) face(s) [\(describe(postShutterResults))]")

            // Keep for the post-loop threshold sweep (joined to ground truth by test-case + index).
            resultsByCase[testCaseNumber] = (viewfinderResults, postShutterResults)

            // Render annotated images.
            let viewfinderImageName = "\(photoName)_viewfinder.jpg"
            let postShutterImageName = "\(photoName)_postshutter.jpg"
            let viewfinderImageURL = runDir.appendingPathComponent(viewfinderImageName)
            let postShutterImageURL = runDir.appendingPathComponent(postShutterImageName)

            do {
                let vfImage = try renderAnnotatedImage(
                    sourceURL: photoURL,
                    faceResults: viewfinderResults,
                    label: "viewfinder"
                )
                try saveJPEG(vfImage, to: viewfinderImageURL)

                let psImage = try renderAnnotatedImage(
                    sourceURL: photoURL,
                    faceResults: postShutterResults,
                    label: "postshutter"
                )
                try saveJPEG(psImage, to: postShutterImageURL)
            } catch {
                fputs("    [WARN] Image render failed: \(error)\n", stderr)
                return
            }

            // Write JSON sidecar.
            let sidecar = PhotoSidecar(
                photo: photoURL.lastPathComponent,
                hash: hash,
                viewfinder: viewfinderResults,
                postshutter: postShutterResults
            )
            let sidecarName = "\(photoName).json"
            let sidecarURL = runDir.appendingPathComponent(sidecarName)
            do {
                let sidecarData = try encoder.encode(sidecar)
                try sidecarData.write(to: sidecarURL)
            } catch {
                fputs("    [WARN] Could not write sidecar: \(error)\n", stderr)
                return
            }

            manifestEntries.append(ManifestEntry(
                testCase: testCaseNumber,
                photo: photoURL.lastPathComponent,
                sidecarPath: sidecarName,
                viewfinderImagePath: viewfinderImageName,
                postshutterImagePath: postShutterImageName
            ))
            }  // end per-image autoreleasepool
        }

        // Write manifest.
        let manifest = Manifest(
            timestamp: timestamp,
            rosterNames: roster.map { $0.name },
            entries: manifestEntries
        )
        let manifestURL = runDir.appendingPathComponent("manifest.json")
        do {
            let data = try encoder.encode(manifest)
            try data.write(to: manifestURL)
        } catch {
            fputs("[TestBench] ERROR: could not write manifest: \(error)\n", stderr)
        }

        // Update the run index so the HTML harness can discover this run.
        updateRunIndex(testbenchRoot: testbenchRoot, timestamp: timestamp)

        // Threshold sweep (precision / recall / F1 vs ground truth). Pure arithmetic over the
        // per-face best scores already computed above — no second engine pass.
        emitThresholdSweep(runDir: runDir, resultsByCase: resultsByCase, encoder: encoder)

        print("[TestBench] Done. Output: \(runDir.path)")
    }

    // MARK: - Threshold sweep emission

    /// Joins the per-case pipeline results against the ground-truth records, runs the threshold sweep
    /// for both the still (primary) and live paths, writes `sweep.json` + `sweep.md` into the run
    /// folder, and prints the still-path table to stdout. No-op (with a friendly note) when there are
    /// no ground-truth records to score against.
    private func emitThresholdSweep(runDir: URL,
                                    resultsByCase: [Int: (viewfinder: [FaceResult], postshutter: [FaceResult])],
                                    encoder: JSONEncoder) {
        let gt = loadGroundTruth()
        guard !gt.isEmpty else {
            print("[TestBench] Sweep: no ground-truth records in ground-truth/ — skipping precision/recall.")
            return
        }

        // Build the per-path labelled-face lists by joining GT faces to pipeline results on
        // (test_case, face index). A GT face whose index no longer detects is dropped from the sweep
        // (it cannot contribute a score); CIReporter already surfaces that as a regression separately.
        func sweepFaces(_ pick: (Int) -> [FaceResult]?) -> [SweepFace] {
            var out: [SweepFace] = []
            for record in gt {
                let faces = pick(record.testCase) ?? []
                for expected in record.faces {
                    guard expected.index < faces.count else { continue }
                    let f = faces[expected.index]
                    out.append(SweepFace(
                        testCase: record.testCase,
                        index: expected.index,
                        bestScore: f.bestScore,
                        bestPerson: f.bestPerson,
                        expectedDecision: expected.expectedDecision,
                        expectedPerson: expected.expectedPerson))
                }
            }
            return out
        }

        let stillFaces = sweepFaces { resultsByCase[$0]?.postshutter }
        let liveFaces = sweepFaces { resultsByCase[$0]?.viewfinder }
        let stillReport = ThresholdSweep.run(faces: stillFaces, path: "postshutter")
        let liveReport = ThresholdSweep.run(faces: liveFaces, path: "viewfinder")

        // sweep.json — both paths, full confusion counts.
        struct SweepFile: Codable {
            let generatedAt: String
            let appThreshold: Double
            let postshutter: SweepReport
            let viewfinder: SweepReport
        }
        let file = SweepFile(generatedAt: ISO8601DateFormatter().string(from: Date()),
                             appThreshold: Matcher.defaultThreshold,
                             postshutter: stillReport,
                             viewfinder: liveReport)
        let jsonURL = runDir.appendingPathComponent("sweep.json")
        do {
            try encoder.encode(file).write(to: jsonURL)
        } catch {
            fputs("[TestBench] WARN: could not write sweep.json: \(error)\n", stderr)
        }

        // sweep.md — primary (still) table first, then live for comparison.
        var md = "# Recognition threshold sweep\n\n"
        md += "Precision/recall vs the labelled ground-truth set, swept across candidate match "
        md += "thresholds. Detection + embedding ran once; each row re-classifies the same per-face "
        md += "scores at a different threshold. The **postshutter** path is primary (it is what the "
        md += "shutter still produces); **viewfinder** is shown for comparison.\n\n"
        md += ThresholdSweep.markdownTable(stillReport)
        md += "\n"
        md += ThresholdSweep.markdownTable(liveReport)
        let mdURL = runDir.appendingPathComponent("sweep.md")
        do {
            try md.write(to: mdURL, atomically: true, encoding: .utf8)
        } catch {
            fputs("[TestBench] WARN: could not write sweep.md: \(error)\n", stderr)
        }

        // Print the primary (still) table to stdout.
        print("")
        print(ThresholdSweep.consoleTable(stillReport))
        print("")
        print("[TestBench] Sweep written: \(jsonURL.lastPathComponent), \(mdURL.lastPathComponent)")
    }

    /// Loads every ground-truth record from ground-truth/*.json (mirrors CIReporter's load).
    private func loadGroundTruth() -> [GroundTruthRecord] {
        let gtDir = testbenchRoot.appendingPathComponent("ground-truth")
        let decoder = JSONDecoder()
        guard let files = try? FileManager.default
            .contentsOfDirectory(at: gtDir, includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension == "json" && $0.lastPathComponent != ".gitkeep" })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        else { return [] }
        return files.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(GroundTruthRecord.self, from: data) else { return nil }
            return record
        }
    }
}
