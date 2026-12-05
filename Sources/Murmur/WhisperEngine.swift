import Foundation

enum SpeechEngine: String, CaseIterable {
    case whisperTiny = "tiny"
    case whisperBase = "base"
    case whisperSmall = "small"
    case whisperTurbo = "turbo"
    case apple = "apple"

    var title: String {
        switch self {
        case .whisperTiny: return "OpenAI Whisper — tiny (fastest)"
        case .whisperBase: return "OpenAI Whisper — base"
        case .whisperSmall: return "OpenAI Whisper — small (recommended)"
        case .whisperTurbo: return "OpenAI Whisper — turbo (most accurate)"
        case .apple: return "Apple Speech (built in)"
        }
    }

    var shortTitle: String { self == .apple ? "Apple Speech" : "Whisper \(rawValue)" }
    var isWhisper: Bool { self != .apple }
}

enum WhisperError: LocalizedError {
    case notInstalled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: return "OpenAI Whisper isn't installed. Use “Install OpenAI Whisper…” in the menu."
        case .failed(let message): return message
        }
    }
}

/// Runs OpenAI Whisper (github.com/openai/whisper) in a long-lived Python process,
/// so the model is loaded once and each dictation only pays for transcription.
final class WhisperEngine {
    static let supportDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Murmur")
    static let envDir = supportDir.appendingPathComponent("whisper-env")
    static var python: URL { envDir.appendingPathComponent("bin/python") }
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    private var process: Process?
    private var stdin: FileHandle?
    private var lineReader: LineReader?
    private(set) var loadedModel: String?
    private let queue = DispatchQueue(label: "murmur.whisper")

    /// Start (or restart) the helper with the given model. Returns once the model is loaded.
    func load(model: String) async throws {
        if loadedModel == model, process?.isRunning == true { return }
        shutdown()
        guard Self.isInstalled else { throw WhisperError.notInstalled }
        guard let script = Bundle.main.url(forResource: "whisper_server", withExtension: "py") else {
            throw WhisperError.failed("whisper_server.py is missing from the app bundle.")
        }

        let p = Process()
        p.executableURL = Self.python
        p.arguments = ["-u", script.path, "--model", model]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        try p.run()

        process = p
        stdin = inPipe.fileHandleForWriting
        lineReader = LineReader(handle: outPipe.fileHandleForReading)

        let first = try await readResponse()
        if let fatal = first["fatal"] as? String {
            shutdown()
            throw WhisperError.failed(fatal)
        }
        loadedModel = model
        device = first["device"] as? String ?? "cpu"
    }

    /// Where Whisper runs: "mps" (the Mac's GPU) or "cpu".
    private(set) var device = "cpu"

    func transcribe(samples: [Float], language: String?, prompt: String?) async throws -> String {
        guard process?.isRunning == true else { throw WhisperError.failed("Whisper stopped unexpectedly.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-\(UUID().uuidString).f32")
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        var request: [String: Any] = ["audio": url.path]
        if let language { request["language"] = language }
        if let prompt, !prompt.isEmpty { request["prompt"] = prompt }
        let line = try JSONSerialization.data(withJSONObject: request) + Data("\n".utf8)
        stdin?.write(line)

        let response = try await readResponse()
        if let error = response["error"] as? String { throw WhisperError.failed("Whisper: \(error)") }
        return (response["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func shutdown() {
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        stdin = nil
        lineReader = nil
        loadedModel = nil
    }

    private func readResponse() async throws -> [String: Any] {
        guard let reader = lineReader else { throw WhisperError.failed("Whisper isn't running.") }
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                guard let line = reader.readLine() else {
                    cont.resume(throwing: WhisperError.failed("Whisper stopped unexpectedly."))
                    return
                }
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                    cont.resume(throwing: WhisperError.failed("Unexpected reply from Whisper: \(line)"))
                    return
                }
                cont.resume(returning: obj)
            }
        }
    }

    /// Creates the Python environment and installs openai-whisper with pip.
    static func install(log: @escaping (String) -> Void) async throws {
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let script = """
        set -e
        /usr/bin/python3 -m venv "\(envDir.path)"
        "\(envDir.path)/bin/pip" install -q --upgrade pip
        "\(envDir.path)/bin/pip" install -q openai-whisper
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        log("Installing OpenAI Whisper…")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in c.resume() }
        }
        if p.terminationStatus != 0 {
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw WhisperError.failed("Installing Whisper failed: \(err.suffix(300))")
        }
    }
}

/// Blocking line reader over a pipe (used on a background queue).
final class LineReader {
    private let handle: FileHandle
    private var buffer = Data()

    init(handle: FileHandle) { self.handle = handle }

    func readLine() -> String? {
        while true {
            if let range = buffer.firstRange(of: Data([0x0A])) {
                let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return String(data: lineData, encoding: .utf8)
            }
            let chunk = handle.availableData
            if chunk.isEmpty { return nil } // EOF
            buffer.append(chunk)
        }
    }
}
