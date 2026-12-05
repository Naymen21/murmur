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
    var vertical = false
    var body: some View {
        // 30 frames a second is smooth for this and half the work of a 60 or 120 Hz screen.
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let outer = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            let bars = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
            outer {
                Circle().fill(Theme.pink).frame(width: 8, height: 8)
                    .opacity(0.55 + 0.45 * (0.5 + 0.5 * sin(t * 5)))
                bars {
                    ForEach(0..<(vertical ? 12 : 18), id: \.self) { i in
                        let phase = sin(t * 7 - Double(i) * 0.42)
                        let len = 4 + 9 * (0.5 + 0.5 * phase)
                        Capsule().fill(.white.opacity(0.55 + 0.45 * (0.5 + 0.5 * phase)))
                            .frame(width: vertical ? len : 2.5, height: vertical ? 2.5 : len)
                    }
                }
                .frame(width: vertical ? 18 : nil, height: vertical ? nil : 18)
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
            // The hint floats next to the pill without moving it: beside it on the left and right
            // edges, below it at the top of the screen, above it everywhere else.
            .overlay(alignment: pos.hintAlignment) {
                if idle && model.hovering && !model.dragging {
                    Text(model.doubleTapTitle.isEmpty ? "Click or hold \(model.hotKeyTitle) to dictate"
                         : "Click, hold \(model.hotKeyTitle), or double-press \(model.doubleTapTitle)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(ink))
                        .fixedSize()
                        .offset(x: pos.isVertical ? (pos.cell.col == 0 ? 40 : -40) : 0,
                                y: pos.isVertical ? 0 : (pos.isTop ? 38 : -38))
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: pos.alignment)
    }

    /// On the left and right edges the pill stands upright. Messages with text stay sideways.
    private var vertical: Bool {
        guard model.position.isVertical else { return false }
        switch model.phase {
        case .working, .error: return false
        default: return true
        }
    }

    @ViewBuilder private var pill: some View {
        let v = vertical
        let stack = v ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        let bars = v ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        let thick: CGFloat = model.phase == .idle ? (model.hovering ? 30 : 16) : 32
        let pad: CGFloat = model.phase == .idle ? (model.hovering ? 16 : 12) : 14
        stack {
            switch model.phase {
            case .idle:
                Image(systemName: "mic.fill").font(.system(size: model.hovering ? 12 : 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(model.hovering ? 1 : 0.75))
            case .listening:
                Circle().fill(Theme.pink).frame(width: 8, height: 8)
                bars {
                    ForEach(Array(model.levels.suffix(v ? 12 : 18).enumerated()), id: \.offset) { _, level in
                        let len = max(3, CGFloat(level) * 18)
                        Capsule().fill(.white).frame(width: v ? len : 2.5, height: v ? 2.5 : len)
                    }
                }
                .frame(width: v ? 18 : nil, height: v ? nil : 18)
                .animation(.linear(duration: 0.08), value: model.levels)
                Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.8))
            case .transcribing, .cleaning:
                // The same bars you just saw while talking, now rippling: no spinner, no changing
                // labels and no change in size, so finishing feels like one continuous motion.
                ThinkingWave(vertical: v)
            case .working:
                ProgressView().controlSize(.mini).tint(.white)
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
            case .done(let m):
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(red: 0.24, green: 0.84, blue: 0.55))
                if !v { Text(m).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1) }
            case .error(let m):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.yellow)
                Text(m).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(2).frame(maxWidth: 300)
            }
        }
        .padding(v ? .vertical : .horizontal, pad)
        .frame(width: v ? thick : nil, height: v ? nil : thick)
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
    /// The middle of the left and right edges, where the pill stands upright.
    var isVertical: Bool { cell.row == 1 }

    var hintAlignment: Alignment {
        if isVertical { return cell.col == 0 ? .leading : .trailing }
        return Alignment(horizontal: textAlignment.horizontal, vertical: isTop ? .top : .bottom)
    }

    /// Size of the see-through panel the pill sits in.
    var panelSize: NSSize { isVertical ? NSSize(width: 420, height: 240) : NSSize(width: 460, height: 110) }

    /// Where the panel goes on a screen.
    func panelFrame(in f: NSRect) -> NSRect {
        let s = panelSize
        let xs = [f.minX + 4, f.midX - s.width / 2, f.maxX - s.width - 4]
        let ys = [f.minY + 2, f.midY - s.height / 2, f.maxY - s.height - 2]
        return NSRect(x: xs[cell.col].rounded(), y: ys[cell.row].rounded(), width: s.width, height: s.height)
    }

    /// Roughly where the pill itself rests, for the drag guides.
    func pillFrame(in f: NSRect) -> NSRect {
        let p = panelFrame(in: f)
        let w: CGFloat = isVertical ? 34 : 150, h: CGFloat = isVertical ? 150 : 34
        let xs = [p.minX + 8, p.midX - w / 2, p.maxX - w - 8]
        let ys = [p.minY + 8, p.midY - h / 2, p.maxY - h - 8]
        return NSRect(x: xs[cell.col], y: ys[cell.row], width: w, height: h)
    }

    /// The spot a drop at `point` snaps to. The middle of the screen counts as bottom centre.
    static func nearest(to point: NSPoint, in f: NSRect) -> PillPosition {
        let col = min(2, max(0, Int((point.x - f.minX) / (f.width / 3))))
        let row = min(2, max(0, Int((point.y - f.minY) / (f.height / 3))))
        return (col, row) == (1, 1) ? .bottom : PillPosition(col: col, row: row)
    }

    var alignment: Alignment {
        let h: [HorizontalAlignment] = [.leading, .center, .trailing]
        let v: [VerticalAlignment] = [.bottom, .center, .top]
        return Alignment(horizontal: h[cell.col], vertical: v[cell.row])
    }

    /// Which way the hint grows so it stays on screen.
    var textAlignment: Alignment { [.leading, .center, .trailing][cell.col] }
}

/// Faint boxes at every spot the pill can snap to, shown while you drag it.
/// The spot it will land in is highlighted.
@MainActor
final class GuideModel: ObservableObject {
    @Published var screen: NSRect = .zero
    @Published var target: PillPosition = .bottom
}

struct GuideView: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        let f = model.screen, target = model.target
        // One canvas draws every box: cheap, and it only redraws when the target changes.
        Canvas { ctx, _ in
            for p in PillPosition.allCases {
                let r = p.pillFrame(in: f)
                let rect = CGRect(x: r.minX - f.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
                let path = Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2, style: .circular)
                let on = p == target
                ctx.fill(path, with: .color(on ? Theme.pink.opacity(0.25) : .white.opacity(0.07)))
                // A soft dark edge under the line, so it shows on light and dark screens alike.
                ctx.stroke(path, with: .color(.black.opacity(0.2)), lineWidth: 3.5)
                ctx.stroke(path, with: .color(on ? Theme.pink : .white.opacity(0.75)),
                           style: StrokeStyle(lineWidth: on ? 2 : 1.5, dash: on ? [] : [6, 5]))
            }
        }
        .frame(width: f.width, height: f.height)
    }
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
    private var panelSize: NSSize { position.panelSize }
    private let guide = GuideModel()
    private var guidePanel: NSPanel?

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
        let hosting = NSHostingView(rootView: PillView(model: model))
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
            showGuides(at: mouse)
            return
        }
        grab = nil
        model.dragging = false
        guidePanel?.orderOut(nil)
        // Snap to the spot under the pointer.
        let target = NSScreen.screens.first { $0.frame.contains(mouse) } ?? panel.screen ?? NSScreen.main
        screen = target
        let p = PillPosition.nearest(to: mouse, in: target?.visibleFrame ?? .zero)
        if p == position { fit(animated: true) } else { position = p; onMoved(p) }
    }

    private func showGuides(at mouse: NSPoint) {
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let f = s.visibleFrame
        let gp: NSPanel
        if let existing = guidePanel { gp = existing } else {
            gp = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            gp.isOpaque = false
            gp.backgroundColor = .clear
            gp.hasShadow = false
            gp.ignoresMouseEvents = true
            gp.level = .statusBar
            gp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let hosting = NSHostingView(rootView: GuideView(model: guide))
            hosting.sizingOptions = []
            gp.contentView = hosting
            guidePanel = gp
        }
        if guide.screen != f { guide.screen = f; gp.setFrame(f, display: true) }
        let t = PillPosition.nearest(to: mouse, in: f)
        if guide.target != t { guide.target = t }
        if !gp.isVisible {
            gp.orderFrontRegardless()
            panel?.orderFrontRegardless()  // keep the pill above its guides
        }
    }

    private func fit(animated: Bool = false) {
        guard let panel, grab == nil else { return }
        if let s = screen, !NSScreen.screens.contains(s) { screen = nil }
        let f = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let rect = position.panelFrame(in: f)
        guard panel.frame != rect else { return }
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
