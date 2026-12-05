//! Rule-based cleanup of a raw Whisper transcript: no model, runs in microseconds.
//!
//! The rules match the Mac app's rule-based cleanup (Sources/Murmur/Cleaner.swift):
//!
//! - removes filler words (um, uh, "you know,", "I mean,", "basically", "literally", "like" as a filler)
//!   and tag questions (", right?")
//! - keeps only the final time, day or date ("around 6, or no wait, 7" -> "around 7")
//! - resolves spoken self-corrections ("by Friday, no sorry, by Thursday" -> "by Thursday",
//!   "Let's order pizza. No wait, let's get tacos." -> "Let's get tacos.") and changes of mind
//!   ("... on second thought, ...", "... scratch that", "I changed my mind")
//! - removes stuttered repeats ("the the")
//! - fixes capitalization and ends the text with "." or "?" (questions are detected by their first word)
//! - spells dictionary terms exactly as you wrote them

use regex::Regex;
use std::sync::OnceLock;

/// Cleans up a transcript. `vocabulary` holds names and terms to spell exactly as given.
pub fn clean(raw: &str, vocabulary: &[String]) -> String {
    let text = remove_filler_phrases(&strip_annotations(raw));
    let mut toks = tokenize(&text);
    if toks.is_empty() {
        return String::new();
    }
    remove_fillers(&mut toks);
    apply_corrections(&mut toks);
    remove_repeats(&mut toks);
    capitalize(&mut toks);
    let joined = join(&toks);
    let with_terms = apply_vocabulary(&joined, vocabulary);
    finish_sentence(&with_terms)
}

/// Minimal tidy-up used when cleanup is turned off: annotations removed, spacing fixed.
pub fn minimal(raw: &str) -> String {
    join(&tokenize(&strip_annotations(raw)))
}

/// Regex rules, compiled once.
struct Rules {
    fillers: Vec<(Regex, &'static str)>,
    change: Regex,
    tag: Regex,
}

fn rules() -> &'static Rules {
    static RULES: OnceLock<Rules> = OnceLock::new();
    RULES.get_or_init(|| {
        let fillers = [
            (r"(?i)(^|[.!?]\s+)(?:so,?\s+)?like,\s*", "${1}"), // "Like, at 3." / "So like, I..." starting a sentence
            (r"(?i),\s*so\s+like,\s*", ", "),                    // "...Sarah, so like, I..."
            (r"(?i),\s*like,\s*", " "),                           // "we should, like, move..."
            (r"(?i)\b(maybe|around|about|at|for|in)\s+like\s+", "${1} "), // "around like 6:30" -> "around 6:30"
            (r"(?i)\b(?:you know|i mean),\s*", ""),
            (r"(?i)\b(?:basically|literally),?\s+", ""),
            (r"\s{2,}", " "),
        ]
        .into_iter()
        .map(|(p, t)| (Regex::new(p).expect("filler rule"), t))
        .collect();

        // A changed time, day or date: "at 7 or no wait 8" -> "at 8", "Monday, actually Tuesday" -> "Tuesday".
        let day = r"(?:mon|tues|wednes|thurs|fri|satur|sun)day";
        let month = r"(?:jan(?:uary)?|feb(?:ruary)?|march|april|may|june|july|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)";
        // Whisper writes small numbers as words ("around six"), so those count too.
        let time = r"(?:\d{1,2}(?::\d{2})?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)(?:\s?[ap]\.?m\.?)?(?:\s?o'clock)?|noon|midnight";
        let value = r"(?:DAY|MONTH\s+\d{1,2}(?:st|nd|rd|th)?|\d{1,2}(?:st|nd|rd|th)|TIME)"
            .replace("DAY", day)
            .replace("MONTH", month)
            .replace("TIME", time);
        let cue = r"(?:no|wait|actually|sorry|make (?:it|that)|i mean|let'?s say)";
        let then = r"(?:(?:let'?s|we could|we can|can we)\s+(?:do|say|go with|make it)\s+|how about\s+|make it\s+)?";
        let change = r"(?i)\b(?:maybe\s+)?VALUE[,?.]?\s+(?:or\s+)?CUE(?:[,.]?\s+CUE)*[,.]?\s+THEN(?:the\s+)?(?:maybe\s+)?(VALUE)\b"
            .replace("VALUE", &value)
            .replace("CUE", cue)
            .replace("THEN", then);

        Rules {
            fillers,
            change: Regex::new(&change).expect("change rule"),
            // Tag questions: "...on Friday, right?" -> "...on Friday." ("Is that right?" has no comma, so it stays.)
            tag: Regex::new(r"(?i),\s*(?:right|you know|okay|ok|yeah)\?").expect("tag rule"),
        }
    })
}

/// Filler phrases, changed times/dates and tag questions, removed on the raw text.
fn remove_filler_phrases(input: &str) -> String {
    let r = rules();
    let mut s = input.to_string();
    for (re, with) in &r.fillers {
        s = re.replace_all(&s, *with).into_owned();
    }
    s = r.change.replace_all(&s, "${1}").into_owned();
    while let Some(m) = r.tag.find(&s) {
        let before = &s[..m.start()];
        let sentence = before.rsplit(['.', '!', '?', '\n']).next().unwrap_or(before);
        let end = if is_question(sentence) { "?" } else { "." };
        s.replace_range(m.range(), end);
    }
    s.trim().to_string()
}

#[derive(Clone, Debug)]
struct Tok {
    lead: String,
    core: String,
    trail: String,
}

impl Tok {
    fn word(&self) -> String {
        self.core.to_lowercase().replace('\u{2019}', "'")
    }
    fn ends_sentence(&self) -> bool {
        self.trail.contains(['.', '!', '?'])
    }
    fn has_pause(&self) -> bool {
        self.trail.contains([',', '.', '!', '?', ';', ':', '\u{2014}'])
    }
    fn text(&self) -> String {
        format!("{}{}{}", self.lead, self.core, self.trail)
    }
}

/// Removes things Whisper writes for non-speech: "[BLANK_AUDIO]", "(music)", "*laughs*".
fn strip_annotations(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut skip_until: Option<char> = None;
    for c in s.chars() {
        if let Some(close) = skip_until {
            if c == close {
                skip_until = None;
            }
            continue;
        }
        match c {
            '[' => skip_until = Some(']'),
            '(' => skip_until = Some(')'),
            _ => out.push(c),
        }
    }
    let trimmed = out.trim();
    let lower = trimmed.to_lowercase();
    // A classic Whisper hallucination on near-silence.
    if lower.starts_with("thanks for watching") || lower.starts_with("thank you for watching") {
        return String::new();
    }
    out
}

fn tokenize(s: &str) -> Vec<Tok> {
    let mut toks: Vec<Tok> = Vec::new();
    for w in s.split_whitespace() {
        let chars: Vec<char> = w.chars().collect();
        let start = chars.iter().position(|c| c.is_alphanumeric());
        let Some(start) = start else {
            // Punctuation on its own ("Friday , then"): attach it to the previous word.
            if let Some(prev) = toks.last_mut() {
                if w.chars().all(|c| ",.!?;:".contains(c)) {
                    prev.trail.push_str(w);
                    continue;
                }
            }
            toks.push(Tok { lead: w.to_string(), core: String::new(), trail: String::new() });
            continue;
        };
        let end = chars.iter().rposition(|c| c.is_alphanumeric()).unwrap_or(start) + 1;
        toks.push(Tok {
            lead: chars[..start].iter().collect(),
            core: chars[start..end].iter().collect(),
            trail: chars[end..].iter().collect(),
        });
    }
    toks
}

/// Removes toks[i], keeping a sentence end it carried ("Thursday um." -> "Thursday.").
fn remove_tok(toks: &mut Vec<Tok>, i: usize) {
    let removed = toks.remove(i);
    if removed.ends_sentence() && i > 0 && !toks[i - 1].ends_sentence() {
        let end: String = removed.trail.chars().filter(|c| ".!?".contains(*c)).collect();
        toks[i - 1].trail = end;
    }
    if !removed.lead.is_empty() && i < toks.len() {
        toks[i].lead = format!("{}{}", removed.lead, toks[i].lead);
    }
}

const FILLERS: &[&str] = &[
    "um", "umm", "ummm", "uh", "uhh", "uhm", "erm", "er", "ah", "ahh", "hmm", "hmmm", "mm", "mmm", "mhm",
];

fn remove_fillers(toks: &mut Vec<Tok>) {
    let mut i = 0;
    while i < toks.len() {
        let w = toks[i].word();
        if FILLERS.contains(&w.as_str()) {
            remove_tok(toks, i);
            continue;
        }
        // "you know," and "I mean," used as fillers (followed by a comma).
        if i + 1 < toks.len() && toks[i + 1].trail.starts_with(',') {
            let next = toks[i + 1].word();
            if (w == "you" && next == "know") || (w == "i" && next == "mean") {
                toks[i + 1].trail = toks[i + 1].trail.trim_start_matches(',').to_string();
                remove_tok(toks, i + 1);
                remove_tok(toks, i);
                continue;
            }
        }
        // ", like," as a filler: "we should, like, ship it" -> "we should ship it".
        if w == "like" && toks[i].trail.starts_with(',') && i > 0 && toks[i - 1].trail.ends_with(',') {
            toks[i].trail = toks[i].trail.trim_start_matches(',').to_string();
            toks[i - 1].trail.pop();
            remove_tok(toks, i);
            continue;
        }
        i += 1;
    }
}

/// Cues that replace what came just before them with what follows.
const REPLACE_CUES: &[&[&str]] = &[
    &["sorry", "i", "meant"],
    &["sorry", "i", "mean"],
    &["actually", "nah"],
    &["actually", "wait"],
    &["or", "actually"],
    &["or", "no", "wait"],
    &["or", "wait"],
    &["no", "wait"],
    &["wait", "no"],
    &["no", "sorry"],
    &["sorry", "no"],
    &["no", "actually"],
    &["actually", "no"],
    &["or", "rather"],
    &["i", "mean"],
    &["i", "meant"],
];

/// Cues that mean "throw away what I just said": the sentence (or clause) before them is dropped.
/// Longer phrases come first.
const DELETE_CUES: &[&[&str]] = &[
    &["actually", "you", "know", "what"],
    &["forget", "what", "i", "said"],
    &["i", "have", "changed", "my", "mind"],
    &["i've", "changed", "my", "mind"],
    &["i", "changed", "my", "mind"],
    &["changed", "my", "mind"],
    &["let", "me", "rephrase", "that"],
    &["let", "me", "rephrase"],
    &["let", "me", "start", "over"],
    &["on", "second", "thoughts"],
    &["on", "second", "thought"],
    &["scratch", "that"],
    &["delete", "that"],
    &["strike", "that"],
    &["ignore", "that"],
    &["forget", "that"],
    &["forget", "it"],
    &["never", "mind"],
    &["nevermind"],
];

/// Words left over right after a cue ("no wait, actually, I mean ...").
const LEFTOVERS: &[&str] = &["no", "nah", "wait", "sorry", "actually", "instead", "okay", "ok", "oh", "um", "uh"];

/// Short words that only start a correction with a capital because Whisper began a new sentence.
const COMMON: &[&str] = &[
    "a", "an", "the", "by", "on", "at", "in", "to", "for", "with", "from", "and", "but", "so", "let's", "lets",
    "we", "we'll", "it", "it's", "this", "that", "my", "our", "your", "make", "send", "can", "just",
];

fn match_cue(toks: &[Tok], i: usize, cue: &[&str]) -> bool {
    i + cue.len() <= toks.len() && cue.iter().enumerate().all(|(k, w)| toks[i + k].word() == *w)
}

/// Start of the sentence that contains index `i` (the index after the previous sentence end).
fn sentence_start(toks: &[Tok], i: usize) -> usize {
    (0..i).rev().find(|&k| toks[k].ends_sentence()).map_or(0, |k| k + 1)
}

fn apply_corrections(toks: &mut Vec<Tok>) {
    for _ in 0..10 {
        if !apply_one_correction(toks) {
            break;
        }
    }
}

fn apply_one_correction(toks: &mut Vec<Tok>) -> bool {
    for i in 1..toks.len() {
        // A cue only counts after a pause: "Friday, no wait" but not "there's no wait time".
        if !toks[i - 1].has_pause() {
            continue;
        }
        let delete = DELETE_CUES.iter().find(|c| match_cue(toks, i, c));
        let replace = REPLACE_CUES.iter().find(|c| match_cue(toks, i, c));
        let Some(cue) = delete.or(replace) else { continue };
        let is_delete = delete.is_some();
        let cue_end = i + cue.len();

        // Skip leftover cue words: "no wait, actually, I mean Tuesday".
        let mut j = cue_end;
        loop {
            if j < toks.len() && LEFTOVERS.contains(&toks[j].word().as_str()) {
                j += 1;
            } else if j + 1 < toks.len() && toks[j].word() == "i" && toks[j + 1].word() == "mean" {
                j += 2;
            } else {
                break;
            }
        }

        // The part being corrected: the previous sentence if the cue starts a new one,
        // otherwise the current sentence up to the cue.
        let region_start = if toks[i - 1].ends_sentence() {
            sentence_start(toks, i - 1)
        } else {
            sentence_start(toks, i)
        };

        let corr_end = (j..toks.len()).find(|&k| toks[k].ends_sentence()).map_or(toks.len(), |k| k + 1);
        if is_delete && j < corr_end {
            toks.drain(region_start..j);
            return true;
        }
        if j >= corr_end {
            // Nothing after the cue: just drop the cue words.
            for k in (i..j).rev() {
                remove_tok(toks, k);
            }
            return true;
        }
        let mut correction: Vec<Tok> = toks[j..corr_end].to_vec();
        let target = correction[0].word();
        let found = (region_start..i).rev().find(|&k| toks[k].word() == target);
        // Replace from the matching word ("by Friday" -> "by Thursday"). Otherwise a short correction
        // replaces the last word ("Monday" -> "Tuesday") and a longer one replaces the whole idea.
        let cut = match found {
            Some(p) => p,
            None if correction.len() <= 3 => i - 1,
            None => region_start,
        };
        let rest: Vec<Tok> = toks[corr_end..].to_vec();
        toks.truncate(cut);

        // Mid-sentence, a correction like "By Thursday" shouldn't keep its capital B.
        if toks.last().is_some_and(|prev| !prev.ends_sentence()) && COMMON.contains(&target.as_str()) {
            correction[0].core = lower_first(&correction[0].core);
        }
        toks.extend(correction);
        toks.extend(rest);
        return true;
    }
    false
}

const ALLOWED_DOUBLES: &[&str] = &["that", "had", "bye", "no", "yeah", "ha", "very"];

fn remove_repeats(toks: &mut Vec<Tok>) {
    let mut i = 1;
    while i < toks.len() {
        let a = toks[i - 1].word();
        if !a.is_empty()
            && a == toks[i].word()
            && toks[i - 1].trail.is_empty()
            && !ALLOWED_DOUBLES.contains(&a.as_str())
        {
            remove_tok(toks, i - 1);
            continue;
        }
        i += 1;
    }
}

fn upper_first(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
        None => String::new(),
    }
}

fn lower_first(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_lowercase().collect::<String>() + c.as_str(),
        None => String::new(),
    }
}

fn capitalize(toks: &mut [Tok]) {
    let mut cap_next = true;
    for t in toks.iter_mut() {
        let w = t.word();
        if w == "i" || w.starts_with("i'") {
            t.core = upper_first(&t.core);
        }
        if cap_next && !t.core.is_empty() {
            t.core = upper_first(&t.core);
            cap_next = false;
        }
        if t.ends_sentence() || t.trail.contains('\n') {
            cap_next = true;
        }
    }
}

fn join(toks: &[Tok]) -> String {
    let mut s = toks.iter().map(Tok::text).collect::<Vec<_>>().join(" ");
    for (from, to) in [(",.", "."), (",?", "?"), (",!", "!"), (",,", ","), (" ,", ","), (" .", ".")] {
        while s.contains(from) {
            s = s.replace(from, to);
        }
    }
    s.trim_matches(|c: char| c.is_whitespace() || c == ',').to_string()
}

/// Replaces case-insensitive whole-word matches of each term with its exact spelling.
fn apply_vocabulary(s: &str, vocabulary: &[String]) -> String {
    let mut out = s.to_string();
    for term in vocabulary.iter().map(|t| t.trim()).filter(|t| !t.is_empty()) {
        let mut result = String::with_capacity(out.len());
        let bytes = out.as_bytes();
        let t = term.as_bytes();
        let mut i = 0;
        while i < out.len() {
            let fits = i + t.len() <= out.len() && out.is_char_boundary(i) && out.is_char_boundary(i + t.len());
            if fits && bytes[i..i + t.len()].eq_ignore_ascii_case(t) {
                let before_ok = out[..i].chars().next_back().is_none_or(|c| !c.is_alphanumeric());
                let after_ok = out[i + t.len()..].chars().next().is_none_or(|c| !c.is_alphanumeric());
                if before_ok && after_ok {
                    result.push_str(term);
                    i += t.len();
                    continue;
                }
            }
            let ch = out[i..].chars().next().unwrap();
            result.push(ch);
            i += ch.len_utf8();
        }
        out = result;
    }
    out
}

const QUESTION_STARTS: &[&str] = &[
    "what", "what's", "whats", "who", "who's", "where", "where's", "when", "why", "how", "how's", "which", "can",
    "could", "would", "will", "should", "do", "does", "did", "is", "are", "was", "were", "have", "has", "shall",
    "may", "am", "isn't", "aren't", "don't", "doesn't", "won't", "can't",
];

fn is_question(sentence: &str) -> bool {
    let first = sentence
        .trim()
        .split(|c: char| c == ' ' || c == ',')
        .next()
        .unwrap_or("")
        .to_lowercase()
        .replace('\u{2019}', "'");
    QUESTION_STARTS.contains(&first.as_str())
}

/// Capitalizes the first letter and ends the text with "." or "?" when it has no end punctuation.
pub fn finish_sentence(input: &str) -> String {
    let mut s = input.trim().to_string();
    if s.is_empty() {
        return s;
    }
    s = upper_first(&s);
    let last = s.chars().next_back().unwrap();
    if last.is_alphanumeric() {
        let last_sentence = s.rsplit(['.', '!', '?', '\n']).next().unwrap_or(&s);
        s.push(if is_question(last_sentence) { '?' } else { '.' });
    } else if s.ends_with('.') && !s.ends_with("..") {
        let body = &s[..s.len() - 1];
        if !body.contains(['.', '!', '?', '\n']) && is_question(body) {
            s.pop();
            s.push('?');
        }
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(s: &str) -> String {
        clean(s, &[])
    }

    #[test]
    fn fillers() {
        assert_eq!(c("um can you send me the uh report"), "Can you send me the report?");
        assert_eq!(c("So, you know, it works fine"), "So, it works fine.");
        assert_eq!(c("I mean, it's fine"), "It's fine.");
        assert_eq!(c("we should, like, ship it"), "We should ship it.");
        assert_eq!(c("I think it's done, um."), "I think it's done.");
    }

    #[test]
    fn corrections() {
        assert_eq!(
            c("um can you send me the uh report by Friday, no sorry, by Thursday morning"),
            "Can you send me the report by Thursday morning?"
        );
        assert_eq!(c("Let's talk on Monday. No wait, I mean Tuesday at noon."), "Let's talk on Tuesday at noon.");
        assert_eq!(
            c("Let's order pizza. No, wait. Actually, let's get tacos for the team."),
            "Let's get tacos for the team."
        );
        assert_eq!(c("Send it to John, no wait, Mary."), "Send it to Mary.");
        assert_eq!(c("Buy milk. Scratch that. Buy eggs."), "Buy eggs.");
        assert_eq!(c("Buy milk. Never mind."), "Buy milk.");
        assert_eq!(c("Let's do pizza, or actually tacos."), "Let's do tacos.");
        assert_eq!(
            c("Book a table at the Italian place. On second thought, let's go to the sushi bar."),
            "Let's go to the sushi bar."
        );
        assert_eq!(
            c("Make the background blue. Actually no, leave it and change the font to serif."),
            "Leave it and change the font to serif."
        );
        assert_eq!(c("We should hire a contractor. I changed my mind, we'll do it ourselves."), "We'll do it ourselves.");
    }

    #[test]
    fn changed_times_and_dates() {
        assert_eq!(c("I'll be there around 6 or no wait 7."), "I'll be there around 7.");
        assert_eq!(c("Let's meet on the 15th? Or no, actually let's do the 20th."), "Let's meet on the 20th.");
        assert_eq!(c("See you Monday, actually Tuesday."), "See you Tuesday.");
        assert_eq!(c("Call me at 3pm, no, make it 4pm."), "Call me at 4pm.");
        assert_eq!(c("I'll be there around six, or no wait, seven, right?"), "I'll be there around seven.");
        assert_eq!(c("Lunch at noon, no wait, one o'clock."), "Lunch at one o'clock.");
        assert_eq!(c("Send it to John, or no wait, Mary."), "Send it to Mary.");
    }

    #[test]
    fn mac_fillers() {
        assert_eq!(
            c("So like, the doc is basically done, you know? I just need to like add the charts."),
            "The doc is done. I just need to like add the charts."
        );
        assert_eq!(c("We're meeting around like 6:30"), "We're meeting around 6:30.");
        assert_eq!(c("Let's do it Friday, right?"), "Let's do it Friday.");
        assert_eq!(c("Can you do Friday, right?"), "Can you do Friday?");
        assert_eq!(c("Is that right?"), "Is that right?");
        assert_eq!(c("It's literally finished"), "It's finished.");
        assert_eq!(c("I like it"), "I like it.");
    }

    #[test]
    fn no_false_corrections() {
        assert_eq!(c("There's no wait time at the clinic."), "There's no wait time at the clinic.");
        assert_eq!(c("Hi John, sorry I missed your call."), "Hi John, sorry I missed your call.");
        assert_eq!(c("I mean it."), "I mean it.");
        assert_eq!(c("I'm late, sorry."), "I'm late, sorry.");
    }

    #[test]
    fn repeats_and_case() {
        assert_eq!(c("the the meeting is at 3 p.m."), "The meeting is at 3 p.m.");
        assert_eq!(c("i think i'll go"), "I think I'll go.");
        assert_eq!(c("what time is it. it's late"), "What time is it. It's late.");
        assert_eq!(c("I know that that is true"), "I know that that is true.");
    }

    #[test]
    fn punctuation() {
        assert_eq!(c("how are you."), "How are you?");
        assert_eq!(c("hello , world"), "Hello, world.");
        assert_eq!(c("[BLANK_AUDIO]"), "");
        assert_eq!(c("Thanks for watching!"), "");
        assert_eq!(c("Done!"), "Done!");
    }

    #[test]
    fn vocabulary() {
        let v = vec!["Kubernetes".to_string(), "Priya".to_string()];
        assert_eq!(clean("ask priya about kubernetes", &v), "Ask Priya about Kubernetes.");
        assert_eq!(clean("priyanka is here", &v), "Priyanka is here.");
    }
}
