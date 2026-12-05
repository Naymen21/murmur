import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum State { case idle, preparing, recording, processing }

    private let store = Store.shared
    private var statusItem: NSStatusItem!
    private let hud = HUDController()
    private let mainWindow = MainWindowController()
    private let transcriber = LiveTranscriber()
    private let whisper = WhisperEngine()
    private var whisperLoad: Task<Void, Error>?
    private var state: State = .idle
    private var pressStartedRecordingAt: Date?
    private var stopRequestedWhilePreparing = false
    private var recordingStartedAt = Date()
    private var targetApp = ""
    private var lastExternalApp = ""
    private var appleModelReady = false
    private var bag = Set<AnyCancellable>()

    private let toggleHotKeyID: UInt32 = 1
    private let doubleTap = DoubleTapDetector()
    private let cancelHotKeyID: UInt32 = 2

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon("waveform")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        registerHotKey()
        transcriber.onLevel = { [weak self] level in self?.hud.model.push(level: level) }
        hud.model.hotKeyTitle = store.hotKey.title
        hud.model.doubleTapTitle = store.doubleTapKey.shortTitle
        doubleTap.onPress = { [weak self] pressed in self?.hotKey(pressed: pressed) }
        doubleTap.key = store.doubleTapKey
        doubleTap.start()
        store.$doubleTapKey.dropFirst().sink { [weak self] key in
            self?.doubleTap.key = key
            self?.hud.model.doubleTapTitle = key.shortTitle
        }.store(in: &bag)
        hud.model.onTap = { [weak self] in self?.toggleFromMenu() }
        hud.pillEnabled = store.showPill
        hud.showIdle()
        store.$showPill.dropFirst().sink { [weak self] on in self?.hud.pillEnabled = on }.store(in: &bag)
        hud.position = store.pillPosition
        hud.onMoved = { [weak self] p in self?.store.pillPosition = p }
        store.$pillPosition.dropFirst().removeDuplicates().sink { [weak self] p in self?.hud.position = p }.store(in: &bag)
        AVCaptureDevice.requestAccess(for: .audio) { _ in }

        // Remember which app you were in, so transcripts say where they were pasted.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier, let name = app.localizedName else { return }
            MainActor.assumeIsolated { self?.lastExternalApp = name }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.hasAccessibility = Paster.hasAccessibility }
        }

        store.$engine.dropFirst().sink { [weak self] engine in
            guard let self else { return }
            if engine.isWhisper { Task { try? await self.ensureWhisperLoaded(engine) } } else { self.whisper.shutdown(); self.store.engineStatus = nil }
        }.store(in: &bag)
        store.$hotKey.dropFirst().sink { [weak self] s in
            self?.hud.model.hotKeyTitle = s.title
            DispatchQueue.main.async { self?.registerHotKey() }
        }.store(in: &bag)

        Task { await prepareEngines() }
        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { whisper.shutdown() }

    private func showMainWindow() {
        mainWindow.show(store: store, actions: AppActions(
            startDictation: { [weak self] in self?.startFromWindow() },
            pasteAgain: { [weak self] t in self?.pasteAgain(t) },
            openAccessibility: { [weak self] in self?.openAccessibility() },
            installWhisper: { [weak self] in self?.installWhisper() },
            pauseHotKey: { [weak self] paused in
                // While you record a new shortcut, let the old one through so it can be captured.
                guard let self else { return }
                if paused { HotKeyCenter.shared.unregister(id: self.toggleHotKeyID) } else { self.registerHotKey() }
            }
        ))
    }

    /// Hide our window so focus returns to the app you were typing in, then start.
    private func startFromWindow() {
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.state == .idle else { return }
            self.pressStartedRecordingAt = nil
            self.startRecording()
        }
    }

    private func pasteAgain(_ t: Transcript) {
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            let pasted = Paster.paste(t.text, restoreClipboard: self.store.restoreClipboard)
            self.flash(pasted ? .done("Pasted") : .done("Copied — enable Accessibility to auto-paste"))
        }
    }

    // MARK: Engines

    private func prepareEngines() async {
        if store.engine.isWhisper { Task { try? await ensureWhisperLoaded(store.engine) } }
        do {
            try await transcriber.prepare()
            appleModelReady = true
        } catch {
            if !store.engine.isWhisper { store.engineStatus = "Apple Speech: \(error.localizedDescription)" }
        }
    }

    /// Whisper holds about 1.3 GB of memory while loaded. After a few idle minutes it's closed,
    /// and the next dictation loads it again in the background while you talk.
    private var unloadTimer: DispatchSourceTimer?
    private func scheduleWhisperUnload(after delay: TimeInterval = 300) {
        unloadTimer?.cancel()
        let delay = ProcessInfo.processInfo.environment["MURMUR_UNLOAD_SECONDS"].flatMap(TimeInterval.init) ?? delay
        // A strict timer: macOS otherwise stretches background timers, and Whisper stayed loaded far longer.
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + delay, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.unloadTimer?.cancel()
                self.unloadTimer = nil
                guard self.state == .idle, self.whisperLoad == nil, self.whisper.loadedModel != nil else { return }
                NSLog("Murmur: closing Whisper after \(Int(delay)) idle seconds")
                self.whisper.shutdown()
            }
        }
        timer.resume()
        unloadTimer = timer
        NSLog("Murmur: Whisper will close after \(Int(delay)) idle seconds")
    }

    /// Loads a Whisper model once; concurrent callers share the same load.
    private func ensureWhisperLoaded(_ engine: SpeechEngine) async throws {
        let model = engine.rawValue
        if whisper.loadedModel == model { return }
        if let task = whisperLoad { try? await task.value; if whisper.loadedModel == model { return } }
        store.engineStatus = "Loading Whisper \(model)… (the first time downloads the model)"
        let task = Task { [whisper] in try await whisper.load(model: model) }
        whisperLoad = task
        defer { whisperLoad = nil }
        do {
            try await task.value
            store.engineStatus = nil
            if state == .idle { scheduleWhisperUnload() }
        } catch {
            store.engineStatus = error.localizedDescription
            throw error
        }
    }

    private var whisperLanguage: String? {
        switch store.whisperLanguage {
        case "auto": return nil
        case "system": return transcriber.locale?.language.languageCode?.identifier ?? Locale.current.language.languageCode?.identifier
        default: return store.whisperLanguage
        }
    }

    private func transcribeWithWhisper(_ engine: SpeechEngine) async throws -> String {
        let samples = transcriber.stopRecording()
        // Skip near-silent clips: Whisper tends to invent text ("Thank you.") for silence.
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        guard samples.count > 16000 / 3, peak > 0.02 else { return "" }
        if whisper.loadedModel != engine.rawValue {
            hud.show(.working("Loading Whisper \(engine.rawValue)…"))
            try await ensureWhisperLoaded(engine)
            hud.show(.transcribing)
        }
        return try await whisper.transcribe(samples: samples, language: whisperLanguage,
                                            prompt: store.vocabulary.joined(separator: ", "))
    }

    private func installWhisper() {
        guard !store.installingWhisper else { return }
        store.installingWhisper = true
        store.engineStatus = "Installing OpenAI Whisper… this takes a few minutes"
        Task {
            do {
                try await WhisperEngine.install { _ in }
                store.installingWhisper = false
                store.whisperInstalled = true
                store.engine = .whisperSmall
            } catch {
                store.installingWhisper = false
                store.engineStatus = error.localizedDescription
            }
        }
    }

    // MARK: Hotkey: tap to toggle, or hold to talk

    private func registerHotKey() {
        let choice = store.hotKey
        HotKeyCenter.shared.register(id: toggleHotKeyID, keyCode: choice.keyCode, modifiers: choice.modifiers) { [weak self] pressed in
            self?.hotKey(pressed: pressed)
        }
    }

    private func hotKey(pressed: Bool) {
        if pressed {
            switch state {
            case .idle:
                pressStartedRecordingAt = Date()
                startRecording()
            case .recording:
                pressStartedRecordingAt = nil
                stopRecording()
            default:
                break
            }
        } else if let started = pressStartedRecordingAt, Date().timeIntervalSince(started) > 0.4 {
            // Released after holding: push-to-talk.
            pressStartedRecordingAt = nil
            if state == .preparing { stopRequestedWhilePreparing = true } else if state == .recording { stopRecording() }
        }
    }

    // MARK: Recording flow

    private func startRecording() {
        guard state == .idle else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            flash(.error("Allow microphone access in System Settings → Privacy & Security"))
            return
        }
        let engine = store.engine
        state = .preparing
        stopRequestedWhilePreparing = false
        targetApp = NSWorkspace.shared.frontmostApplication.flatMap {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : WebApp.name(for: $0)
        } ?? lastExternalApp
        unloadTimer?.cancel(); unloadTimer = nil
        hud.show(.listening)
        // Load the cleanup model while you talk, so it's ready the moment you stop.
        if store.cleanupEnabled { Cleaner.prewarm(style: store.style(for: targetApp), vocabulary: store.vocabulary) }
        setIcon("record.circle.fill")
        if store.playSounds { NSSound(named: "Tink")?.play() }
        HotKeyCenter.shared.register(id: cancelHotKeyID, keyCode: UInt32(kVK_Escape), modifiers: 0) { [weak self] pressed in
            if pressed { self?.cancelRecording() }
        }

        Task {
            do {
                if engine.isWhisper {
                    try transcriber.startRecordingOnly()
                    if whisper.loadedModel != engine.rawValue { Task { try? await ensureWhisperLoaded(engine) } }
                } else {
                    if !appleModelReady { try await transcriber.prepare(); appleModelReady = true }
                    try await transcriber.start()
                }
                recordingStartedAt = Date()
                guard state == .preparing else { return }
                state = .recording
                if stopRequestedWhilePreparing { stopRecording() }
            } catch {
                await transcriber.cancel()
                finish(with: .error(error.localizedDescription))
            }
        }
    }

    private func stopRecording() {
        guard state == .recording else { return }
        state = .processing
        let engine = store.engine
        let duration = Date().timeIntervalSince(recordingStartedAt)
        HotKeyCenter.shared.unregister(id: cancelHotKeyID)
        setIcon("ellipsis.circle")
        hud.show(.transcribing)
        if store.playSounds { NSSound(named: "Pop")?.play() }

        Task {
            do {
                let raw = engine.isWhisper ? try await transcribeWithWhisper(engine) : try await transcriber.stop()
                guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    finish(with: .error("No speech heard"))
                    return
                }

                var output: String
                var styleName: String
                if let snippet = store.snippet(matching: raw) {
                    output = snippet.text
                    styleName = "Snippet"
                    store.markUsed(snippet)
                } else {
                    let style = store.style(for: targetApp)
                    styleName = store.cleanupEnabled ? style.rawValue : "Raw"
                    output = raw
                    if store.cleanupEnabled {
                        hud.show(.cleaning)
                        output = await Cleaner.clean(raw, style: style, vocabulary: store.vocabulary, punctuated: engine.isWhisper)
                    }
                    output = store.applyReplacements(output)
                }

                store.add(Transcript(date: Date(), raw: raw, text: output, app: targetApp, style: styleName,
                                     engine: engine.shortTitle, duration: duration, fillers: Store.countFillers(raw)))

                if store.autoPaste {
                    let pasted = Paster.paste(output, restoreClipboard: store.restoreClipboard)
                    finish(with: pasted ? nil : .done("Copied — enable Accessibility to auto-paste"))
                } else {
                    Paster.copy(output)
                    finish(with: .done("Copied to clipboard"))
                }
            } catch {
                finish(with: .error(error.localizedDescription))
            }
        }
    }

    private func cancelRecording() {
        guard state == .recording || state == .preparing else { return }
        HotKeyCenter.shared.unregister(id: cancelHotKeyID)
        state = .processing
        Task {
            await transcriber.cancel()
            finish(with: .done("Cancelled"))
        }
    }

    private func finish(with phase: HUDPhase?) {
        HotKeyCenter.shared.unregister(id: cancelHotKeyID)
        state = .idle
        setIcon("waveform")
        scheduleWhisperUnload()
        if let phase { flash(phase) } else { hud.hide() }
    }

    private func flash(_ phase: HUDPhase) {
        hud.show(phase)
        hud.hide(after: 1.8)
    }

    private func setIcon(_ symbol: String) {
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Murmur")
    }

    // MARK: Menu bar menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(item("Open Murmur", #selector(openWindow), key: "o"))
        menu.addItem(.separator())
        menu.addItem(item(state == .recording ? "Stop Dictation" : "Start Dictation", #selector(toggleFromMenu)))
        menu.addItem(disabled("Tap \(store.hotKey.title) to toggle · hold to talk · Esc cancels"))
        if let status = store.engineStatus { menu.addItem(disabled(status)) }
        menu.addItem(.separator())

        let engineItem = NSMenuItem(title: "Speech Engine: \(store.engine.shortTitle)", action: nil, keyEquivalent: "")
        let engineMenu = NSMenu()
        for (i, e) in SpeechEngine.allCases.enumerated() {
            let it = item(e.title, #selector(chooseEngine(_:)))
            it.tag = i
            it.state = e == store.engine ? .on : .off
            if e.isWhisper && !store.whisperInstalled { it.isEnabled = false }
            engineMenu.addItem(it)
        }
        engineItem.submenu = engineMenu
        menu.addItem(engineItem)
        menu.addItem(toggle("AI Cleanup", store.cleanupEnabled, #selector(toggleCleanup)))
        menu.addItem(toggle("Paste into Active App", store.autoPaste, #selector(toggleAutoPaste)))
        if !Paster.hasAccessibility {
            menu.addItem(item("Grant Accessibility (needed to paste)…", #selector(openAccessibility)))
        }
        menu.addItem(.separator())

        let histItem = NSMenuItem(title: "Recent Transcripts", action: nil, keyEquivalent: "")
        let histMenu = NSMenu()
        let recent = Array(store.history.prefix(10))
        if recent.isEmpty {
            histMenu.addItem(disabled("Nothing yet"))
        } else {
            for (i, t) in recent.enumerated() {
                let preview = t.text.replacingOccurrences(of: "\n", with: " ")
                let it = item(preview.count > 60 ? String(preview.prefix(60)) + "…" : preview, #selector(copyHistory(_:)))
                it.tag = i
                histMenu.addItem(it)
                let rawIt = item("   Copy original", #selector(copyRawHistory(_:)))
                rawIt.tag = i
                rawIt.isAlternate = true
                rawIt.keyEquivalentModifierMask = .option
                histMenu.addItem(rawIt)
            }
            histMenu.addItem(.separator())
            histMenu.addItem(item("Show All…", #selector(openWindow)))
        }
        histItem.submenu = histMenu
        menu.addItem(histItem)
        menu.addItem(.separator())
        menu.addItem(item("Quit Murmur", #selector(NSApplication.terminate(_:)), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = action == #selector(NSApplication.terminate(_:)) ? NSApp : self
        return it
    }

    private func toggle(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let it = item(title, action)
        it.state = on ? .on : .off
        return it
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }

    @objc private func openWindow() { showMainWindow() }
    @objc private func toggleFromMenu() {
        if state == .recording { stopRecording() } else if state == .idle {
            pressStartedRecordingAt = nil
            startRecording()
        }
    }
    @objc private func chooseEngine(_ sender: NSMenuItem) { store.engine = SpeechEngine.allCases[sender.tag] }
    @objc private func toggleCleanup() { store.cleanupEnabled.toggle() }
    @objc private func toggleAutoPaste() { store.autoPaste.toggle() }
    @objc private func copyHistory(_ sender: NSMenuItem) { Paster.copy(store.history[sender.tag].text) }
    @objc private func copyRawHistory(_ sender: NSMenuItem) { Paster.copy(store.history[sender.tag].raw) }

    @objc private func openAccessibility() {
        Paster.requestAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
