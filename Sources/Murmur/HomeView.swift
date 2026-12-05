import SwiftUI

struct HomeView: View {
    @ObservedObject var store: Store
    let actions: AppActions

    enum Tab: String, CaseIterable { case today = "Today", history = "History" }
    @State private var tab: Tab = .today
    @State private var searching = false
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .firstTextBaseline) {
                Text("Welcome back").font(.system(size: 30, weight: .bold)).tracking(-0.6)
                Spacer()
                HStack(spacing: 6) {
                    Text("Hold").foregroundStyle(Theme.soft)
                    KeyCap(text: store.hotKey.title)
                    Text("to dictate").foregroundStyle(Theme.soft)
                }
                .font(.system(size: 13))
            }

            if !store.hasAccessibility { accessibilityNote }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    dictations.frame(minWidth: 480)
                    stats.frame(width: 250)
                }
                VStack(alignment: .leading, spacing: 20) {
                    stats
                    dictations
                }
            }
        }
    }

    // MARK: Stats panel

    private var streak: Int {
        let cal = Calendar.current
        let days = Set(store.history.map { cal.startOfDay(for: $0.date) })
        var day = cal.startOfDay(for: Date())
        if !days.contains(day) { day = cal.date(byAdding: .day, value: -1, to: day)! }
        var n = 0
        while days.contains(day) { n += 1; day = cal.date(byAdding: .day, value: -1, to: day)! }
        return n
    }

    private var stats: some View {
        let words = store.history.reduce(0) { $0 + $1.wordCount }
        let speech = store.history.reduce(0.0) { $0 + $1.duration }
        let wpm = speech > 5 ? Int(Double(words) / (speech / 60)) : 0
        let fillers = store.history.reduce(0) { $0 + $1.fillers }
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                statLine(Self.compact(words), "total words")
                statLine(wpm > 0 ? "\(wpm)" : "–", "wpm")
                statLine("\(streak)", streak == 1 ? "day streak" : "day streak")
            }
            .padding(20)
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("\(fillers)").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.pink)
                    Text("fillers removed").font(.system(size: 15, weight: .semibold))
                }
                Text("Every um, uh and you know that cleanup took out for you.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
            .padding(20)
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(store.engine.shortTitle).font(.system(size: 15, weight: .semibold))
                Text(store.engineStatus ?? "Runs offline on this Mac. Nothing is uploaded.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.panel))
    }

    private func statLine(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(value).font(.system(size: 28, weight: .bold)).tracking(-0.5)
            Text(label).font(.system(size: 15)).foregroundStyle(Theme.soft)
        }
    }

    static func compact(_ n: Int) -> String {
        n >= 1000 ? String(format: n >= 10_000 ? "%.0fK" : "%.1fK", Double(n) / 1000) : "\(n)"
    }

    private var accessibilityNote: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill").foregroundStyle(Theme.pink)
            Text("Murmur can't paste for you yet. Turn on Accessibility and text will appear where you're typing.")
                .font(.system(size: 13))
            Spacer()
            Button("Turn on", action: actions.openAccessibility).buttonStyle(PillButtonStyle(filled: true))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }

    // MARK: Dictations

    private var items: [Transcript] {
        let cal = Calendar.current
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return store.history.filter { t in
            (tab == .history || cal.isDateInToday(t.date)) &&
            (q.isEmpty || (t.text + " " + t.raw + " " + t.app).lowercased().contains(q))
        }
    }

    private var groups: [(String, [Transcript])] {
        guard tab == .history else { return items.isEmpty ? [] : [("", items)] }
        let cal = Calendar.current
        let f = DateFormatter()
        f.dateFormat = "EEEE, d MMMM"
        var out: [(String, [Transcript])] = []
        for t in items {
            let label = cal.isDateInToday(t.date) ? "Today" : cal.isDateInYesterday(t.date) ? "Yesterday" : f.string(from: t.date)
            if out.last?.0 == label { out[out.count - 1].1.append(t) } else { out.append((label, [t])) }
        }
        return out
    }

    private var dictations: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        Button { tab = t } label: {
                            Text(t == .today ? "Today's dictations" : "History")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 12).frame(height: 30)
                                .foregroundStyle(tab == t ? Theme.ink : Theme.soft)
                                .background(RoundedRectangle(cornerRadius: 7).fill(tab == t ? Theme.ground : Color.clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.panel))

                Spacer()
                if searching {
                    TextField("Search", text: $query)
                        .textFieldStyle(.plain).font(.system(size: 13))
                        .padding(.horizontal, 10).frame(width: 200, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                }
                Button {
                    searching.toggle()
                    if !searching { query = "" }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass").frame(width: 30, height: 30)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.soft)
                .accessibilityLabel(searching ? "Close search" : "Search dictations")
            }

            if store.history.isEmpty {
                empty("Your dictations will show up here",
                      "Click into any text box, hold \(store.hotKey.title) and start talking. Or click the pill at the bottom of your screen.")
            } else if items.isEmpty {
                empty(query.isEmpty ? "Nothing dictated today yet" : "No matches",
                      query.isEmpty ? "Earlier dictations are under History." : "No dictations match that search.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.0) { group in
                        if !group.0.isEmpty {
                            Text(group.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.soft)
                                .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 4)
                        }
                        ForEach(Array(group.1.enumerated()), id: \.element.id) { i, t in
                            if i > 0 { Rectangle().fill(Theme.line).frame(height: 1) }
                            DictationRow(t: t, store: store, actions: actions)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.ground))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
            }
        }
    }

    private func empty(_ title: String, _ body: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform").font(.system(size: 26)).foregroundStyle(Theme.pink)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(body).font(.system(size: 13)).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
            Button("Try it now", action: actions.startDictation).buttonStyle(PillButtonStyle(filled: true)).padding(.top, 6)
        }
        .frame(maxWidth: .infinity).padding(36)
        .background(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [5])))
    }
}

/// One dictation: time on the left, text in the middle, actions on hover.
struct DictationRow: View {
    let t: Transcript
    @ObservedObject var store: Store
    let actions: AppActions
    @State private var hovering = false
    @State private var original = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 12).monospacedDigit())
                if !t.app.isEmpty { Text(t.app).font(.system(size: 11)).lineLimit(1) }
            }
            .foregroundStyle(Theme.soft)
            .frame(width: 70, alignment: .leading)
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                if original {
                    Text("Original").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.pink)
                    Text(t.raw).foregroundStyle(Theme.soft)
                } else {
                    Text(t.text)
                }
            }
            .font(.system(size: 14))
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                iconButton(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy") {
                    Paster.copy(t.text)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                }
                .foregroundStyle(copied ? Theme.green : Theme.soft)
                Menu {
                    Button(original ? "Show cleaned text" : "Show original") { original.toggle() }
                    Button("Paste again") { actions.pasteAgain(t) }
                    Button("Copy original") { Paster.copy(t.raw) }
                    Divider()
                    Text("\(t.wordCount) words · \(t.style) · \(t.engine)")
                    Divider()
                    Button("Delete", role: .destructive) { withAnimation { store.delete(t) } }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(Theme.soft)
                .accessibilityLabel("More actions")
            }
            .opacity(hovering || copied ? 1 : 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(hovering ? Theme.panel.opacity(0.6) : Color.clear)
        .onHover { hovering = $0 }
    }

    private func iconButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
