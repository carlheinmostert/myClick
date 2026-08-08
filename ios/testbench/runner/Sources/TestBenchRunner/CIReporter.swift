import Foundation
import RecognitionKit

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

        // Prefer the real device roster (fixtures/roster.json); the legacy single-person dev
        // embedding is only reached for if roster.json cannot serve. Same source as the batch
        // runner, and it throws rather than recognising against nobody.
        let roster: [EnrolledPerson]
        do {
            roster = try loadRoster(testbenchRoot: testbenchRoot)
        } catch {
            fputs("[CI] ERROR: \(error)\n", stderr)
            return false
        }

        var allPassed = true

        // Alignment quality check (Refs #44/#98): how many post-shutter faces took the eye-aligned
        // crop vs the square-margin FALLBACK, and which should-match faces quietly fell back (a
        // recall risk the pass/fail score alone hides).
        var alignedTotal = 0, fallbackTotal = 0, unknownAlign = 0
        var alignmentWarnings: [String] = []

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

            // Tally the alignment path across every detected post-shutter face in this photo.
            for fr in psResults {
                switch fr.eyesAligned {
                case .some(true): alignedTotal += 1
                case .some(false): fallbackTotal += 1
                case .none: unknownAlign += 1
                }
            }

            func faceMatches(_ actual: FaceResult, _ expected: GroundTruthFace) -> String? {
                if actual.decision != expected.expectedDecision {
                    return "expected=\(expected.expectedDecision) got=\(actual.decision)"
                }
                if actual.score < expected.expectedScoreMin {
                    return "score \(String(format: "%.2f", actual.score)) < \(String(format: "%.2f", expected.expectedScoreMin))"
                }
                // Case-insensitive: the recorded name is a snapshot of a display name the operator
                // can re-type on the device at any time, so "lauren" vs "Lauren" is a rename, not a
                // regression (see rosterNamesMatch).
                if expected.expectedDecision == "recognised",
                   let want = expected.expectedPerson, !rosterNamesMatch(actual.name, want) {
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

                // Quality flag: a face that SHOULD be recognised but took the unaligned fallback crop
                // is a recall risk even if it still scored above threshold today (Refs #44/#98).
                if expected.expectedDecision == "recognised",
                   idx < psResults.count, psResults[idx].eyesAligned == false {
                    alignmentWarnings.append(
                        "case \(record.testCase).\(idx + 1) (\(record.photo)): expected "
                        + "\(expected.expectedPerson ?? "match") but fell back to the UNALIGNED crop")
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

        // Alignment quality report (Refs #44/#98). Non-fatal: it surfaces a recall risk without
        // failing the run, so a genuinely-hard face can't block CI — promote to a hard gate once the
        // fallback rate is calibrated on a labelled set.
        let scored = alignedTotal + fallbackTotal
        print("")
        print("Alignment quality check (Refs #44/#98):")
        if scored > 0 {
            let pct = Int((Double(alignedTotal) / Double(scored) * 100).rounded())
            let unknownNote = unknownAlign > 0 ? ", \(unknownAlign) embed-failed/unknown" : ""
            print("  post-shutter faces eye-aligned: \(alignedTotal)/\(scored) (\(pct)%); \(fallbackTotal) fell back to the square-margin crop\(unknownNote)")
        } else {
            print("  (no post-shutter faces scored)")
        }
        if alignmentWarnings.isEmpty {
            print("  OK — no should-match face fell back to the unaligned crop.")
        } else {
            for w in alignmentWarnings { print("  QUALITY WARN: \(w)") }
            print("  \(alignmentWarnings.count) should-match face(s) on the cratering fallback path — recall risk (non-fatal).")
        }

        return allPassed
    }
}
