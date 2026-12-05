import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Decides whether a shortcut is free to use, and if not, says what already owns it.
/// It looks in four places, cheapest first:
/// 1. Typing and editing keys every app relies on (⌘C, ⌥E, ⌃A…).
/// 2. macOS's own shortcuts (Spotlight, screenshots, Mission Control…), read from your
///    Keyboard Shortcuts settings so anything you changed or turned off is respected.
/// 3. Global shortcuts other running apps have registered.
/// 4. The menus of every app you have open (needs Accessibility).
enum ShortcutChecker {

    // MARK: 1. Typing and common app shortcuts

    private static let commandOnly: [Int: String] = [
        kVK_ANSI_A: "Select All", kVK_ANSI_B: "Bold", kVK_ANSI_C: "Copy", kVK_ANSI_D: "Duplicate or Bookmark",
        kVK_ANSI_E: "Use Selection for Find", kVK_ANSI_F: "Find", kVK_ANSI_G: "Find Next", kVK_ANSI_H: "Hide",
        kVK_ANSI_I: "Italic and Get Info", kVK_ANSI_J: "Jump to Selection", kVK_ANSI_K: "Insert Link",
        kVK_ANSI_L: "Go to Address Bar", kVK_ANSI_M: "Minimize", kVK_ANSI_N: "New", kVK_ANSI_O: "Open",
        kVK_ANSI_P: "Print", kVK_ANSI_Q: "Quit", kVK_ANSI_R: "Reload", kVK_ANSI_S: "Save", kVK_ANSI_T: "New Tab",
        kVK_ANSI_U: "Underline", kVK_ANSI_V: "Paste", kVK_ANSI_W: "Close Window", kVK_ANSI_X: "Cut",
        kVK_ANSI_Y: "History", kVK_ANSI_Z: "Undo", kVK_ANSI_Comma: "Settings", kVK_ANSI_Period: "Cancel",
        kVK_Tab: "switching apps", kVK_ANSI_Grave: "switching windows", kVK_Space: "Spotlight",
        kVK_ANSI_Minus: "Zoom Out", kVK_ANSI_Equal: "Zoom In", kVK_ANSI_LeftBracket: "Back",
        kVK_ANSI_RightBracket: "Forward", kVK_Return: "sending messages", kVK_Delete: "Move to Trash",
        kVK_LeftArrow: "jumping to the start of a line", kVK_RightArrow: "jumping to the end of a line",
        kVK_UpArrow: "jumping to the top", kVK_DownArrow: "jumping to the bottom",
    ]

    private static let commandShift: [Int: String] = [
        kVK_ANSI_Z: "Redo", kVK_ANSI_T: "Reopen Closed Tab", kVK_ANSI_N: "New Folder and New Private Window",
        kVK_ANSI_S: "Save As", kVK_ANSI_G: "Go to Folder", kVK_ANSI_LeftBracket: "Previous Tab",
        kVK_ANSI_RightBracket: "Next Tab", kVK_ANSI_Period: "Show Hidden Files", kVK_ANSI_A: "Applications",
        kVK_ANSI_D: "Desktop", kVK_ANSI_H: "Home", kVK_ANSI_Q: "Log Out", kVK_Delete: "Empty Trash",
        kVK_ANSI_O: "Documents", kVK_ANSI_U: "Utilities",
    ]

    private static let commandOption: [Int: String] = [
        kVK_Escape: "Force Quit", kVK_ANSI_H: "Hide Others", kVK_ANSI_M: "Minimize All",
        kVK_ANSI_W: "Close All", kVK_ANSI_I: "Inspector and Developer Tools", kVK_ANSI_V: "Move Item Here",
        kVK_ANSI_C: "Copy Path", kVK_ANSI_J: "JavaScript Console", kVK_ANSI_N: "New Smart Folder",
    ]

    private static let commandControl: [Int: String] = [
        kVK_ANSI_Q: "Lock Screen", kVK_ANSI_F: "Full Screen", kVK_Space: "Emoji and Symbols", kVK_ANSI_D: "Look Up",
    ]

    private static let textEditingControl: Set<Int> = [
        kVK_ANSI_A, kVK_ANSI_E, kVK_ANSI_K, kVK_ANSI_D, kVK_ANSI_F, kVK_ANSI_B, kVK_ANSI_N, kVK_ANSI_P,
        kVK_ANSI_H, kVK_ANSI_T, kVK_ANSI_O, kVK_ANSI_Y, kVK_ANSI_L, kVK_ANSI_V,
    ]

    private static let navigationKeys: Set<Int> = [
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
        kVK_Delete, kVK_ForwardDelete, kVK_Return, kVK_Tab,
    ]

    private static func typingConflict(_ s: Shortcut) -> String? {
        let key = Int(s.keyCode)
        let name = s.title
        if key == kVK_Escape && s.modifiers == 0 { return "Esc cancels a dictation in Murmur, so it can't start one too." }

        // Only modifiers that never type anything: no ⌘, ⌃ or ⌥.
        if !s.command && !s.control && !s.option {
            if s.isFunctionKey {
                if !s.shift, let f = Shortcut.functionKeys[key], f <= 12, !functionKeysAreStandard {
                    return "On your Mac \(s.keyName) controls things like brightness and volume unless you hold fn. Try F13–F20, or add a modifier like ⌃ or ⌥."
                }
                return nil
            }
            if navigationKeys.contains(key) { return "\(name) moves the cursor or edits text in every app." }
            return s.shift ? "\(name) types a capital letter or symbol." : "\(name) types a character. Add a modifier like ⌃ or ⌥."
        }
        if s.command && !s.option && !s.control && !s.shift {
            let what = commandOnly[key].map { "is \($0)" } ?? "is a menu command in many apps"
            return "\(name) \(what)."
        }
        if s.command && s.shift && !s.option && !s.control, let what = commandShift[key] {
            return "\(name) is \(what) in most apps."
        }
        if s.command && s.option && !s.control && !s.shift, let what = commandOption[key] {
            return "\(name) is \(what)."
        }
        if s.command && s.control && !s.option && !s.shift, let what = commandControl[key] {
            return "\(name) is \(what)."
        }
        if s.control && !s.command && !s.option && !s.shift {
            if textEditingControl.contains(key) { return "\(name) moves the cursor or edits text in text fields." }
            if key == kVK_Tab { return "\(name) switches tabs." }
        }
        if s.option && !s.command && !s.control && key != kVK_Space {
            if navigationKeys.contains(key) { return "\(name) jumps or deletes by word in text fields." }
            if !s.isFunctionKey { return "\(name) types a special character, like å or é." }
        }
        if s.shift && !s.command && !s.control && !s.option && navigationKeys.contains(key) {
            return "\(name) selects text."
        }
        return nil
    }

    /// True if F1–F12 act as standard function keys (System Settings → Keyboard).
    private static var functionKeysAreStandard: Bool {
        UserDefaults(suiteName: "com.apple.keyboard")?.bool(forKey: "fnState")
            ?? UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["com.apple.keyboard.fnState"] as? Bool
            ?? false
    }

    // MARK: 2. macOS shortcuts

    private struct SystemDefault { let name: String; let keyCode: Int; let flags: Int }
    private static let shift = 0x20000, control = 0x40000, option = 0x80000, command = 0x100000

    /// macOS's built-in shortcuts, by their ID in com.apple.symbolichotkeys. Your own
    /// settings override these (a changed key, or one you turned off).
    private static let systemDefaults: [Int: SystemDefault] = [
        7: .init(name: "Move focus to the menu bar", keyCode: kVK_F2, flags: control),
        8: .init(name: "Move focus to the Dock", keyCode: kVK_F3, flags: control),
        9: .init(name: "Move focus to the active window", keyCode: kVK_F4, flags: control),
        10: .init(name: "Move focus to the window toolbar", keyCode: kVK_F5, flags: control),
        11: .init(name: "Move focus to the floating window", keyCode: kVK_F6, flags: control),
        12: .init(name: "Turn keyboard access on or off", keyCode: kVK_F1, flags: control),
        13: .init(name: "Change the way Tab moves focus", keyCode: kVK_F7, flags: control),
        27: .init(name: "Move focus to the next window", keyCode: kVK_ANSI_Grave, flags: command),
        28: .init(name: "Save picture of screen as a file", keyCode: kVK_ANSI_3, flags: command | shift),
        29: .init(name: "Copy picture of screen to the clipboard", keyCode: kVK_ANSI_3, flags: command | shift | control),
        30: .init(name: "Save picture of selected area as a file", keyCode: kVK_ANSI_4, flags: command | shift),
        31: .init(name: "Copy picture of selected area to the clipboard", keyCode: kVK_ANSI_4, flags: command | shift | control),
        184: .init(name: "Screenshot and recording options", keyCode: kVK_ANSI_5, flags: command | shift),
        32: .init(name: "Mission Control", keyCode: kVK_UpArrow, flags: control),
        33: .init(name: "Application windows", keyCode: kVK_DownArrow, flags: control),
        36: .init(name: "Show Desktop", keyCode: kVK_F11, flags: 0),
        52: .init(name: "Turn Dock hiding on or off", keyCode: kVK_ANSI_D, flags: command | option),
        60: .init(name: "Select the previous input source", keyCode: kVK_Space, flags: control),
        61: .init(name: "Select the next input source", keyCode: kVK_Space, flags: control | option),
        64: .init(name: "Show Spotlight search", keyCode: kVK_Space, flags: command),
        65: .init(name: "Show Finder search window", keyCode: kVK_Space, flags: command | option),
        79: .init(name: "Move left a space", keyCode: kVK_LeftArrow, flags: control),
        81: .init(name: "Move right a space", keyCode: kVK_RightArrow, flags: control),
        98: .init(name: "Show Help menu", keyCode: kVK_ANSI_Slash, flags: command | shift),
        162: .init(name: "Show Accessibility controls", keyCode: kVK_F5, flags: command | option),
    ]

    /// Every macOS shortcut that's on right now, as (shortcut, name).
    static func systemShortcuts() -> [(Shortcut, String)] {
        var table: [Int: (Shortcut, String)] = [:]
        for (id, d) in systemDefaults {
            table[id] = (Shortcut(keyCode: UInt32(d.keyCode), modifiers: Shortcut.carbon(cocoaFlags: d.flags)), d.name)
        }
        let prefs = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        for (key, raw) in prefs {
            guard let id = Int(key), let entry = raw as? [String: Any] else { continue }
            let enabled = (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? Int) == 1)
            guard enabled else { table[id] = nil; continue }
            guard let params = (entry["value"] as? [String: Any])?["parameters"] as? [Int], params.count >= 3,
                  params[1] != 65535 else { continue }
            let name = systemDefaults[id]?.name ?? "A macOS keyboard shortcut"
            table[id] = (Shortcut(keyCode: UInt32(params[1]), modifiers: Shortcut.carbon(cocoaFlags: params[2])), name)
        }
        return Array(table.values)
    }

    // MARK: 3. Other apps' global shortcuts

    /// Tries to claim the shortcut for a moment. macOS refuses if another app already has it.
    private static func claimedByAnotherApp(_ s: Shortcut) -> Bool {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4D52_4348), id: 999) // 'MRCH'
        let status = RegisterEventHotKey(s.keyCode, s.modifiers, id, GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyExclusive), &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status == OSStatus(eventHotKeyExistsErr)
    }

    // MARK: 4. Menus of open apps

    /// Looks through the menu bar of every open app for the same shortcut. Needs Accessibility;
    /// returns nil without it. Runs off the main thread.
    static func appMenuConflict(_ s: Shortcut) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .map { ($0.processIdentifier, $0.localizedName ?? "An app") }
        let wantedChar = Shortcut.character(for: s.keyCode)?.uppercased()
        return await Task.detached(priority: .userInitiated) {
            for (pid, appName) in apps {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.4)
                guard let bar: AXUIElement = attribute(app, kAXMenuBarAttribute) else { continue }
                if let item = findItem(in: bar, matching: s, char: wantedChar, depth: 0) {
                    return "\(appName) uses \(s.title) for \(item)."
                }
            }
            return nil
        }.value
    }

    private static func findItem(in element: AXUIElement, matching s: Shortcut, char: String?, depth: Int) -> String? {
        guard depth < 4, let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) else { return nil }
        for child in children {
            if matches(child, s, char: char) {
                return (attribute(child, kAXTitleAttribute) as String?).map { "“\($0)”" } ?? "a menu command"
            }
            if let found = findItem(in: child, matching: s, char: char, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func matches(_ item: AXUIElement, _ s: Shortcut, char: String?) -> Bool {
        let axMods: Int = attribute(item, kAXMenuItemCmdModifiersAttribute) ?? -1
        guard axMods >= 0 else { return false }
        var mods: UInt32 = 0
        if axMods & 8 == 0 { mods |= UInt32(cmdKey) }      // 8 = no ⌘
        if axMods & 1 != 0 { mods |= UInt32(shiftKey) }
        if axMods & 2 != 0 { mods |= UInt32(optionKey) }
        if axMods & 4 != 0 { mods |= UInt32(controlKey) }
        if let key: Int = attribute(item, kAXMenuItemCmdVirtualKeyAttribute), key != 0 || char == nil {
            if UInt32(key) == s.keyCode && mods == s.modifiers { return true }
        }
        guard let cmdChar: String = attribute(item, kAXMenuItemCmdCharAttribute), !cmdChar.isEmpty,
              let char else { return false }
        // Menus show capital letters for ⇧ shortcuts; a plain capital with no ⇧ flag still means the key.
        return cmdChar.uppercased() == char && mods == s.modifiers
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        return value as? T
    }

    // MARK: All together

    /// The fast checks (1–3). Returns why the shortcut can't be used, or nil if it's free.
    static func quickCheck(_ s: Shortcut) -> String? {
        if let reason = typingConflict(s) { return reason }
        if let (_, name) = systemShortcuts().first(where: { $0.0 == s }) {
            return "\(s.title) is already a macOS shortcut: \(name). You can change that in System Settings → Keyboard → Keyboard Shortcuts."
        }
        if claimedByAnotherApp(s) { return "Another app on your Mac already uses \(s.title) as a global shortcut." }
        return nil
    }

    /// Every check, including open apps' menus.
    static func check(_ s: Shortcut) async -> String? {
        if let reason = quickCheck(s) { return reason }
        return await appMenuConflict(s)
    }
}
