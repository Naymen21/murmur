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
    @Published var position: PillPosition = .bottom
    @Published var dragging = false
    var onDrag: (_ ended: Bool) -> Void = { _ in }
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
        // 30 frames a second is smooth for this and half the work of a 60 or 120 Hz screen.
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { context in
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

    /// How visible the pill is while it's waiting: faint, so it never gets in the way.
    static let idleOpacity = 0.3

    var body: some View {
        let pos = model.position
        let idle = model.phase == .idle
        pill
            .opacity(idle && !model.hovering && !model.dragging ? Self.idleOpacity : 1)
            .contentShape(Capsule())
            .onTapGesture { model.onTap() }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { _ in model.onDrag(false) }
                .onEnded { _ in model.onDrag(true) })
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { model.hovering = h } }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(model.phase == .listening ? "Stop dictation" : "Start dictation")
            .accessibilityAction { model.onTap() }
            // The hint floats beside the pill without moving it: below it at the top of the
            // screen, above it everywhere else.
            .overlay(alignment: Alignment(horizontal: pos.textAlignment.horizontal, vertical: pos.isTop ? .top : .bottom)) {
                if idle && model.hovering && !model.dragging {
                    Text(model.doubleTapTitle.isEmpty ? "Click or hold \(model.hotKeyTitle) to dictate"
                         : "Click, hold \(model.hotKeyTitle), or double-press \(model.doubleTapTitle)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(ink))
                        .fixedSize()
                        .offset(y: pos.isTop ? 38 : -38)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: pos.alignment)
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
        .animation(.spring(duration: 0.25), value: model.phase)
    }

    private var label: String {
        if case .working(let m) = model.phase { return m }
        return ""
    }
}

/// Where the pill sits: any edge or corner of the screen.
enum PillPosition: String, CaseIterable, Identifiable {
    case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight
    var id: String { rawValue }

    var title: String {
        switch self {
        case .topLeft: return "Top left"
        case .top: return "Top centre"
        case .topRight: return "Top right"
        case .left: return "Left"
        case .right: return "Right"
        case .bottomLeft: return "Bottom left"
        case .bottom: return "Bottom centre"
        case .bottomRight: return "Bottom right"
        }
    }

    /// Column and row on a 3×3 grid, 0...2, with row 0 at the bottom.
    var cell: (col: Int, row: Int) {
        switch self {
        case .topLeft: return (0, 2)
        case .top: return (1, 2)
        case .topRight: return (2, 2)
        case .left: return (0, 1)
        case .right: return (2, 1)
        case .bottomLeft: return (0, 0)
        case .bottom: return (1, 0)
        case .bottomRight: return (2, 0)
        }
    }

    init(col: Int, row: Int) {
        self = Self.allCases.first { $0.cell == (col, row) } ?? .bottom
    }

    var isTop: Bool { cell.row == 2 }

    var alignment: Alignment {
        let h: [HorizontalAlignment] = [.leading, .center, .trailing]
        let v: [VerticalAlignment] = [.bottom, .center, .top]
        return Alignment(horizontal: h[cell.col], vertical: v[cell.row])
    }

    /// Which way the hint grows so it stays on screen.
    var textAlignment: Alignment { [.leading, .center, .trailing][cell.col] }
}

/// Owns the floating pill's panel. It never takes focus, so whatever app you're typing in
/// keeps the cursor. Drag the pill and it snaps to the nearest edge or corner.
@MainActor
final class HUDController {
    let model = HUDModel()
    var pillEnabled = true { didSet { if model.phase == .idle { pillEnabled ? showIdle() : panel?.orderOut(nil) } } }
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var bag = Set<AnyCancellable>()
    private var grab: NSPoint?
    private var screen: NSScreen?

    var position: PillPosition = .bottom {
        didSet { model.position = position; fit(animated: true) }
    }
    /// Called when the person drops the pill somewhere new.
    var onMoved: (PillPosition) -> Void = { _ in }

    init() {
        model.onDrag = { [weak self] ended in self?.drag(ended: ended) }
    }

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
            .frame(width: panelSize.width, height: panelSize.height))
        hosting.sizingOptions = []
        panel.contentView = hosting
        return panel
    }

    private func drag(ended: Bool) {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if !ended {
            if grab == nil {
                grab = NSPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
                model.dragging = true
            }
            if let g = grab { panel.setFrameOrigin(NSPoint(x: mouse.x - g.x, y: mouse.y - g.y)) }
            return
        }
        grab = nil
        model.dragging = false
        // Snap to the grid cell the pointer was dropped in; the middle of the screen counts as bottom.
        let target = NSScreen.screens.first { $0.frame.contains(mouse) } ?? panel.screen ?? NSScreen.main
        screen = target
        let f = target?.visibleFrame ?? .zero
        let col = min(2, max(0, Int((mouse.x - f.minX) / (f.width / 3))))
        let row = min(2, max(0, Int((mouse.y - f.minY) / (f.height / 3))))
        let p = (col, row) == (1, 1) ? PillPosition.bottom : PillPosition(col: col, row: row)
        if p == position { fit(animated: true) } else { position = p; onMoved(p) }
    }

    private func fit(animated: Bool = false) {
        guard let panel, grab == nil else { return }
        if let s = screen, !NSScreen.screens.contains(s) { screen = nil }
        let f = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let w = panelSize.width, h = panelSize.height
        let xs = [f.minX + 4, f.midX - w / 2, f.maxX - w - 4]
        let ys = [f.minY + 2, f.midY - h / 2, f.maxY - h - 2]
        let cell = position.cell
        let origin = NSPoint(x: xs[cell.col].rounded(), y: ys[cell.row].rounded())
        guard panel.frame.origin != origin || panel.frame.size != panelSize else { return }
        let rect = NSRect(origin: origin, size: panelSize)
        if animated {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.2
                c.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(rect, display: true)
            }
        } else {
            panel.setFrame(rect, display: true)
        }
    }
}
