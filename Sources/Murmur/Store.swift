import Carbon.HIToolbox
import AppKit
import Combine
import ServiceManagement

struct Transcript: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var raw: String
    var text: String
    var app: String
    var style: String
    var engine: String
    var duration: Double      // seconds of speech
    var fillers: Int          // filler words removed

    var wordCount: Int { text.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: \.isLetter) || $0.contains(where: \.isNumber) }.count }
}

struct Replacement: Codable, Identifiable, Equatable {
    var id = UUID()
    var from: String
    var to: String
}

struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var cue: String
    var text: String
    var uses: Int = 0
}

enum Retention: Int, CaseIterable, Identifiable {
    case week = 7, month = 30, quarter = 90, forever = 0
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .week: return "7 days"
        case .month: return "30 days"
        case .quarter: return "90 days"
        case .forever: return "Forever"
        }
    }
}

/// Everything the menu bar and the main window share: history, dictionary, snippets and settings.
/// Simple values live in UserDefaults; history and lists are JSON files in Application Support.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    /// When true (snapshot mode), nothing is written to disk.
    nonisolated(unsafe) static var ephemeral = false

    /// In test and screenshot runs, settings go to a throwaway place so sample data never reaches your real settings.
    private let defaults: UserDefaults = {
        guard Store.ephemeral, let d = UserDefaults(suiteName: "local.murmur.test") else { return .standard }
        d.removePersistentDomain(forName: "local.murmur.test")
        return d
    }()
    private let dir = WhisperEngine.supportDir

    @Published var history: [Transcript] = [] { didSet { save(history, "history.json") } }
    @Published var vocabulary: [String] { didSet { defaults.set(vocabulary, forKey: "vocabulary") } }
    @Published var replacements: [Replacement] = [] { didSet { save(replacements, "replacements.json") } }
    @Published var snippets: [Snippet] = [] { didSet { save(snippets, "snippets.json") } }
    @Published var appStyles: [String: String] { didSet { defaults.set(appStyles, forKey: "appStyles") } }

    @Published var engine: SpeechEngine { didSet { defaults.set(engine.rawValue, forKey: "engine") } }
    @Published var whisperLanguage: String { didSet { defaults.set(whisperLanguage, forKey: "whisperLanguage") } }
    @Published var cleanupEnabled: Bool { didSet { defaults.set(cleanupEnabled, forKey: "cleanupEnabled") } }
    @Published var defaultStyle: CleanupStyle { didSet { defaults.set(defaultStyle.rawValue, forKey: "style") } }
    @Published var autoPaste: Bool { didSet { defaults.set(autoPaste, forKey: "autoPaste") } }
    @Published var restoreClipboard: Bool { didSet { defaults.set(restoreClipboard, forKey: "restoreClipboard") } }
    @Published var playSounds: Bool { didSet { defaults.set(playSounds, forKey: "playSounds") } }
    @Published var showPill: Bool { didSet { defaults.set(showPill, forKey: "showPill") } }
    @Published var pillPosition: PillPosition { didSet { defaults.set(pillPosition.rawValue, forKey: "pillPosition") } }
    @Published var hotKey: Shortcut { didSet { defaults.set(try? JSONEncoder().encode(hotKey), forKey: "shortcut") } }
    @Published var doubleTapKey: DoubleTapKey { didSet { defaults.set(doubleTapKey.rawValue, forKey: "doubleTapKey") } }
    @Published var retention: Retention { didSet { defaults.set(retention.rawValue, forKey: "retention"); prune() } }

    /// Live status shown in the UI (e.g. "Loading Whisper small…").
    @Published var engineStatus: String?
    @Published var whisperInstalled = WhisperEngine.isInstalled
    @Published var installingWhisper = false
    @Published var hasAccessibility = Paster.hasAccessibility

    private init() {
        vocabulary = defaults.stringArray(forKey: "vocabulary") ?? []
        appStyles = defaults.dictionary(forKey: "appStyles") as? [String: String] ?? [:]
        if let raw = defaults.string(forKey: "engine"), let e = SpeechEngine(rawValue: raw) {
            engine = e
        } else {
            engine = WhisperEngine.isInstalled ? .whisperSmall : .apple
        }
        whisperLanguage = defaults.string(forKey: "whisperLanguage") ?? "system"
        cleanupEnabled = defaults.object(forKey: "cleanupEnabled") as? Bool ?? true
        defaultStyle = CleanupStyle(rawValue: defaults.string(forKey: "style") ?? "") ?? .clean
        autoPaste = defaults.object(forKey: "autoPaste") as? Bool ?? true
        restoreClipboard = defaults.object(forKey: "restoreClipboard") as? Bool ?? true
        playSounds = defaults.object(forKey: "playSounds") as? Bool ?? true
        showPill = defaults.object(forKey: "showPill") as? Bool ?? true
        pillPosition = PillPosition(rawValue: defaults.string(forKey: "pillPosition") ?? "") ?? .bottom
        hotKey = Store.loadShortcut(defaults)
        doubleTapKey = DoubleTapKey(rawValue: defaults.string(forKey: "doubleTapKey") ?? "") ?? .off
        retention = Retention(rawValue: defaults.object(forKey: "retention") as? Int ?? 30) ?? .month

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard !Self.ephemeral else { return }
        history = load("history.json") ?? []
        replacements = load("replacements.json") ?? []
        snippets = load("snippets.json") ?? []
        prune()
    }

    /// Reads the saved shortcut, or the one picked from the old fixed list in earlier versions.
    private static func loadShortcut(_ defaults: UserDefaults) -> Shortcut {
        if let data = defaults.data(forKey: "shortcut"), let s = try? JSONDecoder().decode(Shortcut.self, from: data) { return s }
        let legacy: [Shortcut] = [
            .standard,
            Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | controlKey)),
            Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey)),
            Shortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey | controlKey)),
            Shortcut(keyCode: UInt32(kVK_F5), modifiers: 0),
        ]
        let i = defaults.integer(forKey: "hotKeyIndex")
        return legacy.indices.contains(i) ? legacy[i] : .standard
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Murmur: login item change failed: \(error)")
            }
        }
    }

    // MARK: Styles

    func style(for app: String) -> CleanupStyle {
        if let raw = appStyles[app], let s = CleanupStyle(rawValue: raw) { return s }
        // Email apps and sites (Mail, Gmail in a browser…) default to Formal; the Mail app's choice applies to them all.
        if WebApp.mailApps.contains(app) {
            if app != "Mail", let raw = appStyles["Mail"], let s = CleanupStyle(rawValue: raw) { return s }
            return .formal
        }
        return defaultStyle
    }

    func setStyle(_ style: CleanupStyle?, for app: String) {
        appStyles[app] = style?.rawValue
    }

    /// Apps worth offering in "Cleanup style by app": ones already set, plus apps you've dictated into.
    var knownApps: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for a in appStyles.keys.sorted() + history.map(\.app) where !a.isEmpty && a != "Murmur" && seen.insert(a).inserted {
            out.append(a)
        }
        return out
    }

    // MARK: History

    func add(_ t: Transcript) {
        history.insert(t, at: 0)
    }

    func delete(_ t: Transcript) {
        history.removeAll { $0.id == t.id }
    }

    func deleteAllHistory() { history = [] }

    private func prune() {
        guard retention != .forever else { return }
        let cutoff = Date().addingTimeInterval(-Double(retention.rawValue) * 86_400)
        let kept = history.filter { $0.date >= cutoff }
        if kept.count != history.count { history = kept }
    }

    func exportText() -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return history.map { "[\(f.string(from: $0.date)) · \($0.app)]\n\($0.text)" }.joined(separator: "\n\n")
    }

    // MARK: Dictionary & snippets

    func addWord(_ w: String) {
        let w = w.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !vocabulary.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) else { return }
        vocabulary.append(w)
    }

    /// If the whole dictation is just a snippet's cue, return that snippet.
    func snippet(matching raw: String) -> Snippet? {
        let norm = Self.normalize(raw)
        return snippets.first { !$0.cue.isEmpty && Self.normalize($0.cue) == norm }
    }

    func markUsed(_ s: Snippet) {
        if let i = snippets.firstIndex(where: { $0.id == s.id }) { snippets[i].uses += 1 }
    }

    func applyReplacements(_ text: String) -> String {
        var out = text
        for r in replacements where !r.from.trimmingCharacters(in: .whitespaces).isEmpty {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: r.from.trimmingCharacters(in: .whitespaces)) + "\\b"
            out = out.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: r.to),
                                           options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            .map(String.init).joined().split(separator: " ").joined(separator: " ")
    }

    static func countFillers(_ raw: String) -> Int {
        let pattern = #"(?i)\b(um+|uh+|erm+|er|ah+|hmm+|like|you know|i mean)\b"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return 0 }
        return re.numberOfMatches(in: raw, range: NSRange(raw.startIndex..., in: raw))
    }

    // MARK: Files

    private func save<T: Encodable>(_ value: T, _ name: String) {
        guard !Self.ephemeral else { return }
        let url = dir.appendingPathComponent(name)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(value) { try? data.write(to: url, options: .atomic) }
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        let url = dir.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(T.self, from: data)
    }
}
