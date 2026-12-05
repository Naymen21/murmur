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
        // Each screen at its real size: the main window is 1040×720, the Settings sheet 860×580.
        let main = CGSize(width: 1040, height: 720), sheet = CGSize(width: 860, height: 580)
        func win(_ v: some View) -> AnyView {
            AnyView(ZStack(alignment: .topLeading) { v; TrafficLights().padding(.leading, 14).padding(.top, 9) })
        }
        var shots: [(AnyView, String, CGSize)] = [
            (win(MainView(store: store, actions: actions, section: .home)), "home", main),
            (win(MainView(store: store, actions: actions, section: .style)), "style", main),
            (win(MainView(store: store, actions: actions, section: .snippets)), "snippets", main),
            (AnyView(SettingsSheet(store: store, actions: actions, page: .constant(.engine), close: {})), "settings", sheet),
            (AnyView(SettingsSheet(store: { store.doubleTapKey = .rightOption; return store }(), actions: actions, page: .constant(.general), close: {})), "settings-general", sheet),
            (AnyView(PillView(model: { let m = HUDModel(); m.phase = .listening; m.levels = (0..<18).map { _ in Float.random(in: 0.1...0.9) }; return m }()).padding(20).background(Color.gray)), "pill", CGSize(width: 460, height: 110)),
        ]
        // The pill in each spot and state, and the drag guides.
        let pills: [(PillPosition, HUDPhase, Bool, String)] = [
            (.bottom, .idle, false, "bottom-idle"), (.bottomLeft, .idle, true, "bottomLeft-hover"),
            (.left, .idle, true, "left-hover"), (.left, .listening, false, "left-listening"),
            (.right, .transcribing, false, "right-thinking"), (.right, .done("Pasted"), false, "right-done"),
        ]
        for (p, phase, hover, name) in pills {
            let m = HUDModel(); m.position = p; m.phase = phase; m.hovering = hover; m.doubleTapTitle = "right ⌥"
            m.levels = (0..<18).map { _ in Float.random(in: 0.1...0.9) }
            shots.append((AnyView(PillView(model: m).background(Color(white: 0.55))), "pill-\(name)", p.panelSize))
        }
        let g = GuideModel(); g.screen = NSRect(x: 0, y: 0, width: 1200, height: 750); g.target = .left
        shots.append((AnyView(GuideView(model: g).background(Color(white: 0.45))), "guides", CGSize(width: 1200, height: 750)))
        let scale: CGFloat = 3
        for (root, name, size) in shots {
            let view = NSHostingView(rootView: root.frame(width: size.width, height: size.height))
            view.sizingOptions = []
            if !name.hasPrefix("pill") { view.appearance = NSAppearance(named: .aqua) }
            let w = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: 0), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = view
            w.orderFrontRegardless()
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            // Draw at 3× so text stays sharp on retina screens and when the site scales it up.
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            w.orderOut(nil)
        }
    }
}

/// The red, yellow and green window buttons, for screenshots.
private struct TrafficLights: View {
    var body: some View {
        HStack(spacing: 8) {
            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { c in
                Circle()
                    .fill(Color(red: Double(c >> 16 & 0xFF) / 255, green: Double(c >> 8 & 0xFF) / 255, blue: Double(c & 0xFF) / 255))
                    .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                    .frame(width: 12, height: 12)
            }
        }
    }
}
