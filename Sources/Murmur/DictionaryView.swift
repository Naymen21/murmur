import SwiftUI

struct Field: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .padding(.horizontal, 11).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.ground))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
            .onSubmit(onSubmit)
    }
}

/// Simple wrapping row for word chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: width, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

struct DictionaryView: View {
    @ObservedObject var store: Store
    @State private var newWord = ""
    @State private var newFrom = ""
    @State private var newTo = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Dictionary",
                       subtitle: "Names and words Murmur should know. Whisper hears them as hints, and cleanup spells them your way.") { EmptyView() }
            Card {
                HStack {
                    Field(placeholder: "Add a name or term", text: $newWord, onSubmit: addWord)
                    Button("Add", action: addWord).buttonStyle(PillButtonStyle(filled: true)).disabled(newWord.isEmpty)
                }
                if store.vocabulary.isEmpty {
                    Text("No words yet. Try names of people, products or jargon you say often.")
                        .font(.system(size: 13)).foregroundStyle(Theme.soft)
                } else {
                    FlowLayout {
                        ForEach(store.vocabulary, id: \.self) { w in
                            HStack(spacing: 2) {
                                Text(w).font(.system(size: 14))
                                Button { store.vocabulary.removeAll { $0 == w } } label: {
                                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain).foregroundStyle(Theme.soft).accessibilityLabel("Remove \(w)")
                            }
                            .padding(.leading, 11).padding(.trailing, 3).frame(height: 30)
                            .background(Capsule().fill(Theme.panel))
                            .fixedSize()
                        }
                    }
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Replacements").font(.system(size: 18, weight: .bold))
                    Text("Swap what you say for what you mean, after cleanup.").font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
                ForEach(store.replacements) { r in
                    HStack {
                        Text("“\(r.from)”").foregroundStyle(Theme.soft)
                        Image(systemName: "arrow.right").font(.system(size: 11)).foregroundStyle(Theme.soft)
                        Text(r.to).fontWeight(.semibold)
                        Spacer()
                        Button { store.replacements.removeAll { $0.id == r.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.plain).foregroundStyle(Theme.danger).accessibilityLabel("Remove replacement")
                    }
                    .font(.system(size: 14))
                }
                HStack {
                    Field(placeholder: "When I say…", text: $newFrom)
                    Image(systemName: "arrow.right").foregroundStyle(Theme.soft)
                    Field(placeholder: "Write…", text: $newTo, onSubmit: addReplacement)
                    Button("Add", action: addReplacement).buttonStyle(PillButtonStyle()).disabled(newFrom.isEmpty || newTo.isEmpty)
                }
            }
        }
    }

    private func addWord() { store.addWord(newWord); newWord = "" }

    private func addReplacement() {
        guard !newFrom.isEmpty, !newTo.isEmpty else { return }
        store.replacements.append(Replacement(from: newFrom, to: newTo))
        newFrom = ""; newTo = ""
    }
}

struct SnippetsView: View {
    @ObservedObject var store: Store
    @State private var editing: UUID?
    @State private var draftCue = ""
    @State private var draftText = ""
    @State private var copied: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Snippets", subtitle: "Say a short cue on its own and Murmur pastes the full text.") {
                if editing == nil {
                    Button { draftCue = ""; draftText = ""; editing = UUID() } label: { Label("New snippet", systemImage: "plus") }
                        .buttonStyle(PillButtonStyle(filled: true))
                }
            }
            if let id = editing, !store.snippets.contains(where: { $0.id == id }) {
                editor(saveLabel: "Add snippet") {
                    store.snippets.insert(Snippet(cue: draftCue.trimmingCharacters(in: .whitespaces), text: draftText), at: 0)
                    editing = nil
                }
            }
            if store.snippets.isEmpty && editing == nil {
                VStack(spacing: 8) {
                    Image(systemName: "scissors").font(.system(size: 24)).foregroundStyle(Theme.pink)
                    Text("No snippets yet").font(.system(size: 15, weight: .semibold))
                    Text("Save your email sign-off, a booking link or a template, and insert it by saying its cue.")
                        .font(.system(size: 13)).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(36)
                .background(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [5])))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(store.snippets) { s in
                    if editing == s.id { editor(saveLabel: "Save") { save(s.id) } } else { row(s) }
                }
            }
        }
    }

    private func row(_ s: Snippet) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("“\(s.cue)”", systemImage: "mic").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(s.uses == 1 ? "used once" : "used \(s.uses) times").font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
            Text(s.text).font(.system(size: 14)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button(copied == s.id ? "Copied" : "Copy") {
                    Paster.copy(s.text); copied = s.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == s.id { copied = nil } }
                }
                .buttonStyle(PillButtonStyle(filled: true, color: copied == s.id ? Theme.green : nil))
                Button("Edit") { draftCue = s.cue; draftText = s.text; editing = s.id }.buttonStyle(PillButtonStyle())
                Button("Delete") { store.snippets.removeAll { $0.id == s.id } }.buttonStyle(PillButtonStyle(color: Theme.danger))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.ground))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
    }

    private func editor(saveLabel: String, onSave: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Field(placeholder: "Cue, e.g. “sign off”", text: $draftCue)
            TextEditor(text: $draftText)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 90)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.ground))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
            HStack {
                Button(saveLabel, action: onSave).buttonStyle(PillButtonStyle(filled: true))
                    .disabled(draftCue.trimmingCharacters(in: .whitespaces).isEmpty || draftText.isEmpty)
                Button("Cancel") { editing = nil }.buttonStyle(PillButtonStyle())
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
    }

    private func save(_ id: UUID) {
        if let i = store.snippets.firstIndex(where: { $0.id == id }) {
            store.snippets[i].cue = draftCue.trimmingCharacters(in: .whitespaces)
            store.snippets[i].text = draftText
        }
        editing = nil
    }
}

struct StyleView: View {
    @ObservedObject var store: Store

    private let examples: [CleanupStyle: String] = [
        .clean: "Can you send me the report by Thursday morning and loop in Priya?",
        .formal: "Could you please send me the report by Thursday morning and include Priya?",
        .casual: "Can you send me the report by Thursday morning? And loop in Priya.",
        .bullets: "- Send the report by Thursday morning\n- Loop in Priya",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Style", subtitle: "How Murmur cleans up what you say, and the tone it uses in each app.") {
                Toggle("AI cleanup", isOn: $store.cleanupEnabled).toggleStyle(.switch).tint(Theme.pink)
            }
            if !Cleaner.aiAvailable {
                Text(Cleaner.aiStatus).font(.system(size: 13)).foregroundStyle(Theme.soft)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Default style").font(.system(size: 16, weight: .bold))
                Text("You say: “um so can you send me the uh report by Friday, no sorry, by Thursday morning, and loop in Priya”")
                    .font(.system(size: 13)).foregroundStyle(Theme.soft)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(CleanupStyle.allCases, id: \.self) { style in
                        let on = store.defaultStyle == style
                        Button { store.defaultStyle = style } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(style.rawValue).font(.system(size: 15, weight: .bold))
                                    Spacer()
                                    Circle().fill(on ? Theme.pink : Color.clear).frame(width: 12, height: 12)
                                        .overlay(Circle().strokeBorder(on ? Theme.pink : Theme.line, lineWidth: 2))
                                }
                                Text(examples[style] ?? "").font(.system(size: 13)).foregroundStyle(Theme.soft)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.ground))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? Theme.pink : Theme.line, lineWidth: on ? 2 : 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                Text("Examples show what each style aims for. Real results vary a little.").font(.system(size: 12)).foregroundStyle(Theme.soft)
            }

            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Style by app").font(.system(size: 18, weight: .bold))
                    Text("Apps you dictate into appear here. Give each one its own tone.")
                        .font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
                if store.knownApps.isEmpty {
                    Text("Nothing here yet. Dictate into an app and it will show up.").font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
                ForEach(store.knownApps, id: \.self) { app in
                    HStack {
                        Text(app).font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.appStyles[app] ?? "default" },
                            set: { store.setStyle($0 == "default" ? nil : CleanupStyle(rawValue: $0), for: app) })) {
                            Text("Default (\(store.defaultStyle.rawValue))").tag("default")
                            ForEach(CleanupStyle.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                        }
                        .labelsHidden().frame(width: 190)
                    }
                    .frame(minHeight: 32)
                }
            }
        }
    }
}
