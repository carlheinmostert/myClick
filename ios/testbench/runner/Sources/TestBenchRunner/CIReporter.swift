import Foundation

// MARK: - CI regression reporter

final class CIReporter {
    let testbenchRoot: URL

    init(testbenchRoot: URL) {
        self.testbenchRoot = testbenchRoot
    }

    /// Returns true if all ground-truth checks pass.
    func run() -> Bool {
        let gtDir = testbenchRoot.appendingPathComponent("ground-truth")
        let decoder = JSONDecoder()

        let gtFiles: [URL]
        do {
            gtFiles = try FileManager.default
                .contentsOfDirectory(at: gtDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" && $0.lastPathComponent != ".gitkeep" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            print("[CI] No ground-truth records found in ground-truth/ — nothing to check.")
            return true
        }

        guard !gtFiles.isEmpty else {
            print("[CI] No ground-truth records — nothing to check.")
            return true
        }

        // Load dev embedding (fallback roster source when roster.json is absent).
        let devEmbedding: DevEmbedding
        do {
            devEmbedding = try DevEmbedding(testbenchRoot: testbenchRoot)
        } catch {
            fputs("[CI] ERROR: could not load fixtures/embedding.json: \(error)\n", stderr)
            return false
        }

        // Prefer the real device roster (fixtures/roster.json); fall back to the
        // single-person dev roster. Same source as the batch runner.
        let roster = loadRoster(testbenchRoot: testbenchRoot, devEmbedding: devEmbedding)

        var allPassed = true

        for gtURL in gtFiles {
            guard let data = try? Data(contentsOf: gtURL),
                  let record = try? decoder.decode(GroundTruthRecord.self, from: data)
            else {
                fputs("[CI] WARN: could not parse \(gtURL.lastPathComponent) — skipping\n", stderr)
                continue
            }

            // Find the source photo in input/.
            let photoURL = testbenchRoot
                .appendingPathComponent("input")
                .appendingPathComponent(record.photo)
            guard FileManager.default.fileExists(atPath: photoURL.path) else {
                fputs("[CI] WARN: photo '\(record.photo)' not in input/ — skipping \(record.hash)\n", stderr)
                continue
            }

            var viewfinderPass = 0, viewfinderTotal = 0
            var postShutterPass = 0, postShutterTotal = 0
            var failMessages: [String] = []

            let vfResults: [FaceResult]
            let psResults: [FaceResult]
            do {
                vfResults = try runViewfinderPipeline(imageURL: photoURL, roster: roster)
                psResults = try runPostShutterPipeline(imageURL: photoURL, roster: roster)
            } catch {
                fputs("[CI] ERROR running pipeline for \(record.photo): \(error)\n", stderr)
                allPassed = false
                continue
            }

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

            for expected in record.faces {
                let idx = expected.index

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
            }

            if failMessages.isEmpty {
                print("PASS: case \(record.testCase) (\(record.photo)) viewfinder: \(viewfinderPass)/\(viewfinderTotal), postshutter: \(postShutterPass)/\(postShutterTotal)")
            } else {
                for msg in failMessages {
                    print("FAIL: \(msg)")
                }
                allPassed = false
            }
        }

        return allPassed
    }
}
