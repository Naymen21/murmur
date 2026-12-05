import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Click "Change", press any key combination, and Murmur checks it before saving.
struct ShortcutRecorder: View {
    @ObservedObject var store: Store
    let actions: AppActions

    private enum Status: Equatable {
        case none, checking(Shortcut), taken(String), saved(Shortcut)
    }

    @State private var recording = false
    @State private var heldModifiers: UInt32 = 0
    @State private var status: Status = .none
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shortcut").font(.system(size: 14, weight: .semibold))
                    Text("Tap to start and stop, or hold while you talk").font(.system(size: 12)).foregroundStyle(Theme.soft)
                }
                Spacer()
                if recording {
                    Text(heldModifiers == 0 ? "Press keys…" : Shortcut(keyCode: 0, modifiers: heldModifiers).modifierSymbols + " …")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.pink)
                        .padding(.horizontal, 12).frame(minWidth: 120, minHeight: 30)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.pinkSoft))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.pink, lineWidth: 1.5))
                        .accessibilityLabel("Recording a new shortcut. Press keys, or Esc to cancel.")
                } else {
                    KeyCap(text: store.hotKey.title)
                }
                Button(recording ? "Cancel" : "Change") { recording ? stop(resume: true) : start() }
                    .buttonStyle(PillButtonStyle())
            }

            switch status {
            case .none:
                if recording {
                    message("keyboard", "Press the keys together. Esc cancels.", Theme.soft)
                } else if store.hotKey != .standard {
                    Button("Reset to \(Shortcut.standard.title)") { tryShortcut(.standard) }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.pink)
                }
            case .checking(let s):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking whether \(s.title) is free on your Mac…").font(.system(size: 12)).foregroundStyle(Theme.soft)
                }
            case .taken(let why):
                VStack(alignment: .leading, spacing: 4) {
                    message("xmark.octagon.fill", "This won't work. \(why)", Theme.danger)
                    Text("Your shortcut is still \(store.hotKey.title). Try one with ⌃ or ⌥, like ⌃⌥ M, or a key from F13 to F20.")
                        .font(.system(size: 12)).foregroundStyle(Theme.soft).padding(.leading, 22)
                }
            case .saved(let s):
                message("checkmark.circle.fill", "\(s.title) is free and saved. Hold it anywhere to dictate.", Theme.green)
            }

            if !store.hasAccessibility {
                Text("Turn on Accessibility so Murmur can also check the menus of your open apps.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
        }
        .padding(.vertical, 12)
        .onDisappear { if recording { stop(resume: true) } }
    }

    private func message(_ icon: String, _ text: String, _ color: Color) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(color)
    }

    private func start() {
        status = .none
        heldModifiers = 0
        recording = true
        actions.pauseHotKey(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                heldModifiers = Shortcut.carbon(event.modifierFlags)
                return nil
            }
            let shortcut = Shortcut(event: event)
            if shortcut.keyCode == UInt32(kVK_Escape) && shortcut.modifiers == 0 {
                stop(resume: true)
            } else {
                stop(resume: false)
                tryShortcut(shortcut)
            }
            return nil   // swallow the keys so they don't trigger anything else
        }
    }

    private func stop(resume: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        heldModifiers = 0
        if resume { actions.pauseHotKey(false) }
    }

    private func tryShortcut(_ s: Shortcut) {
        if s == store.hotKey {
            status = .saved(s)
            actions.pauseHotKey(false)
            return
        }
        if let why = ShortcutChecker.quickCheck(s) {
            status = .taken(why)
            actions.pauseHotKey(false)
            return
        }
        status = .checking(s)
        Task { @MainActor in
            let why = await ShortcutChecker.appMenuConflict(s)
            if let why {
                status = .taken(why)
            } else {
                store.hotKey = s
                status = .saved(s)
            }
            actions.pauseHotKey(false)
        }
    }
}
