import Foundation

// MARK: - Prose feedback models (never read by CI)

struct FeedbackFaceNote: Codable {
    let index: Int
    var note: String
}

struct FeedbackRecord: Codable {
    let testCase: Int
    let hash: String
    let photo: String
    var compositionNote: String
    var faces: [FeedbackFaceNote]
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case testCase = "test_case"
        case hash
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
