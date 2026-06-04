import Foundation

// MARK: - Ground-truth verdict models

struct VerdictRequest: Codable {
    let photoHash: String
    let faceIndex: Int
    let verdict: String         // "correct" | "wrong"
    let correctedLabel: String  // "recognised" | "stranger"

    enum CodingKeys: String, CodingKey {
        case photoHash = "photo_hash"
        case faceIndex = "face_index"
        case verdict
        case correctedLabel = "corrected_label"
    }
}

struct GroundTruthFace: Codable {
    let index: Int
    let expectedDecision: String  // "recognised" | "stranger"
    let expectedScoreMin: Double

    enum CodingKeys: String, CodingKey {
        case index
        case expectedDecision = "expected_decision"
        case expectedScoreMin = "expected_score_min"
    }
}

struct GroundTruthRecord: Codable {
    let hash: String
    let photo: String
    var faces: [GroundTruthFace]
}

// MARK: - Verdict server
//
// Minimal HTTP server that listens on localhost:8081 and persists verdicts
// from the HTML harness to ground-truth/<photo_hash>.json.

final class VerdictServer: NSObject {
    let testbenchRoot: URL
    let port: UInt16
    private var listener: CFSocket?
    private var runLoopSource: CFRunLoopSource?

    // In-memory manifest lookup: hash -> photo filename
    // Populated by scanning all run manifests at start.
    private var hashToPhotoName: [String: String] = [:]

    init(testbenchRoot: URL, port: UInt16) {
        self.testbenchRoot = testbenchRoot
        self.port = port
        super.init()
        loadHashIndex()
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

    // MARK: - HTTP server (using POSIX sockets + CFSocket)

    func start() {
        var context = CFSocketContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                     retain: nil, release: nil, copyDescription: nil)
        listener = CFSocketCreate(
            kCFAllocatorDefault,
            PF_INET,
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

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        addr.sin_zero = (0, 0, 0, 0, 0, 0, 0, 0)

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

    private func handleConnection(_ fd: CFSocketNativeHandle) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let bytesRead = recv(fd, &buffer, buffer.count - 1, 0)
        guard bytesRead > 0 else { close(fd); return }
        let requestStr = String(bytes: buffer.prefix(bytesRead), encoding: .utf8) ?? ""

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

        let recordURL = gtDir.appendingPathComponent("\(verdict.photoHash).json")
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
            record = GroundTruthRecord(hash: verdict.photoHash, photo: photoName, faces: [])
        }

        // The expected decision is the label the harness sends: on "approve" it's
        // the pipeline's own decision, on "correct" it's the opposite the user
        // picked. Either way it arrives as corrected_label.
        let expectedDecision = verdict.correctedLabel

        // Upsert the face entry. Floor the score by the EXPECTED DECISION, not by
        // whether the verdict was "approve": a recognised face must stay above the
        // threshold; a stranger has no lower bound (it only has to read as a
        // stranger). Keying the floor to "approve" made every approved stranger
        // fail CI, because a stranger can never score >= the threshold.
        let faceEntry = GroundTruthFace(
            index: verdict.faceIndex,
            expectedDecision: expectedDecision,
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
        print("[VerdictServer] Persisted verdict for \(verdict.photoHash) face[\(verdict.faceIndex)]")
    }
}
