import Foundation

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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        for photoURL in allItems {
            let photoName = photoURL.deletingPathExtension().lastPathComponent
            print("  -> \(photoURL.lastPathComponent)")

            // Hash already computed above for the registry.
            guard let hash = hashForURL[photoURL],
                  let testCaseNumber = numberForHash[hash] else {
                fputs("    [WARN] No registry entry for \(photoURL.lastPathComponent) — skipping\n", stderr)
                continue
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
                continue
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
                continue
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
                continue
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
                continue
            }

            manifestEntries.append(ManifestEntry(
                testCase: testCaseNumber,
                photo: photoURL.lastPathComponent,
                sidecarPath: sidecarName,
                viewfinderImagePath: viewfinderImageName,
                postshutterImagePath: postShutterImageName
            ))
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

        print("[TestBench] Done. Output: \(runDir.path)")
    }
}
