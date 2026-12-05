import AppKit
import Carbon.HIToolbox

/// A keyboard shortcut: one key plus Carbon modifier flags (cmdKey, optionKey, controlKey, shiftKey).
struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let standard = Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Shortcut.modifierMask
    }

    init(event: NSEvent) {
        self.init(keyCode: UInt32(event.keyCode), modifiers: Shortcut.carbon(event.modifierFlags))
    }

    static let modifierMask = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    static func carbon(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    /// Converts the NSEvent-style flags stored in macOS preferences (0x20000 shift, 0x40000 control…).
    static func carbon(cocoaFlags raw: Int) -> UInt32 {
        carbon(NSEvent.ModifierFlags(rawValue: UInt(raw)))
    }

    var command: Bool { modifiers & UInt32(cmdKey) != 0 }
    var option: Bool { modifiers & UInt32(optionKey) != 0 }
    var control: Bool { modifiers & UInt32(controlKey) != 0 }
    var shift: Bool { modifiers & UInt32(shiftKey) != 0 }

    var modifierSymbols: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
    }

    /// e.g. "⌥ Space", "⌃⇧ K", "F13".
    var title: String {
        let mods = modifierSymbols
        return mods.isEmpty ? keyName : "\(mods) \(keyName)"
    }

    var isFunctionKey: Bool { Shortcut.functionKeys[Int(keyCode)] != nil }

    var keyName: String {
        if let name = Shortcut.specialKeys[Int(keyCode)] { return name }
        if let f = Shortcut.functionKeys[Int(keyCode)] { return "F\(f)" }
        return Shortcut.character(for: keyCode)?.uppercased() ?? "Key \(keyCode)"
    }

    /// The character this key types on the current keyboard layout, with no modifiers.
    static func character(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete",
        kVK_ForwardDelete: "⌦", kVK_Escape: "Esc", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "Home", kVK_End: "End",
        kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_ANSI_KeypadEnter: "Enter", kVK_Help: "Help",
    ]

    static let functionKeys: [Int: Int] = [
        kVK_F1: 1, kVK_F2: 2, kVK_F3: 3, kVK_F4: 4, kVK_F5: 5, kVK_F6: 6, kVK_F7: 7, kVK_F8: 8,
        kVK_F9: 9, kVK_F10: 10, kVK_F11: 11, kVK_F12: 12, kVK_F13: 13, kVK_F14: 14, kVK_F15: 15,
        kVK_F16: 16, kVK_F17: 17, kVK_F18: 18, kVK_F19: 19, kVK_F20: 20,
    ]

    /// Keys that only change modifiers; pressing one alone is not a shortcut yet.
    static let modifierKeyCodes: Set<Int> = [
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function,
    ]
}
