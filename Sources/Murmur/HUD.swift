import AppKit
import Combine
import SwiftUI

enum HUDPhase: Equatable {
    case idle
    case listening
    case transcribing
    case cleaning
    case working(String)
    case done(String)
    case error(String)
}

@MainActor
final class HUDModel: ObservableObject {
    @Published var phase: HUDPhase = .idle
    @Published var levels: [Float] = Array(repeating: 0, count: 18)
    @Published var hovering = false
    var hotKeyTitle = "⌥ Space"
    var doubleTapTitle = ""
    var onTap: () -> Void = {}

    func push(level: Float) {
        levels.removeFirst()
        levels.append(level)
    }

    func resetLevels() { levels = Array(repeating: 0, count: 18) }
}

/// A soft wave that runs through the pill's bars while Murmur transcribes and cleans up.
struct ThinkingWave: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 8) {
                Circle().fill(Theme.pink).frame(width: 8, height: 8)
                    .opacity(0.55 + 0.45 * (0.5 + 0.5 * sin(t * 5)))
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<18, id: \.self) { i in
                        let phase = sin(t * 7 - Double(i) * 0.42)
                        Capsule().fill(.white.opacity(0.55 + 0.45 * (0.5 + 0.5 * phase)))
                            .frame(width: 2.5, height: 4 + 9 * (0.5 + 0.5 * phase))
                    }
                }
                .frame(height: 18)
                Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.25))
            }
        }
        .accessibilityLabel("Transcribing")
    }
}

/// The floating pill: a small handle when idle, a live meter while recording, and status after.
struct PillView: View {
    @ObservedObject var model: HUDModel
    private let ink = Color(white: 0.08)

    var body: some View {
        VStack(spacing: 6) {
            if model.phase == .idle && model.hovering {
                Text(model.doubleTapTitle.isEmpty ? "Click or hold \(model.hotKeyTitle) to dictate"
                     : "Click, hold \(model.hotKeyTitle), or double-press \(model.doubleTapTitle)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(ink))
                    .transition(.opacity)
            }
            Button(action: model.onTap) { pill }
                .buttonStyle(.plain)
                .onHover { h in withAnimation(.easeOut(duration: 0.15)) { model.hovering = h } }
                .accessibilityLabel(model.phase == .listening ? "Stop dictation" : "Start dictation")
        }
        .padding(6)
        .fixedSize()
    }

    @ViewBuilder private var pill: some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .idle:
                Image(systemName: "mic.fill").font(.system(size: model.hovering ? 12 : 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(model.hovering ? 1 : 0.75))
            case .listening:
                Circle().fill(Theme.pink).frame(width: 8, height: 8)
                HStack(alignment: .center, spacing: 2) {
                    ForEach(Array(model.levels.enumerated()), id: \.offset) { _, level in
                        Capsule().fill(.white).frame(width: 2.5, height: max(3, CGFloat(level) * 18))
                    }
                }
                .frame(height: 18)
                .animation(.linear(duration: 0.08), value: model.levels)
                Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.8))
            case .transcribing, .cleaning:
                // The same bars you just saw while talking, now rippling: no spinner, no changing
                // labels and no change in size, so finishing feels like one continuous motion.
                ThinkingWave()
            case .working:
                ProgressView().controlSize(.mini).tint(.white)
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
            case .done(let m):
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(red: 0.24, green: 0.84, blue: 0.55))
                Text(m).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
            case .error(let m):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.yellow)
                Text(m).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(2).frame(maxWidth: 300)
            }
        }
        .padding(.horizontal, model.phase == .idle ? (model.hovering ? 16 : 12) : 14)
        .frame(height: model.phase == .idle ? (model.hovering ? 30 : 16) : 32)
        .background(Capsule().fill(ink))
        .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        .contentShape(Capsule())
        .animation(.spring(duration: 0.25), value: model.phase)
    }

    private var label: String {
        if case .working(let m) = model.phase { return m }
        return ""
    }
}

/// Owns the floating panel at the bottom centre of the screen. It never takes focus,
/// so whatever app you're typing in keeps the cursor.
@MainActor
final class HUDController {
    let model = HUDModel()
    var pillEnabled = true { didSet { if model.phase == .idle { pillEnabled ? showIdle() : panel?.orderOut(nil) } } }
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var bag = Set<AnyCancellable>()

    /// The panel never changes size. It is a fixed, transparent area and the pill sits at its
    /// bottom centre. Resizing the window while SwiftUI was also sizing it crashed the app.
    private let panelSize = NSSize(width: 460, height: 110)

    func show(_ phase: HUDPhase) {
        hideWork?.cancel()
        if phase == .listening { model.resetLevels() }
        model.phase = phase
        let panel = self.panel ?? makePanel()
        self.panel = panel
        fit()
        panel.orderFrontRegardless()
    }

    func showIdle() {
        guard pillEnabled else { return }
        show(.idle)
    }

    /// Return to the idle pill (or disappear if the pill is turned off).
    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.phase = .idle
            if self.pillEnabled { self.fit() } else { self.panel?.orderOut(nil) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: panelSize),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let hosting = NSHostingView(rootView: PillView(model: model)
            .frame(width: panelSize.width, height: panelSize.height, alignment: .bottom))
        hosting.sizingOptions = []
        panel.contentView = hosting
        return panel
    }

    private func fit() {
        guard let panel else { return }
        let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let origin = NSPoint(x: (frame.midX - panelSize.width / 2).rounded(), y: frame.minY + 4)
        if panel.frame.origin != origin || panel.frame.size != panelSize {
            panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        }
    }
}
