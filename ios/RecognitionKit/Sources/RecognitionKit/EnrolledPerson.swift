import Foundation

/// A person enrolled locally, with their multi-angle, quality-labelled captures.
public struct EnrolledPerson: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var captures: [QualityCapture]

    public init(id: UUID = UUID(), name: String, captures: [QualityCapture]) {
        self.id = id
        self.name = name
        self.captures = captures
    }

    /// Recognition accessor: the bare embedding vectors, in capture order. Consumers that only
    /// need the math (the matcher, the bench, the clipboard export) read this instead of unpacking
    /// each `QualityCapture`. Includes BOTH the no-glasses base set and any eyewear-variant captures
    /// (Refs #92) — the matcher takes the max cosine over every embedding here, so eyewear variants
    /// directly add recall for a sometimes-glasses wearer with no threshold change.
    public var embeddings: [Embedding] { captures.map(\.embedding) }

    /// The distinct named eyewear variants this person recorded, in first-seen order (e.g.
    /// "reading glasses", "sunglasses"). The mandatory no-glasses base set carries no variant tag and
    /// is excluded here. A diagnostic / UI aggregate — recognition reads `embeddings`, never this.
    public var eyewearVariants: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for capture in captures {
            guard let v = capture.variant, !seen.contains(v) else { continue }
            seen.insert(v)
            ordered.append(v)
        }
        return ordered
    }

    /// The mean composite capture score (0...1) across this person's *scored* captures, or `nil` when
    /// none are scored. Captures carrying the `-1` unknown/legacy sentinel (a template migrated from the
    /// old unlabelled bag, or a frame Vision could not score) are excluded — they are not zeros, they are
    /// "no measurement", so folding them in would understate quality. `nil` (rather than 0) means "no
    /// score on file", which the UI renders as "--". Pure and side-effect free; a display/diagnostic
    /// aggregate, not part of recognition.
    public var averageCaptureScore: Double? {
        let scored = captures.map(\.score).filter { $0 >= 0 }
        guard !scored.isEmpty else { return nil }
        return scored.reduce(0, +) / Double(scored.count)
    }
}
