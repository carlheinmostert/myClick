import Foundation

// MARK: - Prose feedback models (never read by CI)

struct FeedbackFaceNote: Codable {
    let index: Int
    var note: String
}

/// One model's inpaint verdict from the harness (Stage 0).
struct InpaintModelFeedback: Codable {
    var verdict: String   // "good" | "usable" | "bad"
    var note: String?
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case verdict
        case note
        case updatedAt = "updated_at"
    }
}

struct InpaintFeedback: Codable {
    var lama: InpaintModelFeedback?
    var migan: InpaintModelFeedback?
}

struct FeedbackRecord: Codable {
    let testCase: Int
    let hash: String
    let photo: String
    var compositionNote: String
    var faces: [FeedbackFaceNote]
    var updatedAt: String
    /// Optional Stage 0 inpaint verdicts. Optional-with-default so feedback
    /// files written before the field existed still decode unchanged.
    var inpaint: InpaintFeedback? = nil

    enum CodingKeys: String, CodingKey {
        case testCase = "test_case"
        case hash
        case photo
        case compositionNote = "composition_note"
        case faces
        case updatedAt = "updated_at"
        case inpaint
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

/// POST /inpaint body from the harness (Stage 0 model verdicts).
struct InpaintVerdictRequest: Codable {
    let photoHash: String
    let model: String     // "lama" | "migan"
    let verdict: String   // "good" | "usable" | "bad"
    let note: String?

    enum CodingKeys: String, CodingKey {
        case photoHash = "photo_hash"
        case model
        case verdict
        case note
    }
}
