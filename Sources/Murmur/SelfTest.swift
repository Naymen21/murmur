import AppKit
import AVFoundation
import Speech

/// `Murmur --test <audio-file>` transcribes a file and prints raw + cleaned text (for debugging).
enum SelfTest {
    /// `Murmur --test-whisper <audio-file> [model]`: runs the app's Whisper path on a file.
    static func runWhisper(path: String, model: String) async {
        do {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
            let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: src)
            let conv = AVAudioConverter(from: file.processingFormat, to: target)!
            let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(file.length) * 16000 / file.processingFormat.sampleRate) + 1024)!
            var fed = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, st in if fed { st.pointee = .endOfStream; return nil }; fed = true; st.pointee = .haveData; return src }
            let samples = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
            let engine = WhisperEngine()
            var t = Date()
            try await engine.load(model: model)
            print("LOAD:    \(String(format: "%.1f", Date().timeIntervalSince(t)))s (\(model) on \(engine.device))")
            var raw = ""
            for run in 1...3 {
                t = Date()
                raw = try await engine.transcribe(samples: samples, language: "en", prompt: nil)
                print("WHISPER run \(run): \(String(format: "%.2f", Date().timeIntervalSince(t)))s (\(String(format: "%.1f", Double(samples.count) / 16000))s of audio)")
            }
            print("TEXT:    \(raw)")
            for run in 1...2 {
                t = Date()
                if run == 2 { Cleaner.prewarm(style: .clean, vocabulary: []); try? await Task.sleep(for: .seconds(1)) }
                let cleaned = await Cleaner.clean(raw, style: .clean, vocabulary: [], punctuated: true)
                print("CLEANUP run \(run)\(run == 2 ? " (prewarmed)" : ""): \(String(format: "%.2f", Date().timeIntervalSince(t)))s -> \(cleaned)")
            }
            engine.shutdown()
        } catch {
            print("ERROR: \(error.localizedDescription)")
        }
    }

    static func run(path: String) async {
        do {
            let t = LiveTranscriber()
            try await t.prepare()
            guard let locale = t.locale else { return }
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let collect = Task { () -> String in
                var parts: [String] = []
                for try await r in transcriber.results { parts.append(String(r.text.characters).trimmingCharacters(in: .whitespaces)) }
                return parts.joined(separator: " ")
            }
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let raw = try await collect.value
            print("RAW:     \(raw)")
            print("ENGINE:  \(Cleaner.aiStatus)")
            print("CLEANED: \(await Cleaner.clean(raw, style: .clean, vocabulary: []))")
        } catch {
            print("ERROR: \(error)")
        }
    }
}

import Carbon.HIToolbox

extension SelfTest {
    /// Prints what the shortcut checker says about common and unusual shortcuts.
    static func runShortcuts() {
        let c = UInt32(cmdKey), o = UInt32(optionKey), ct = UInt32(controlKey), sh = UInt32(shiftKey)
        var cases: [Shortcut] = []
        func add(_ key: Int, _ mods: UInt32) { cases.append(Shortcut(keyCode: UInt32(key), modifiers: mods)) }
        add(kVK_Space, c); add(kVK_ANSI_C, c); add(kVK_ANSI_4, c | sh); add(kVK_ANSI_Z, c | sh)
        add(kVK_ANSI_E, o); add(kVK_ANSI_A, ct); add(kVK_ANSI_K, 0); add(kVK_Escape, 0)
        add(kVK_UpArrow, ct); add(kVK_Space, ct); add(kVK_F5, 0); add(kVK_F13, 0)
        add(kVK_ANSI_Q, c | ct); add(kVK_Escape, c | o); add(kVK_Space, o); add(kVK_ANSI_M, ct | o)
        add(kVK_ANSI_K, ct | sh); add(kVK_ANSI_N, c | sh); add(kVK_ANSI_L, c | sh); add(kVK_ANSI_R, c | o)
        let sem = DispatchSemaphore(value: 0)
        Task {
            for s in cases {
                let why = await ShortcutChecker.check(s)
                print(s.title.padding(toLength: 10, withPad: " ", startingAt: 0), why.map { "TAKEN  \($0)" } ?? "free")
            }
            print("macOS shortcuts on:", ShortcutChecker.systemShortcuts().count, "· accessibility:", AXIsProcessTrusted())
            sem.signal()
        }
        sem.wait()
    }
}

extension SelfTest {
    /// Feeds made-up key events to the double-press detector and checks what it reports.
    @MainActor static func runDoubleTap() -> Bool {
        let d = DoubleTapDetector()
        var log: [Bool] = []
        d.onPress = { log.append($0) }
        d.key = .globe
        let fn = kVK_Function
        let t0 = Date()
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        func down(_ s: Double, _ extra: NSEvent.ModifierFlags = []) { d.handle(keyCode: fn, flags: [.function, extra], isKeyDown: false, at: at(s)) }
        func up(_ s: Double, _ extra: NSEvent.ModifierFlags = []) { d.handle(keyCode: fn, flags: extra, isKeyDown: false, at: at(s)) }
        var ok = true
        func expect(_ name: String, _ want: [Bool]) {
            let pass = log == want
            ok = ok && pass
            print(pass ? "PASS" : "FAIL", name, pass ? "" : "got \(log), want \(want)")
            log = []
        }
        down(0); up(0.08); down(0.2); up(0.3)
        expect("quick double press toggles", [true, false])
        down(10); up(10.1); down(10.7); up(10.8)
        expect("presses too far apart do nothing", [])
        down(20); up(20.1); d.handle(keyCode: kVK_ANSI_C, flags: [], isKeyDown: true, at: at(20.15)); down(20.2); up(20.3)
        expect("typing between presses cancels", [])
        down(30); up(31)
        expect("one long hold does nothing", [])
        down(40, .shift); up(40.1, .shift); down(40.2, .shift); up(40.3, .shift)
        expect("with ⇧ held does nothing", [])
        down(50); up(50.1); down(50.2); up(52)
        expect("hold the second press to talk", [true, false])
        d.key = .rightCommand
        d.handle(keyCode: kVK_Command, flags: .command, isKeyDown: false, at: at(60)); d.handle(keyCode: kVK_Command, flags: [], isKeyDown: false, at: at(60.1))
        d.handle(keyCode: kVK_Command, flags: .command, isKeyDown: false, at: at(60.2)); d.handle(keyCode: kVK_Command, flags: [], isKeyDown: false, at: at(60.3))
        expect("left ⌘ doesn't count as right ⌘", [])
        d.handle(keyCode: kVK_RightCommand, flags: .command, isKeyDown: false, at: at(70)); d.handle(keyCode: kVK_RightCommand, flags: [], isKeyDown: false, at: at(70.1))
        d.handle(keyCode: kVK_RightCommand, flags: .command, isKeyDown: false, at: at(70.2)); d.handle(keyCode: kVK_RightCommand, flags: [], isKeyDown: false, at: at(70.3))
        expect("right ⌘ double press", [true, false])
        return ok
    }
}
