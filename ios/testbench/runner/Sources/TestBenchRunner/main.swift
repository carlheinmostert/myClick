import Foundation
import Vision
import CoreImage
import CoreGraphics
import AppKit

// MARK: - Entry point

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: TestBenchRunner <testbench-root> [--server] [--ci] [--probe <photo>]\n", stderr)
    exit(1)
}

let testbenchRoot = URL(fileURLWithPath: args[1]).standardizedFileURL
let runServer = args.contains("--server")
let runCI = args.contains("--ci")
let probeIndex = args.firstIndex(of: "--probe")

if let probeIndex {
    // Read-only per-person score readout for ONE photo. Writes nothing (no run folder, no sidecar,
    // no testcases.json registration) — checked first so a diagnostic can never trigger a batch.
    guard probeIndex + 1 < args.count else {
        fputs("Usage: TestBenchRunner <testbench-root> --probe <photo-filename>\n", stderr)
        exit(1)
    }
    ProbeDiagnostic(testbenchRoot: testbenchRoot).run(photoName: args[probeIndex + 1])
} else if runCI {
    let reporter = CIReporter(testbenchRoot: testbenchRoot)
    let passed = reporter.run()
    exit(passed ? 0 : 1)
} else if runServer {
    // Run a batch pass first, then start the verdict server.
    let runner = BatchRunner(testbenchRoot: testbenchRoot)
    runner.run()
    let server = VerdictServer(testbenchRoot: testbenchRoot, port: 8081)
    server.start()
    print("Verdict server listening on http://localhost:8081 — press Ctrl-C to stop")
    RunLoop.main.run()
} else {
    let runner = BatchRunner(testbenchRoot: testbenchRoot)
    runner.run()
}
