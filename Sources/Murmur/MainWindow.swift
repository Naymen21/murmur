import AppKit
import SwiftUI

// MARK: Theme (paper and coral)

extension Color {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { app in
            let hex = app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

enum Theme {
    static let ground = Color.dynamic(0xFFFFFF, 0x1C1916)
    static let sidebar = Color.dynamic(0xF6F3EE, 0x151310)
    static let panel = Color.dynamic(0xF6F3EE, 0x25211D)
    static let line = Color.dynamic(0xE7E1D8, 0x36302A)
    static let ink = Color.dynamic(0x1F1B16, 0xF3EEE7)
    static let soft = Color.dynamic(0x6E665C, 0xADA397)
    static let strong = Color.dynamic(0x1F1B16, 0xF3EEE7)       // filled buttons
    static let onStrong = Color.dynamic(0xFFFFFF, 0x1F1B16)
    static let pink = Color(red: 0xF0 / 255, green: 0x60 / 255, blue: 0x3C / 255)   // coral accent
    static let pinkSoft = Color.dynamic(0xFDE6DE, 0x4A2016)
    static let pinkInk = Color.dynamic(0x8A2E14, 0xFFB59E)
    static let green = Color.dynamic(0x2F7A4B, 0x5FD08E)
    static let danger = Color.dynamic(0xB3261E, 0xFF9A8F)
}

struct PillButtonStyle: ButtonStyle {
    var filled = false
    var color: Color? = nil
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 13)
            .frame(minHeight: 32)
            .foregroundStyle(filled ? Theme.onStrong : (color ?? Theme.ink))
            .background(RoundedRectangle(cornerRadius: 8).fill(filled ? (color ?? Theme.strong) : Theme.ground))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(filled ? Color.clear : Theme.line))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

struct Chip: View {
    let text: String
    var active = false
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 9).padding(.vertical, 3)
            .foregroundStyle(active ? Theme.ink : Theme.soft)
            .background(Capsule().fill(Theme.panel))
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .bold))
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.ground))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            .shadow(color: Theme.line, radius: 0, y: 2)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.ground))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 32, weight: .bold)).tracking(-0.6)
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Theme.soft)
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

/// The app icon's sine wave in a coral tile, used as the in-app logo.
struct SineMark: View {
    var body: some View {
        GeometryReader { g in
            let u = g.size.width / 92
            ZStack {
                RoundedRectangle(cornerRadius: 20.5 * u).fill(Theme.pink)
                Circle().stroke(Color.white.opacity(0.35), lineWidth: 4 * u).frame(width: 60 * u, height: 60 * u)
                Path { p in
                    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x - 4) * u, y: (y - 4) * u) }
                    p.move(to: pt(22, 50))
                    p.addCurve(to: pt(36, 50), control1: pt(27, 34), control2: pt(33, 34))
                    p.addCurve(to: pt(50, 50), control1: pt(39, 66), control2: pt(45, 66))
                    p.addCurve(to: pt(64, 50), control1: pt(55, 34), control2: pt(59, 34))
                    p.addCurve(to: pt(78, 50), control1: pt(69, 66), control2: pt(73, 66))
                }
                .stroke(Color.white, style: StrokeStyle(lineWidth: 6 * u, lineCap: .round))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

// MARK: Window

enum Section: String, CaseIterable, Identifiable {
    case home = "Home"
    case dictionary = "Dictionary"
    case snippets = "Snippets"
    case style = "Style"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .dictionary: return "character.book.closed"
        case .snippets: return "scissors"
        case .style: return "textformat"
        }
    }
}

/// Actions the window can ask the app to perform.
struct AppActions {
    var startDictation: () -> Void
    var pasteAgain: (Transcript) -> Void
    var openAccessibility: () -> Void
    var installWhisper: () -> Void
    var pauseHotKey: (Bool) -> Void = { _ in }
}

struct MainView: View {
    @ObservedObject var store: Store
    let actions: AppActions
    @State private var section: Section
    @State private var showSettings: Bool
    @State private var settingsPage: SettingsPage

    init(store: Store, actions: AppActions, section: Section = .home, showSettings: Bool = false,
         settingsPage: SettingsPage = .general) {
        self.store = store
        self.actions = actions
        _section = State(initialValue: section)
        _showSettings = State(initialValue: showSettings)
        _settingsPage = State(initialValue: settingsPage)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            ScrollView {
                Group {
                    switch section {
                    case .home: HomeView(store: store, actions: actions)
                    case .dictionary: DictionaryView(store: store)
                    case .snippets: SnippetsView(store: store)
                    case .style: StyleView(store: store)
                    }
                }
                .padding(.horizontal, 36).padding(.top, 30).padding(.bottom, 36)
                .frame(maxWidth: 1080, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.ground))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding([.top, .trailing, .bottom], 10)
        }
        .background(Theme.sidebar)
        .foregroundStyle(Theme.ink)
        .frame(minWidth: 880, minHeight: 600)
        .sheet(isPresented: $showSettings) {
            SettingsSheet(store: store, actions: actions, page: $settingsPage, close: { showSettings = false })
        }
    }

    private func navButton(_ title: String, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.line.opacity(0.7) : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                SineMark().frame(width: 24, height: 24)
                Text("Murmur").font(.system(size: 19, weight: .bold)).tracking(-0.4)
            }
            .padding(.horizontal, 12).padding(.top, 30).padding(.bottom, 20)

            ForEach(Section.allCases) { s in
                navButton(s.rawValue, s.icon, selected: section == s) { section = s }
            }

            Spacer()

            Button(action: actions.startDictation) {
                Label("Start dictating", systemImage: "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .foregroundStyle(.white)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.pink))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 10)

            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 6)
            navButton("Settings", "gearshape", selected: false) { showSettings = true }
        }
        .padding(.horizontal, 12).padding(.bottom, 14)
        .frame(width: 220)
    }
}

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(store: Store, actions: AppActions) {
        store.hasAccessibility = Paster.hasAccessibility
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Murmur"
            w.titlebarAppearsTransparent = true
            w.appearance = NSAppearance(named: .aqua)   // paper and coral is a light theme
            w.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: MainView(store: store, actions: actions))
            // Let the window own its size. If SwiftUI drives the window's min/max size, entering
            // full screen sends AppKit into an endless constraint pass and the app crashes.
            hosting.sizingOptions = []
            w.contentView = hosting
            w.contentMinSize = NSSize(width: 880, height: 600)
            w.collectionBehavior.insert(.fullScreenPrimary)
            w.setFrameAutosaveName("MurmurMain")
            if !w.setFrameUsingName("MurmurMain") { w.center() }
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)   // show in the Dock while the window is open
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func hide() { window?.orderOut(nil); NSApp.setActivationPolicy(.accessory) }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
