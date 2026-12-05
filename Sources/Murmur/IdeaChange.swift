import Foundation
import FoundationModels

/// Handles a speaker changing their mind about a whole idea:
/// "Let's order pizza. Actually, no, let's get tacos instead." -> "Let's get tacos for the team."
///
/// A rule finds the change ("scratch that", "never mind", "on second thought"…). Then the on-device
/// model gets one small job: merge what was said first with what was said instead. If its answer
/// doesn't check out, only the new idea is kept.
enum IdeaChange {
    /// Phrases that mean "throw away what I just said". Plain "actually" isn't one:
    /// "Actually, it's a great office" isn't a correction.
    static let cue = try! NSRegularExpression(pattern: #"""
        (?ix) (^|[.!?;,]\s+|\s+-+\s+)                                    # starts a sentence or clause
        ( (?:(?:wait|hmm+|um+|uh+|oh|no|nah|okay|ok|actually)[,.]?\s+)*     # "Hmm, ", "Wait, no, "
          (?: scratch\ that | never\s?mind | forget\ (?:that|it|what\ i\ said) | on\ second\ thoughts?
            | i(?:'ve|\ have)?\ changed\ my\ mind | changed\ my\ mind | ignore\ that | strike\ that | delete\ that
            | sorry,?\ i\ meant? | let\ me\ rephrase(?:\ that)? | let\ me\ start\ over | actually,?\ (?:no|nah|wait)\b
            | no,?\ wait\b | wait,?\ no\b | or\ actually | actually,?\ you\ know\ what )
          (?:[,.!]?\s+(?:(?:no|nah|actually|wait|instead|i\ changed\ my\ mind)[,.!]?\s+)*|[,.!]?$) )
        """#)

    /// The text with every change of mind resolved.
    static func resolve(_ input: String) async -> String {
        var text = input
        for _ in 0..<4 {
            guard let m = cue.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let boundary = Range(m.range(at: 1), in: text), let cueRange = Range(m.range(at: 2), in: text) else { break }
            // What came before: the sentence the abandoned idea is in.
            let before = text[..<boundary.lowerBound]
            let sentenceStart = before.lastIndex(where: { ".!?\n".contains($0) }).map { text.index(after: $0) } ?? text.startIndex
            let prefix = String(text[..<sentenceStart])
            let old = text[sentenceStart..<boundary.lowerBound].trimmingCharacters(in: .whitespaces)
            // What came instead: up to the end of its sentence. Anything after is a separate thought.
            let rest = text[cueRange.upperBound...]
            let end = rest.firstIndex(where: { ".!?\n".contains($0) }).map { rest.index(after: $0) } ?? rest.endIndex
            let new = String(rest[..<end]).trimmingCharacters(in: .whitespaces)
            let suffix = String(rest[end...])
            guard !new.isEmpty else { text = prefix + old + suffix; continue }
            let merged = old.isEmpty ? new : await merge(old: old, new: new)
            text = (prefix.isEmpty ? "" : prefix.trimmingCharacters(in: .whitespaces) + " ") + capitalized(merged) + suffix
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func capitalized(_ s: String) -> String {
        guard let f = s.first, f.isLowercase else { return s }
        return f.uppercased() + s.dropFirst()
    }

    private static let instructions = """
    You edit one sentence. A speaker said FIRST, then corrected it with CHANGE. Rewrite FIRST with the \
    change applied: replace the parts CHANGE replaces, and keep every other part of FIRST (who, what, \
    for whom, where) unless CHANGE drops it. Remove the word "instead". Never add anything new. \
    Output only the rewritten sentence.

    FIRST: Book a table for six at the Italian place
    CHANGE: let's do the sushi bar instead
    Output: Book a table for six at the sushi bar.

    FIRST: Can you move the logout button to the top of the sidebar?
    CHANGE: put it in the account menu
    Output: Can you move the logout button to the account menu?

    FIRST: We should hire a contractor for the redesign.
    CHANGE: let's just do it ourselves.
    Output: Let's just do the redesign ourselves.

    FIRST: Let's take the train to Boston for the conference
    CHANGE: let's drive instead.
    Output: Let's drive to Boston for the conference.

    FIRST: Write the summary in bullet points
    CHANGE: make it a short paragraph.
    Output: Write the summary as a short paragraph.

    FIRST: Send the invoice to Mark in accounting
    CHANGE: send it to Jen
    Output: Send the invoice to Jen in accounting.

    FIRST: Make the background blue
    CHANGE: leave the background and change the font to serif.
    Output: Leave the background and change the font to serif.
    """

    /// One sentence that keeps the new idea, or just the new idea if the model isn't available or goes wrong.
    static func merge(old: String, new: String) async -> String {
        guard case .available = SystemLanguageModel.default.availability else { return new }
        do {
            let session = LanguageModelSession(instructions: instructions)
            let r = try await session.respond(to: "FIRST: \(old)\nCHANGE: \(new)", options: GenerationOptions(temperature: 0))
            let out = Cleaner.strip(r.content).replacingOccurrences(of: #"^(?i)output:\s*"#, with: "", options: .regularExpression)
            let ok = isFaithful(out, old: old, new: new)
            if ProcessInfo.processInfo.environment["MURMUR_DEBUG"] != nil { NSLog("merge [\(old)] + [\(new)] -> [\(out)] ok=\(ok)") }
            return ok ? out : new
        } catch {
            if ProcessInfo.processInfo.environment["MURMUR_DEBUG"] != nil { NSLog("merge failed: \(error)") }
            return new
        }
    }

    /// The merge must be built from the speaker's words, keep most of the new idea, and not bring back the change words.
    static func isFaithful(_ out: String, old: String, new: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init)
        }
        let o = words(out), n = Set(words(new).filter { $0.count > 2 }), spoken = Set(words(old) + words(new))
        guard !o.isEmpty, o.count <= words(old).count + words(new).count + 2 else { return false }
        if cue.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)) != nil { return false }
        let invented = o.filter { !spoken.contains($0) && $0.count > 3 }.count
        let keptNew = n.isEmpty ? 1 : Double(n.filter { o.contains($0) }.count) / Double(n.count)
        return invented <= 1 && keptNew >= 0.6
    }
}
