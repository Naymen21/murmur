import AVFoundation
import Speech

enum TranscriberError: LocalizedError {
    case unsupportedLocale
    case noMicrophone
    case noAudioFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale: return "Your system language isn't supported by on-device transcription."
        case .noMicrophone: return "No microphone input is available."
        case .noAudioFormat: return "Couldn't find a compatible audio format."
        }
    }
}

/// Streams microphone audio into Apple's on-device SpeechAnalyzer while recording,
/// so the final transcript is ready almost instantly when you stop.
final class LiveTranscriber {
    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<String, Error>?
    private(set) var locale: Locale?

    /// When recording for Whisper: 16 kHz mono float samples captured so far.
    private var samples: [Float] = []
    private let samplesLock = NSLock()
    private var recordOnly = false

    /// Called (on the main thread) with an input level from 0...1 while recording.
    var onLevel: ((Float) -> Void)?

    /// Resolve the locale and make sure the speech model is downloaded.
    func prepare() async throws {
        var resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        if resolved == nil {
            resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        }
        guard let loc = resolved else { throw TranscriberError.unsupportedLocale }
        locale = loc
        let probe = SpeechTranscriber(locale: loc, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            try await request.downloadAndInstall()
        }
    }

    /// Record audio only (for Whisper). Call `stopRecording()` to get the samples.
    func startRecordingOnly() throws {
        recordOnly = true
        samplesLock.lock(); samples.removeAll(keepingCapacity: true); samplesLock.unlock()
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else {
            throw TranscriberError.noAudioFormat
        }
        try startAudio(to: target) { [weak self] buffer in
            guard let self, let data = buffer.floatChannelData?[0] else { return }
            let chunk = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
            self.samplesLock.lock(); self.samples.append(contentsOf: chunk); self.samplesLock.unlock()
        }
    }

    /// Stop a record-only session and return 16 kHz mono samples.
    func stopRecording() -> [Float] {
        stopAudio()
        recordOnly = false
        samplesLock.lock(); defer { samplesLock.unlock() }
        let out = samples
        samples.removeAll()
        return out
    }

    /// Stream audio into Apple's on-device speech model.
    func start() async throws {
        recordOnly = false
        if locale == nil { try await prepare() }
        guard let locale else { throw TranscriberError.unsupportedLocale }

        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriberError.noAudioFormat
        }
        try await analyzer.prepareToAnalyze(in: analyzerFormat)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.continuation = continuation
        self.analyzer = analyzer

        resultsTask = Task {
            var segments: [String] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { segments.append(text) }
            }
            return segments.joined(separator: " ")
        }

        try await analyzer.start(inputSequence: stream)

        try startAudio(to: analyzerFormat) { buffer in
            continuation.yield(AnalyzerInput(buffer: buffer))
        }
    }

    /// Taps the microphone, reports levels, converts to `format` and hands each buffer to `sink`.
    private func startAudio(to format: AVAudioFormat, sink: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw TranscriberError.noMicrophone
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw TranscriberError.noAudioFormat
        }
        let ratio = format.sampleRate / inputFormat.sampleRate
        let levelHandler = onLevel

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            if let levelHandler, let data = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<n { sum += data[i] * data[i] }
                let rms = n > 0 ? sqrt(sum / Float(n)) : 0
                let level = min(1, rms * 12)
                DispatchQueue.main.async { levelHandler(level) }
            }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 { sink(out) }
        }

        engine.prepare()
        try engine.start()
    }

    /// Stop recording and return the final transcript.
    func stop() async throws -> String {
        stopAudio()
        continuation?.finish()
        continuation = nil
        try await analyzer?.finalizeAndFinishThroughEndOfInput()
        let text = try await resultsTask?.value ?? ""
        analyzer = nil
        resultsTask = nil
        return text
    }

    func cancel() async {
        stopAudio()
        if recordOnly { _ = stopRecording() }
        continuation?.finish()
        continuation = nil
        await analyzer?.cancelAndFinishNow()
        resultsTask?.cancel()
        analyzer = nil
        resultsTask = nil
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }
}
