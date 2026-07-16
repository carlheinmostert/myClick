import Foundation
import Vision
import CoreImage
import CoreGraphics
import CoreML
import AppKit

// MARK: - Entry point

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: TestBenchRunner <testbench-root> [--server] [--serve-only] [--ci] [--probe <photo>] [--inpaint] [--inpaint-dilate <px-at-512>] [--inpaint-compute all|cpugpu]\n", stderr)
    exit(1)
}

let testbenchRoot = URL(fileURLWithPath: args[1]).standardizedFileURL
let runServer = args.contains("--server")
let runCI = args.contains("--ci")
let probeIndex = args.firstIndex(of: "--probe")

/// The value following a `--flag`, if present.
func flagValue(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

// Opt-in Stage 0 inpaint stage (default OFF; normal runs unchanged).
let inpaintOptions: InpaintOptions?
if args.contains("--inpaint") {
    guard let dilatePx = Int(flagValue("--inpaint-dilate") ?? "12"), dilatePx >= 0 else {
        fputs("ERROR: --inpaint-dilate expects a non-negative integer (px at 512 scale)\n", stderr)
        exit(1)
    }
    let computeLabel = flagValue("--inpaint-compute") ?? "all"
    let computeUnits: MLComputeUnits
    switch computeLabel {
    case "all": computeUnits = .all
    case "cpugpu": computeUnits = .cpuAndGPU
    default:
        fputs("ERROR: --inpaint-compute expects 'all' or 'cpugpu' (got '\(computeLabel)')\n", stderr)
        exit(1)
    }
    inpaintOptions = InpaintOptions(dilatePx: dilatePx,
                                    computeUnitsLabel: computeLabel,
                                    computeUnits: computeUnits)
} else {
    inpaintOptions = nil
}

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
    // Normally run a fresh batch, then serve. With --serve-only, skip the batch and
    // just serve the existing runs — used to restart the server after new cases were
    // added by a separate batch (so it re-reads testcases.json) without paying for a
    // full re-run.
    if !args.contains("--serve-only") {
        let runner = BatchRunner(testbenchRoot: testbenchRoot, inpaintOptions: inpaintOptions)
        runner.run()
    }
    let server = VerdictServer(testbenchRoot: testbenchRoot, port: 8081)
    server.start()
    print("Verdict server listening on http://localhost:8081 — press Ctrl-C to stop")
    RunLoop.main.run()
} else {
    let runner = BatchRunner(testbenchRoot: testbenchRoot, inpaintOptions: inpaintOptions)
    runner.run()
}
