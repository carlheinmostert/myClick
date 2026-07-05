import Foundation

// MARK: - Ground-truth verdict models

struct VerdictRequest: Codable {
    let photoHash: String
    let faceIndex: Int
    let verdict: String         // "correct" | "wrong"
    let correctedLabel: String  // "recognised" | "stranger"
    let expectedPerson: String? // roster name when correcting to a recognised face

    enum CodingKeys: String, CodingKey {
        case photoHash = "photo_hash"
        case faceIndex = "face_index"
        case verdict
        case correctedLabel = "corrected_label"
        case expectedPerson = "expected_person"
    }

}

struct GroundTruthFace: Codable {
    let index: Int
    let expectedDecision: String   // "recognised" | "stranger"
    let expectedPerson: String?    // roster name for recognised; nil for stranger
    let expectedScoreMin: Double

    enum CodingKeys: String, CodingKey {
        case index
        case expectedDecision = "expected_decision"
        case expectedPerson = "expected_person"
        case expectedScoreMin = "expected_score_min"
    }
}

/// Counts-based ground truth for a whole picture: the set of recognised people
/// expected (by roster name) plus the number of strangers, independent of which
/// box index each lands in. `confirmed` distinguishes a human-confirmed truth
/// from a machine-seeded guess.
struct GroundTruthCounts: Codable {
    var recognised: [String]
    var strangerCount: Int
    var confirmed: Bool

    enum CodingKeys: String, CodingKey {
        case recognised
        case strangerCount = "stranger_count"
        case confirmed
    }
}

struct GroundTruthRecord: Codable {
    let testCase: Int
    let hash: String
    let photo: String
    var faces: [GroundTruthFace]
    /// Counts-based expectation (optional so older files lacking it still decode,
    /// and so nil is omitted on encode).
    var expectedCounts: GroundTruthCounts?

    enum CodingKeys: String, CodingKey {
        case testCase = "test_case"
        case hash, photo, faces
        case expectedCounts = "expected_counts"
    }
}

struct CountsRequest: Codable {
    let photoHash: String
    let recognised: [String]
    let strangerCount: Int

    enum CodingKeys: String, CodingKey {
        case photoHash = "photo_hash"
        case recognised
        case strangerCount = "stranger_count"
    }
}

// MARK: - Case-level comment models
//
// A free-form discussion thread per test case (e.g. claude flags a borderline call,
// carl replies / resolves). Distinct from the structured ground-truth verdicts and
// the prose feedback notes: comments are an audit/conversation trail, never read by CI.
// Stored at comments/<number>.json.

struct CommentItem: Codable {
    let id: String
    let author: String
    let text: String
    let ts: String
    var resolved: Bool
}

struct CommentRecord: Codable {
    let testCase: Int
    let hash: String
    let photo: String
    var items: [CommentItem]

    enum CodingKeys: String, CodingKey {
        case testCase = "test_case"
        case hash, photo, items
    }
}

struct CommentAddRequest: Codable {
    let photoHash: String
    let author: String
    let text: String

    enum CodingKeys: String, CodingKey {
        case photoHash = "photo_hash"
        case author
        case text
    }
}

struct CommentResolveRequest: Codable {
    let photoHash: String
    let commentId: String
    let resolved: Bool

    enum CodingKeys: String, CodingKey {
        case photoHash = "photo_hash"
        case commentId = "comment_id"
        case resolved
    }
}

// MARK: - Verdict server
//
// Minimal HTTP server that listens on localhost:8081 and persists verdicts
// from the HTML harness to ground-truth/<number>.json.

final class VerdictServer: NSObject {
    let testbenchRoot: URL
    let port: UInt16
    private var listener: CFSocket?
    private var runLoopSource: CFRunLoopSource?

    // In-memory manifest lookup: hash -> photo filename
    // Populated by scanning all run manifests at start.
    private var hashToPhotoName: [String: String] = [:]

    // In-memory test-case lookup: hash -> permanent number (from testcases.json).
    private var hashToNumber: [String: Int] = [:]

    private let isoFormatter = ISO8601DateFormatter()

    init(testbenchRoot: URL, port: UInt16) {
        self.testbenchRoot = testbenchRoot
        self.port = port
        super.init()
        loadHashIndex()
        loadNumberIndex()
    }

    // MARK: - Hash index

    private func loadHashIndex() {
        let runsDir = testbenchRoot.appendingPathComponent("runs")
        guard let runFolders = try? FileManager.default
            .contentsOfDirectory(at: runsDir, includingPropertiesForKeys: nil)
        else { return }

        let decoder = JSONDecoder()
        for folder in runFolders {
            let manifestURL = folder.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(Manifest.self, from: data)
            else { continue }
            for entry in manifest.entries {
                let sidecarURL = folder.appendingPathComponent(entry.sidecarPath)
                guard let sidecarData = try? Data(contentsOf: sidecarURL),
                      let sidecar = try? decoder.decode(PhotoSidecar.self, from: sidecarData)
                else { continue }
                hashToPhotoName[sidecar.hash] = sidecar.photo
            }
        }
        print("[VerdictServer] Indexed \(hashToPhotoName.count) photo hash(es) from runs/")
    }

    private func loadNumberIndex() {
        let registry = TestCaseRegistry.load(testbenchRoot: testbenchRoot)
        hashToNumber = Dictionary(uniqueKeysWithValues: registry.cases.map { ($0.hash, $0.number) })
        print("[VerdictServer] Indexed \(hashToNumber.count) test-case number(s) from testcases.json")
    }

    /// Resolve a photo hash to its permanent test-case number. testcases.json is
    /// appended to by every batch run, so a server that started before a later
    /// batch would otherwise 400 every verdict on the newly-added cases ("unknown
    /// photo hash"). On a cache miss we reload the (tiny) registry once and retry,
    /// so recording verdicts never requires restarting the server after a re-run.
    private func resolveNumber(for hash: String) -> Int? {
        if let n = hashToNumber[hash] { return n }
        loadNumberIndex()
        return hashToNumber[hash]
    }

    // MARK: - HTTP server (using POSIX sockets + CFSocket)

    func start() {
        var context = CFSocketContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                     retain: nil, release: nil, copyDescription: nil)
        listener = CFSocketCreate(
            kCFAllocatorDefault,
            PF_INET6,
            SOCK_STREAM,
            IPPROTO_TCP,
            CFSocketCallBackType.acceptCallBack.rawValue,
            { socket, callbackType, address, data, info in
                guard callbackType == .acceptCallBack,
                      let data = data,
                      let info = info
                else { return }
                let server = Unmanaged<VerdictServer>.fromOpaque(info).takeUnretainedValue()
                let nativeHandle = data.load(as: CFSocketNativeHandle.self)
                server.handleConnection(nativeHandle)
            },
            &context
        )

        guard let sock = listener else {
            fputs("[VerdictServer] ERROR: could not create socket\n", stderr)
            return
        }

        // Allow port reuse.
        var yes: Int32 = 1
        setsockopt(CFSocketGetNative(sock), SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        // Dual-stack: serve both IPv6 (::1) and IPv4-mapped (127.0.0.1) connections
        // from this single PF_INET6 listener. Without IPV6_V6ONLY = 0 the listener
        // answers only one address family, so a browser that resolves `localhost` to
        // the other family sees the server as unreachable even though it's running.
        var off: Int32 = 0
        setsockopt(CFSocketGetNative(sock), IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(port).bigEndian
        addr.sin6_addr = in6_addr()  // all-zero == in6addr_any (::)

        let addrData = withUnsafeBytes(of: &addr) { Data($0) } as CFData
        let bindResult = CFSocketSetAddress(sock, addrData)
        guard bindResult == .success else {
            fputs("[VerdictServer] ERROR: could not bind to port \(port) (result \(bindResult.rawValue))\n", stderr)
            return
        }

        runLoopSource = CFSocketCreateRunLoopSource(kCFAllocatorDefault, sock, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
    }

    // MARK: - Request handling

    /// Parse the Content-Length value (case-insensitive) from raw request headers.
    /// Returns 0 when absent (e.g. GET/OPTIONS), meaning "no body expected".
    private static func parseContentLength(_ headers: String) -> Int {
        for line in headers.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            if parts.count == 2, parts[0].lowercased() == "content-length" {
                return Int(parts[1]) ?? 0
            }
        }
        return 0
    }

    private func handleConnection(_ fd: CFSocketNativeHandle) {
        // Read the COMPLETE request before parsing. A single recv() is not enough:
        // browsers routinely send the request headers and the JSON body in separate
        // TCP segments, so one read can capture the headers with an empty body and
        // make the verdict look malformed (=> spurious 400). It also truncated any
        // request over 4 KB. Loop until the headers arrive, read Content-Length, then
        // keep reading until that many body bytes have been received.
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let separator = Data("\r\n\r\n".utf8)
        var bodyStart: Data.Index? = nil
        var contentLength = 0

        while true {
            if let start = bodyStart,
               data.distance(from: start, to: data.endIndex) >= contentLength {
                break  // headers complete and full body received
            }
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }  // peer closed or error
            data.append(contentsOf: chunk[0..<n])

            if bodyStart == nil, let sep = data.range(of: separator) {
                bodyStart = sep.upperBound
                let headerStr = String(bytes: data[data.startIndex..<sep.lowerBound], encoding: .utf8) ?? ""
                contentLength = Self.parseContentLength(headerStr)
            }
        }

        guard !data.isEmpty else { close(fd); return }
        let requestStr = String(bytes: data, encoding: .utf8) ?? ""

        // Extract the request body (after the blank line separator).
        var responseStatus = "200 OK"
        var responseBody = "{\"ok\": true}"
        var responseHeaders = "Content-Type: application/json\r\nAccess-Control-Allow-Origin: *"

        if requestStr.hasPrefix("OPTIONS") {
            // CORS preflight
            responseHeaders += "\r\nAccess-Control-Allow-Methods: POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type"
            send200(fd, status: "204 No Content", headers: responseHeaders, body: "")
            close(fd)
            return
        }

        if requestStr.hasPrefix("POST /verdict") {
            if let bodyRange = requestStr.range(of: "\r\n\r\n"),
               let bodyData = requestStr[bodyRange.upperBound...].data(using: .utf8) {
                do {
                    let verdict = try JSONDecoder().decode(VerdictRequest.self, from: bodyData)
                    try persistVerdict(verdict)
                } catch {
                    responseStatus = "400 Bad Request"
                    responseBody = "{\"error\": \"\(error.localizedDescription)\"}"
                }
            } else {
                responseStatus = "400 Bad Request"
                responseBody = "{\"error\": \"could not parse body\"}"
            }
        } else if requestStr.hasPrefix("POST /note") {
            if let bodyRange = requestStr.range(of: "\r\n\r\n"),
               let bodyData = requestStr[bodyRange.upperBound...].data(using: .utf8) {
                do {
                    let noteReq = try JSONDecoder().decode(NoteRequest.self, from: bodyData)
                    try persistNote(noteReq)
                } catch {
                    responseStatus = "400 Bad Request"
                    responseBody = "{\"error\": \"\(error.localizedDescription)\"}"
                }
            } else {
                responseStatus = "400 Bad Request"
                responseBody = "{\"error\": \"could not parse body\"}"
            }
        } else if requestStr.hasPrefix("POST /inpaint") {
            if let bodyRange = requestStr.range(of: "\r\n\r\n"),
               let bodyData = requestStr[bodyRange.upperBound...].data(using: .utf8) {
                do {
                    let inpaintReq = try JSONDecoder().decode(InpaintVerdictRequest.self, from: bodyData)
                    try persistInpaintVerdict(inpaintReq)
                } catch {
                    responseStatus = "400 Bad Request"
                    responseBody = "{\"error\": \"\(error.localizedDescription)\"}"
                }
            } else {
                responseStatus = "400 Bad Request"
                responseBody = "{\"error\": \"could not parse body\"}"
            }
        } else if requestStr.hasPrefix("POST /counts") {
            if let bodyRange = requestStr.range(of: "\r\n\r\n"),
               let bodyData = requestStr[bodyRange.upperBound...].data(using: .utf8) {
                do {
                    let countsReq = try JSONDecoder().decode(CountsRequest.self, from: bodyData)
                    try persistCounts(countsReq)
                } catch {
                    responseStatus = "400 Bad Request"
                    responseBody = "{\"error\": \"\(error.localizedDescription)\"}"
                }
            } else {
                responseStatus = "400 Bad Request"
                responseBody = "{\"error\": \"could not parse body\"}"
            }
        } else if requestStr.hasPrefix("POST /comment/resolve") {
            // Longer path FIRST so it matches before the bare "POST /comment" prefix below.
            if let bodyRange = requestStr.range(of: "\r\n\r\n"),
               let bodyData = requestStr[bodyRange.upperBound...].data(using: .utf8) {
                do {
                    let resolveReq = try JSONDecoder().decode(CommentResolveRequest.self, from: bodyData)
                    try persistCommentResolve(resolveReq)
                } catch {
                    responseStatus = "400 Bad Request"
                    responseBody = "{\"error\": \"\(error.localizedDescription)\"}"
                }
            } else {
                responseStatus = "400 Bad Request"
                responseBody = "{\"error\": \"could not parse body\"}"
            }
        } else if requestStr.hasPrefix("POST /comment") {
            if let bodyRange = requestStr.range(of: "\r\n\r\n"),
               let bodyData = requestStr[bodyRange.upperBound...].data(using: .utf8) {
                do {
                    let addReq = try JSONDecoder().decode(CommentAddRequest.self, from: bodyData)
                    try persistCommentAdd(addReq)
                } catch {
                    responseStatus = "400 Bad Request"
                    responseBody = "{\"error\": \"\(error.localizedDescription)\"}"
                }
            } else {
                responseStatus = "400 Bad Request"
                responseBody = "{\"error\": \"could not parse body\"}"
            }
        } else {
            responseStatus = "404 Not Found"
            responseBody = "{\"error\": \"not found\"}"
        }

        send200(fd, status: responseStatus, headers: responseHeaders, body: responseBody)
        close(fd)
    }

    private func send200(
        _ fd: CFSocketNativeHandle,
        status: String,
        headers: String,
        body: String
    ) {
        let bodyBytes = body.utf8
        let response = "HTTP/1.1 \(status)\r\n\(headers)\r\nContent-Length: \(bodyBytes.count)\r\n\r\n\(body)"
        response.withCString { ptr in
            _ = send(fd, ptr, strlen(ptr), 0)
        }
    }

    // MARK: - Persistence

    private func persistVerdict(_ verdict: VerdictRequest) throws {
        let gtDir = testbenchRoot.appendingPathComponent("ground-truth")
        try FileManager.default.createDirectory(at: gtDir, withIntermediateDirectories: true)

        guard let number = resolveNumber(for: verdict.photoHash) else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json) — run a batch, then restart the server"])
        }

        let recordURL = gtDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // Load existing record or create a new one.
        var record: GroundTruthRecord
        if let existing = try? Data(contentsOf: recordURL),
           let decoded = try? decoder.decode(GroundTruthRecord.self, from: existing) {
            record = decoded
        } else {
            let photoName = hashToPhotoName[verdict.photoHash] ?? "unknown"
            record = GroundTruthRecord(testCase: number, hash: verdict.photoHash, photo: photoName, faces: [], expectedCounts: nil)
        }

        // The expected decision is the label the harness sends: on "approve" it's
        // the pipeline's own decision, on "correct" it's the opposite the user
        // picked. Either way it arrives as corrected_label.
        let expectedDecision = verdict.correctedLabel

        // The named person is only meaningful for a recognised face.
        let expectedPerson = expectedDecision == "recognised" ? verdict.expectedPerson : nil

        // Upsert the face entry. Floor the score by the EXPECTED DECISION, not by
        // whether the verdict was "approve": a recognised face must stay above the
        // threshold; a stranger has no lower bound (it only has to read as a
        // stranger). Keying the floor to "approve" made every approved stranger
        // fail CI, because a stranger can never score >= the threshold.
        let faceEntry = GroundTruthFace(
            index: verdict.faceIndex,
            expectedDecision: expectedDecision,
            expectedPerson: expectedPerson,
            expectedScoreMin: expectedDecision == "recognised" ? RECOGNITION_THRESHOLD : 0.0
        )
        if let idx = record.faces.firstIndex(where: { $0.index == verdict.faceIndex }) {
            record.faces[idx] = faceEntry
        } else {
            record.faces.append(faceEntry)
        }
        record.faces.sort { $0.index < $1.index }

        let data = try encoder.encode(record)
        try data.write(to: recordURL)
        print("[VerdictServer] Persisted verdict for case \(number) face[\(verdict.faceIndex)]")
    }

    private func persistCounts(_ req: CountsRequest) throws {
        let gtDir = testbenchRoot.appendingPathComponent("ground-truth")
        try FileManager.default.createDirectory(at: gtDir, withIntermediateDirectories: true)

        guard let number = resolveNumber(for: req.photoHash) else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json) — run a batch, then restart the server"])
        }

        let recordURL = gtDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // Load existing record (preserving its faces[]) or create a new one.
        var record: GroundTruthRecord
        if let existing = try? Data(contentsOf: recordURL),
           let decoded = try? decoder.decode(GroundTruthRecord.self, from: existing) {
            record = decoded
        } else {
            let photoName = hashToPhotoName[req.photoHash] ?? "unknown"
            record = GroundTruthRecord(testCase: number, hash: req.photoHash, photo: photoName, faces: [], expectedCounts: nil)
        }

        // A human-submitted counts verdict is always confirmed.
        record.expectedCounts = GroundTruthCounts(recognised: req.recognised,
                                                  strangerCount: req.strangerCount,
                                                  confirmed: true)

        let data = try encoder.encode(record)
        try data.write(to: recordURL)
        print("[VerdictServer] Persisted counts for case \(number): recognised=\(req.recognised) strangers=\(req.strangerCount)")
    }

    private func persistNote(_ req: NoteRequest) throws {
        let fbDir = testbenchRoot.appendingPathComponent("feedback")
        try FileManager.default.createDirectory(at: fbDir, withIntermediateDirectories: true)

        guard let number = resolveNumber(for: req.photoHash) else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json) — run a batch, then restart the server"])
        }

        let url = fbDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        var record: FeedbackRecord
        if let existing = try? Data(contentsOf: url),
           let decoded = try? decoder.decode(FeedbackRecord.self, from: existing) {
            record = decoded
        } else {
            let photoName = hashToPhotoName[req.photoHash] ?? "unknown"
            record = FeedbackRecord(testCase: number, hash: req.photoHash, photo: photoName,
                                    compositionNote: "", faces: [], updatedAt: "")
        }

        if let faceIndex = req.faceIndex {
            if let i = record.faces.firstIndex(where: { $0.index == faceIndex }) {
                record.faces[i].note = req.note
            } else {
                record.faces.append(FeedbackFaceNote(index: faceIndex, note: req.note))
            }
            record.faces.sort { $0.index < $1.index }
        } else {
            record.compositionNote = req.note
        }
        record.updatedAt = isoFormatter.string(from: Date())

        let data = try encoder.encode(record)
        try data.write(to: url)
        print("[VerdictServer] Persisted note for case \(number) \(req.faceIndex.map { "face[\($0)]" } ?? "composition")")
    }

    /// Persists a Stage 0 inpaint model verdict into feedback/<case>.json under
    /// the optional `inpaint` key ({lama:{...}, migan:{...}}).
    private func persistInpaintVerdict(_ req: InpaintVerdictRequest) throws {
        guard req.model == "lama" || req.model == "migan" else {
            throw NSError(domain: "VerdictServer", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "model must be 'lama' or 'migan' (got '\(req.model)')"])
        }
        guard ["good", "usable", "bad"].contains(req.verdict) else {
            throw NSError(domain: "VerdictServer", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "verdict must be 'good', 'usable', or 'bad' (got '\(req.verdict)')"])
        }

        let fbDir = testbenchRoot.appendingPathComponent("feedback")
        try FileManager.default.createDirectory(at: fbDir, withIntermediateDirectories: true)

        guard let number = resolveNumber(for: req.photoHash) else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json) — run a batch, then restart the server"])
        }

        let url = fbDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        var record: FeedbackRecord
        if let existing = try? Data(contentsOf: url),
           let decoded = try? decoder.decode(FeedbackRecord.self, from: existing) {
            record = decoded
        } else {
            let photoName = hashToPhotoName[req.photoHash] ?? "unknown"
            record = FeedbackRecord(testCase: number, hash: req.photoHash, photo: photoName,
                                    compositionNote: "", faces: [], updatedAt: "")
        }

        var inpaint = record.inpaint ?? InpaintFeedback(lama: nil, migan: nil)
        let entry = InpaintModelFeedback(verdict: req.verdict, note: req.note,
                                         updatedAt: isoFormatter.string(from: Date()))
        if req.model == "lama" { inpaint.lama = entry } else { inpaint.migan = entry }
        record.inpaint = inpaint
        record.updatedAt = isoFormatter.string(from: Date())

        let data = try encoder.encode(record)
        try data.write(to: url)
        print("[VerdictServer] Persisted inpaint verdict for case \(number) \(req.model)=\(req.verdict)")
    }

    // MARK: - Comments

    private func persistCommentAdd(_ req: CommentAddRequest) throws {
        let commentsDir = testbenchRoot.appendingPathComponent("comments")
        try FileManager.default.createDirectory(at: commentsDir, withIntermediateDirectories: true)

        guard let number = resolveNumber(for: req.photoHash) else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json) — run a batch, then restart the server"])
        }

        let url = commentsDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        var record: CommentRecord
        if let existing = try? Data(contentsOf: url),
           let decoded = try? decoder.decode(CommentRecord.self, from: existing) {
            record = decoded
        } else {
            let photoName = hashToPhotoName[req.photoHash] ?? "unknown"
            record = CommentRecord(testCase: number, hash: req.photoHash, photo: photoName, items: [])
        }

        let ts = isoFormatter.string(from: Date())
        // Simple unique id: sequence number within the thread + a short timestamp suffix.
        let id = "c\(record.items.count + 1)-\(ts)"
        record.items.append(CommentItem(id: id, author: req.author, text: req.text, ts: ts, resolved: false))

        let data = try encoder.encode(record)
        try data.write(to: url)
        print("[VerdictServer] Persisted comment \(id) for case \(number) by \(req.author)")
    }

    private func persistCommentResolve(_ req: CommentResolveRequest) throws {
        let commentsDir = testbenchRoot.appendingPathComponent("comments")

        guard let number = resolveNumber(for: req.photoHash) else {
            throw NSError(domain: "VerdictServer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown photo hash (not in testcases.json) — run a batch, then restart the server"])
        }

        let url = commentsDir.appendingPathComponent("\(number).json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        guard let existing = try? Data(contentsOf: url),
              var record = try? decoder.decode(CommentRecord.self, from: existing) else {
            throw NSError(domain: "VerdictServer", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "no comments file for case \(number)"])
        }

        guard let idx = record.items.firstIndex(where: { $0.id == req.commentId }) else {
            throw NSError(domain: "VerdictServer", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "comment id \(req.commentId) not found in case \(number)"])
        }
        record.items[idx].resolved = req.resolved

        let data = try encoder.encode(record)
        try data.write(to: url)
        print("[VerdictServer] Set comment \(req.commentId) resolved=\(req.resolved) for case \(number)")
    }
}
