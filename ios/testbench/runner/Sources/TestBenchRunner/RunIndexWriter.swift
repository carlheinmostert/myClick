import Foundation

// MARK: - Run index writer
//
// The HTML harness cannot list directory contents via fetch() on file:// or
// even http:// without a directory listing. The runner therefore writes
// runs/index.json after every batch pass so the harness can discover runs.

struct RunIndex: Codable {
    var runs: [String]  // ISO8601 timestamps, ascending
}

func updateRunIndex(testbenchRoot: URL, timestamp: String) {
    let runsDir = testbenchRoot.appendingPathComponent("runs")
    let indexURL = runsDir.appendingPathComponent("index.json")
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    var index: RunIndex
    if let data = try? Data(contentsOf: indexURL),
       let existing = try? decoder.decode(RunIndex.self, from: data) {
        index = existing
    } else {
        index = RunIndex(runs: [])
    }

    if !index.runs.contains(timestamp) {
        index.runs.append(timestamp)
        index.runs.sort()
    }

    if let data = try? encoder.encode(index) {
        try? data.write(to: indexURL)
    }
}
