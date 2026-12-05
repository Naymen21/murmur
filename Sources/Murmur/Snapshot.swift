import AppKit
import SwiftUI

/// `Murmur --snapshot <dir>` renders each screen with sample data to PNGs (nothing is saved).
@MainActor
enum Snapshot {
    static func run(dir: String) {
        Store.ephemeral = true
        let store = Store.shared
        let now = Date()
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        store.history = [
            Transcript(date: ago(0.2), raw: "um so can you send me the uh report by Friday, no sorry, by Thursday morning, and loop in Priya", text: "Can you send me the report by Thursday morning? And loop in Priya.", app: "Slack", style: "Casual", engine: "Whisper small", duration: 7, fillers: 2),
            Transcript(date: ago(0.6), raw: "hi jordan thanks for the uh quick turnaround the new layout looks great", text: "Hi Jordan,\n\nThanks for the quick turnaround. The new layout looks great.", app: "Mail", style: "Formal", engine: "Whisper small", duration: 6, fillers: 1),
            Transcript(date: ago(26), raw: "add a retry with uh exponential backoff to the upload function", text: "Add a retry with exponential backoff to the upload function.", app: "Xcode", style: "Clean", engine: "Apple Speech", duration: 5, fillers: 1),
        ]
        store.vocabulary = ["Priya", "Kubernetes", "SwiftUI", "Murmur"]
        store.replacements = [Replacement(from: "cube control", to: "kubectl")]
        store.snippets = [Snippet(cue: "sign off", text: "Thanks,\nSam", uses: 12)]
        store.appStyles = ["Slack": "Casual", "Mail": "Formal"]
        let actions = AppActions(startDictation: {}, pasteAgain: { _ in }, openAccessibility: {}, installWhisper: {})
        let shots: [(AnyView, String)] = [
            (AnyView(MainView(store: store, actions: actions, section: .home)), "home"),
            (AnyView(MainView(store: store, actions: actions, section: .style)), "style"),
            (AnyView(MainView(store: store, actions: actions, section: .snippets)), "snippets"),
            (AnyView(SettingsSheet(store: store, actions: actions, page: .constant(.engine), close: {})), "settings"),
            (AnyView(SettingsSheet(store: { store.doubleTapKey = .rightOption; return store }(), actions: actions, page: .constant(.general), close: {})), "settings-general"),
            (AnyView(PillView(model: { let m = HUDModel(); m.phase = .listening; m.levels = (0..<18).map { _ in Float.random(in: 0.1...0.9) }; return m }()).padding(20).background(Color.gray)), "pill"),
        ]
        for (root, name) in shots {
            let view = NSHostingView(rootView: root)
            if !name.hasPrefix("pill") { view.appearance = NSAppearance(named: .aqua) }
            let w = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: 1040, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = view
            w.orderFrontRegardless()
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            w.orderOut(nil)
        }
    }
}
