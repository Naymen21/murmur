import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case engine = "Speech engine"
    case system = "System"
    case data = "Data"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .engine: return "waveform"
        case .system: return "laptopcomputer"
        case .data: return "externaldrive"
        }
    }
}

/// Settings as a sheet over the main window, with its own section list.
struct SettingsSheet: View {
    @ObservedObject var store: Store
    let actions: AppActions
    @Binding var page: SettingsPage
    let close: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.soft)
                    .padding(.horizontal, 12).padding(.bottom, 8)
                ForEach(SettingsPage.allCases) { p in
                    Button { page = p } label: {
                        Label(p.rawValue, systemImage: p.icon)
                            .font(.system(size: 14, weight: page == p ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .padding(.horizontal, 12)
                            .background(RoundedRectangle(cornerRadius: 8).fill(page == p ? Theme.line.opacity(0.7) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("Murmur \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft).padding(.horizontal, 12)
            }
            .padding(.vertical, 22).padding(.horizontal, 10)
            .frame(width: 210)
            .background(Theme.sidebar)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(page.rawValue).font(.system(size: 24, weight: .bold)).tracking(-0.4)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark").frame(width: 30, height: 30) }
                        .buttonStyle(.plain).foregroundStyle(Theme.soft).keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close settings")
                }
                .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch page {
                        case .general: general
                        case .engine: engines
                        case .system: system
                        case .data: data
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Theme.ground)
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 860, height: 580)
        .confirmationDialog("Delete all \(store.history.count) dictations?", isPresented: $confirmDelete) {
            Button("Delete all", role: .destructive) { store.deleteAllHistory() }
        } message: {
            Text("This can't be undone.")
        }
    }

    private func group<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, 18)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
    }

    // MARK: Pages

    @ViewBuilder private var general: some View {
        group {
            ShortcutRecorder(store: store, actions: actions)
            divider
            doubleTapRow
            divider
            row("Microphone", AVCaptureDevice.default(for: .audio)?.localizedName ?? "System default") {
                Button("Sound settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")!)
                }
                .buttonStyle(PillButtonStyle())
            }
            divider
            row("Language", "What you speak, for Whisper engines") {
                Picker("", selection: $store.whisperLanguage) {
                    ForEach(languages, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden().frame(width: 180)
            }
        }
        group {
            toggle("Start and stop sounds", "A soft sound when recording begins and ends", $store.playSounds)
            divider
            toggle("Open at login", "Start Murmur when you log in",
                   Binding(get: { store.launchAtLogin }, set: { store.launchAtLogin = $0 }))
        }
    }

    private var doubleTapRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Double-press", "Press a key twice quickly to start, again to stop. Hold the second press to talk.") {
                Picker("", selection: $store.doubleTapKey) {
                    ForEach(DoubleTapKey.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 160)
            }
            if store.doubleTapKey != .off {
                if !store.hasAccessibility {
                    Label("Needs Accessibility to notice key presses in other apps.", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.danger)
                } else if let warning = store.doubleTapKey.conflict {
                    HStack(alignment: .top, spacing: 10) {
                        Label { Text(warning).fixedSize(horizontal: false, vertical: true) }
                            icon: { Image(systemName: "exclamationmark.triangle.fill") }
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.danger)
                        Spacer(minLength: 8)
                        Button("Keyboard settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                } else {
                    Label("Double-press \(store.doubleTapKey.shortTitle) doesn't clash with anything on your Mac.", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.green)
                }
            }
        }
        .padding(.bottom, store.doubleTapKey != .off ? 12 : 0)
    }

    @ViewBuilder private var system: some View {
        group {
            toggle("Show the pill", "A small button on your screen. Click it to dictate, or drag it to move it.", $store.showPill)
            if store.showPill {
                divider
                row("Pill position", "Or drag the pill; it snaps to the nearest spot") {
                    Picker("", selection: $store.pillPosition) {
                        ForEach(PillPosition.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 160)
                }
            }
            divider
            toggle("Paste into the active app", store.hasAccessibility ? "Accessibility is on" : "Needs Accessibility permission",
                   $store.autoPaste)
            divider
            toggle("Restore clipboard after pasting", "Puts back whatever you had copied before", $store.restoreClipboard)
        }
        if !store.hasAccessibility {
            group {
                row("Accessibility", "Murmur needs it to paste for you") {
                    Button("Turn on", action: actions.openAccessibility).buttonStyle(PillButtonStyle(filled: true))
                }
            }
        }
    }

    @ViewBuilder private var data: some View {
        group {
            row("Keep dictations for", "\(store.history.count) saved on this Mac only") {
                Picker("", selection: $store.retention) {
                    ForEach(Retention.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: 140)
            }
            divider
            row("Export", "Save every dictation as a text file") {
                Button("Export…", action: export).buttonStyle(PillButtonStyle()).disabled(store.history.isEmpty)
            }
            divider
            row("Delete history", "Remove every saved dictation") {
                Button("Delete all…") { confirmDelete = true }
                    .buttonStyle(PillButtonStyle(color: Theme.danger)).disabled(store.history.isEmpty)
            }
        }
    }

    private var divider: some View { Rectangle().fill(Theme.line).frame(height: 1) }

    private let engineInfo: [SpeechEngine: (acc: Double, speed: Double, size: String, note: String)] = [
        .whisperTiny: (0.35, 1.0, "75 MB", "Fastest, but misses more words."),
        .whisperBase: (0.55, 0.85, "140 MB", "Quick and light. Fine for short messages."),
        .whisperSmall: (0.75, 0.6, "460 MB · recommended", "The best balance on Apple silicon: about a second for a sentence."),
        .whisperTurbo: (0.92, 0.35, "1.5 GB", "Most accurate. Slower on long dictations, and a big first download."),
        .apple: (0.7, 0.95, "Built into macOS", "Streams while you talk, so text is ready the moment you stop."),
    ]

    private let languages: [(String, String)] = [
        ("system", "Same as my Mac"), ("auto", "Detect automatically"), ("en", "English"), ("es", "Spanish"),
        ("fr", "French"), ("de", "German"), ("hi", "Hindi"), ("ml", "Malayalam"), ("ta", "Tamil"), ("zh", "Chinese"), ("ja", "Japanese"),
    ]

    private var engines: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                ForEach(SpeechEngine.allCases, id: \.self) { e in engineCard(e) }
            }
            HStack(spacing: 10) {
                Text(store.engineStatus ?? engineInfo[store.engine]?.note ?? "")
                    .font(.system(size: 13)).foregroundStyle(Theme.soft)
                Spacer()
                if !store.whisperInstalled {
                    Button(store.installingWhisper ? "Installing Whisper…" : "Install OpenAI Whisper", action: actions.installWhisper)
                        .buttonStyle(PillButtonStyle(filled: true)).disabled(store.installingWhisper)
                }
            }
        }
    }

    private func engineCard(_ e: SpeechEngine) -> some View {
        let on = store.engine == e
        let info = engineInfo[e]!
        let available = !e.isWhisper || store.whisperInstalled
        return Button { store.engine = e } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(e.shortTitle).font(.system(size: 15, weight: .bold))
                    Spacer()
                    Circle().fill(on ? Theme.pink : Color.clear).frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(on ? Theme.pink : Theme.line, lineWidth: 2))
                }
                Text(e.isWhisper ? "OpenAI Whisper" : "Apple").font(.system(size: 12)).opacity(0.8)
                meter("Accuracy", info.acc, on ? Theme.pink : Theme.ink)
                meter("Speed", info.speed, on ? Color(red: 0.99, green: 0.78, blue: 0.69) : Theme.soft)
                Text(available ? info.size : "Not installed").font(.system(size: 12)).opacity(0.8)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(on ? Theme.onStrong : Theme.ink)
            .background(RoundedRectangle(cornerRadius: 14).fill(on ? Theme.strong : Theme.ground))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? Theme.strong : Theme.line, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .opacity(available ? 1 : 0.55)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func meter(_ label: String, _ value: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11)).opacity(0.8)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.25))
                    Capsule().fill(color).frame(width: g.size.width * value)
                }
            }
            .frame(height: 5)
        }
    }

    private func row<C: View>(_ title: String, _ hint: String, @ViewBuilder control: () -> C) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(hint).font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
            Spacer()
            control()
        }
        .frame(minHeight: 40).padding(.vertical, 10)
    }

    private func toggle(_ title: String, _ hint: String, _ binding: Binding<Bool>) -> some View {
        row(title, hint) { Toggle("", isOn: binding).toggleStyle(.switch).labelsHidden().tint(Theme.pink) }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Murmur transcripts.txt"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            try? store.exportText().write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
