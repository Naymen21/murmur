import AppKit

if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--test" {
    let sem = DispatchSemaphore(value: 0)
    Task { await SelfTest.run(path: CommandLine.arguments[2]); sem.signal() }
    sem.wait()
    exit(0)
}

if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--test-clean" {
    let sem = DispatchSemaphore(value: 0)
    // --test-clean "text" [Clean|Formal|Casual|Bullet points]: cleans it as if Whisper had transcribed it.
    let style = CommandLine.arguments.count >= 4 ? CleanupStyle(rawValue: CommandLine.arguments[3]) ?? .clean : .clean
    let vocab = CommandLine.arguments.count >= 5 ? CommandLine.arguments[4].split(separator: ",").map(String.init) : []
    Task { print(await Cleaner.clean(CommandLine.arguments[2], style: style, vocabulary: vocab, punctuated: true)); sem.signal() }
    sem.wait()
    exit(0)
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-webmail" {
    let cases: [(String, String?)] = [
        ("Inbox (3) - sam@gmail.com - Gmail", "Gmail"),
        ("Re: Budget - sam@gmail.com - Gmail - Google Chrome", "Gmail"),
        ("Mail - Sam Lee - Outlook", "Outlook"),
        ("Inbox | Proton Mail", "Proton Mail"),
        ("How to use Gmail filters - YouTube", nil),
        ("Outlook vs Gmail: which is better? - The Verge", nil),
        ("Apple", nil),
    ]
    var failed = 0
    for (title, expected) in cases {
        let got = WebApp.site(fromTitle: title)
        if got != expected { failed += 1; print("FAIL \(title) -> \(got ?? "nil")") }
    }
    print(failed == 0 ? "all \(cases.count) webmail cases pass" : "\(failed) failed")
    exit(failed == 0 ? 0 : 1)
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-strip" {
    let cases: [(String, String)] = [
        ("Sure, here is the cleaned text:\n\nCan you just give me all the information so I can just copy and paste it?",
         "Can you just give me all the information so I can just copy and paste it?"),
        ("Sure, here's the cleaned text:\n\nFor all the titles, can you just combine them into one big thing so I can just copy paste it?",
         "For all the titles, can you just combine them into one big thing so I can just copy paste it?"),
        ("Certainly! Here’s the edited version: Let's meet at 3 p.m.", "Let's meet at 3 p.m."),
        ("Here is your transcript, cleaned up:\nSend the report.\n\nLet me know if you need anything else!", "Send the report."),
        ("Cleaned text: Buy milk.", "Buy milk."),
        ("\"Call me later.\"", "Call me later."),
        ("Sure.\n\nI'll be there at five.", "I'll be there at five."),
        // Must stay untouched:
        ("Sure, I can make it on Friday.", "Sure, I can make it on Friday."),
        ("Here's the plan: we ship on Monday.", "Here's the plan: we ship on Monday."),
        ("Okay, so the budget is approved.", "Okay, so the budget is approved."),
        ("- Book dentist\n- Renew passport", "- Book dentist\n- Renew passport"),
    ]
    var failed = 0
    for (input, expected) in cases {
        let got = Cleaner.strip(input)
        if got != expected { failed += 1; print("FAIL:\n  in:  \(input.debugDescription)\n  got: \(got.debugDescription)\n  want: \(expected.debugDescription)") }
    }
    print(failed == 0 ? "all \(cases.count) strip cases pass" : "\(failed) of \(cases.count) failed")
    exit(failed == 0 ? 0 : 1)
}

if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--test-whisper" {
    let model = CommandLine.arguments.count >= 4 ? CommandLine.arguments[3] : "small"
    let sem = DispatchSemaphore(value: 0)
    Task { await SelfTest.runWhisper(path: CommandLine.arguments[2], model: model); sem.signal() }
    sem.wait()
    exit(0)
}

if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--snapshot" {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        Snapshot.run(dir: CommandLine.arguments[2])
    }
    exit(0)
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-doubletap" {
    let ok = MainActor.assumeIsolated { SelfTest.runDoubleTap() }
    exit(ok ? 0 : 1)
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-shortcuts" {
    SelfTest.runShortcuts()
    exit(0)
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-pill" {
    // Runs the pill through a whole dictation (live levels, progress, done, hover). A crash means a bug.
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let hud = HUDController()
        hud.showIdle()
        var t = 0
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
            MainActor.assumeIsolated {
                t += 1
                switch t {
                case 10: hud.show(.listening)
                case 11..<90: hud.model.push(level: Float.random(in: 0...1))
                case 90: hud.show(.transcribing)
                case 110: hud.show(.cleaning)
                case 130: hud.show(.done("Pasted")); hud.hide(after: 0.5)
                case 160: hud.model.hovering = true
                case 175: hud.model.hovering = false
                case 185: hud.show(.error("Microphone access is off. Turn it on in System Settings."))
                case 215: hud.hide()
                case 220..<236: // every position, idle then hovered
                    let all = PillPosition.allCases
                    let i = (t - 220) / 2
                    if (t - 220) % 2 == 0 { hud.position = all[i % all.count]; hud.model.hovering = false } else { hud.model.hovering = true }
                case 236: hud.position = .left; hud.show(.listening)
                case 237..<244: hud.model.push(level: Float.random(in: 0...1))
                case 244: hud.show(.transcribing)
                case 246: hud.position = .right; hud.show(.done("Pasted"))
                case 248: hud.show(.error("Something went wrong, shown sideways"))
                case 240 + 9: hud.position = .bottom; hud.hide(); hud.model.hovering = false
                case 260: timer.invalidate(); print("pill ok"); exit(0)
                default: break
                }
            }
        }
        app.run()
    }
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--test-fullscreen" {
    // Opens the main window, goes full screen and back, then exits. A crash means the bug is back.
    MainActor.assumeIsolated {
        Store.ephemeral = true
        let app = NSApplication.shared
        let controller = MainWindowController()
        controller.show(store: Store.shared, actions: AppActions(startDictation: {}, pasteAgain: { _ in },
                                                                 openAccessibility: {}, installWhisper: {}))
        let w = NSApp.windows.first { $0.title == "Murmur" }!
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { w.toggleFullScreen(nil) }
        let hud = HUDController()
        hud.showIdle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { hud.show(.listening) }
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { if hud.model.phase == .listening { hud.model.push(level: Float.random(in: 0...1)) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { hud.show(.transcribing) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { hud.show(.done("Pasted")); hud.hide(after: 0.5) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            print("full screen:", w.styleMask.contains(.fullScreen)); w.toggleFullScreen(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
            print("back to window:", !w.styleMask.contains(.fullScreen)); exit(0)
        }
        app.run()
    }
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1].hasPrefix("--") {
    FileHandle.standardError.write("Unknown option \(CommandLine.arguments[1])\n".data(using: .utf8)!)
    exit(2)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
