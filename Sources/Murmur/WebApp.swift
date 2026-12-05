import AppKit
import ApplicationServices

/// Works out which website you're dictating into when the front app is a browser, so Gmail in
/// Safari gets the same treatment as the Mail app. It reads only the front window's title
/// (for example "Inbox (3) - Gmail"), never the page itself, and needs Accessibility permission.
enum WebApp {
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen", "com.kagi.kagimacOS",
    ]

    /// Email websites, matched against the end of the window title.
    private static let mailSites: [(name: String, title: String)] = [
        ("Gmail", "gmail"), ("Outlook", "outlook"), ("Yahoo Mail", "yahoo mail"), ("Proton Mail", "proton mail"),
        ("iCloud Mail", "icloud mail"), ("Fastmail", "fastmail"), ("Zoho Mail", "zoho mail"), ("Superhuman", "superhuman"),
    ]

    /// Email apps and sites. Unless you pick a style for one, they use Formal.
    static let mailApps: Set<String> = Set(["Mail", "Microsoft Outlook", "Spark", "Spark Desktop", "Airmail", "Mimestream",
                                            "Canary Mail", "Superhuman"]).union(mailSites.map(\.name))

    /// The name to use for the app you're in: the website's name for webmail in a browser, else the app's name.
    static func name(for app: NSRunningApplication) -> String? {
        guard let appName = app.localizedName else { return nil }
        guard let id = app.bundleIdentifier, browsers.contains(id), let title = frontWindowTitle(of: app) else { return appName }
        return site(fromTitle: title) ?? appName
    }

    /// The email site a browser window title belongs to. Titles look like "Inbox (3) - you@gmail.com - Gmail"
    /// or "Mail - Sam - Outlook", sometimes followed by the browser's name.
    static func site(fromTitle title: String) -> String? {
        let parts = title.lowercased().components(separatedBy: CharacterSet(charactersIn: "-–—|·"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for part in parts.suffix(3) {
            if let site = mailSites.first(where: { part == $0.title }) { return site.name }
        }
        return nil
    }

    private static func frontWindowTitle(of app: NSRunningApplication) -> String? {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.15)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let win = window else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }
}
