import AppKit
import Carbon.HIToolbox

/// A key you can double-press to start dictating. Only keys that never type anything on
/// their own are offered, so a double press can't clash with normal typing.
enum DoubleTapKey: String, CaseIterable, Identifiable {
    case off, globe, rightCommand, rightOption, control
    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .globe: return "🌐 Globe (fn)"
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        case .control: return "⌃ Control"
        }
    }

    var shortTitle: String {
        switch self {
        case .off: return ""
        case .globe: return "🌐"
        case .rightCommand: return "right ⌘"
        case .rightOption: return "right ⌥"
        case .control: return "⌃"
        }
    }

    fileprivate var keyCodes: Set<Int> {
        switch self {
        case .off: return []
        case .globe: return [kVK_Function]
        case .rightCommand: return [kVK_RightCommand]
        case .rightOption: return [kVK_RightOption]
        case .control: return [kVK_Control, kVK_RightControl]
        }
    }

    fileprivate var flag: NSEvent.ModifierFlags {
        switch self {
        case .off: return []
        case .globe: return .function
        case .rightCommand: return .command
        case .rightOption: return .option
        case .control: return .control
        }
    }

    /// Something else on this Mac that also reacts to this key, or nil if it's clear.
    var conflict: String? {
        let hi = UserDefaults(suiteName: "com.apple.HIToolbox")
        switch self {
        case .globe:
            switch hi?.object(forKey: "AppleFnUsageType") as? Int {
            case 1: return "Pressing 🌐 also switches your keyboard language. In Keyboard settings, set “Press 🌐 key to” to Do Nothing."
            case 2: return "Pressing 🌐 also opens Emoji & Symbols. In Keyboard settings, set “Press 🌐 key to” to Do Nothing."
            case 3: return "Pressing 🌐 also starts macOS Dictation. In Keyboard settings, set “Press 🌐 key to” to Do Nothing."
            case 0: break
            default:
                return "If pressing 🌐 opens emoji or switches languages on your Mac, set “Press 🌐 key to” to Do Nothing in Keyboard settings."
            }
            if Self.macDictationOn { return "macOS Dictation is on, and its shortcut can also be a double press of 🌐. Turn it off in Keyboard settings → Dictation." }
        case .control, .rightCommand:
            if Self.macDictationOn { return "macOS Dictation is on, and its shortcut can also be a double press of \(shortTitle). Turn it off in Keyboard settings → Dictation." }
        default: break
        }
        return nil
    }

    private static var macDictationOn: Bool {
        (UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleDictationAutoEnable") as? Int) == 1
    }
}

/// Watches one modifier key and reports a double press: `pressed(true)` on the second press,
/// `pressed(false)` when it's released, so holding the second press works as push-to-talk.
/// Seeing keys outside Murmur needs Accessibility permission.
@MainActor
final class DoubleTapDetector {
    var key: DoubleTapKey = .off { didSet { reset() } }
    var onPress: (_ pressed: Bool) -> Void = { _ in }

    /// Max time between the first release and the second press, and the longest a tap can be held.
    var window: TimeInterval = 0.35

    private var monitors: [Any] = []
    private var isDown = false
    private var downAt = Date.distantPast
    private var lastTapUp: Date?
    private var secondPressActive = false

    func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
            return e
        }) { monitors.append(l) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        reset()
    }

    private func reset() {
        isDown = false
        lastTapUp = nil
        if secondPressActive { secondPressActive = false; onPress(false) }
    }

    /// Exposed for tests: feed a key event description directly.
    func handle(keyCode: Int, flags: NSEvent.ModifierFlags, isKeyDown: Bool, at now: Date = Date()) {
        guard key != .off else { return }
        if isKeyDown {
            // Any real key press in between (like ⌘C) means this isn't a double tap.
            lastTapUp = nil
            return
        }
        guard key.keyCodes.contains(keyCode) else {
            // A different modifier changed: start over.
            lastTapUp = nil
            return
        }
        let others = flags.intersection([.command, .option, .control, .shift, .function]).subtracting(key.flag)
        let down = flags.contains(key.flag) && !isDown
        if down {
            isDown = true
            downAt = now
            guard others.isEmpty else { lastTapUp = nil; return }
            if let up = lastTapUp, now.timeIntervalSince(up) <= window {
                lastTapUp = nil
                secondPressActive = true
                onPress(true)
            }
        } else if isDown {
            isDown = false
            if secondPressActive {
                secondPressActive = false
                onPress(false)
            } else if now.timeIntervalSince(downAt) <= window {
                lastTapUp = now
            } else {
                lastTapUp = nil
            }
        }
    }

    private func handle(_ e: NSEvent) {
        handle(keyCode: Int(e.keyCode), flags: e.modifierFlags, isKeyDown: e.type == .keyDown)
    }
}
