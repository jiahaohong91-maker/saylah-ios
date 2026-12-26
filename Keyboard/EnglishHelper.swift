import UIKit

/// Typing help for English: word suggestions and auto-correction, built on
/// the spelling dictionary that comes with iOS.
///
/// It is deliberately cautious. People here type many words no dictionary
/// knows (Singlish, names, romanised Chinese and Malay), so a word is only
/// changed when it is a small slip of a dictionary word, never when it is one
/// of the user's own words, a Singlish word, or typed with a capital letter
/// in the middle of a sentence.
final class EnglishHelper {
    struct Suggestion: Equatable {
        var text: String
        /// The word exactly as typed: choosing it keeps it and stops it being corrected.
        var asTyped = false
        /// What the word will be changed to when the user moves on.
        var correction = false
    }

    private let checker = UITextChecker()
    let language: String
    private var userWords: [String] = []
    private var protected: Set<String> = EnglishHelper.everydaySinglish
    private var keptWords: Set<String>
    /// The spelling dictionary is slow enough to hold up typing, so everything
    /// here runs on this one queue. Suggestions are worked out on it in the
    /// background; the quick calls from the keyboard wait their turn on it.
    private let work = DispatchQueue(label: "saylah.english", qos: .userInitiated)
    /// Corrections already worked out, so that moving on from a word costs nothing.
    private var remembered: [String: String?] = [:]

    var kept: Set<String> { work.sync { keptWords } }

    /// Used when the app's word list cannot be read (no Full Access).
    static let everydaySinglish: Set<String> = [
        "lah", "leh", "lor", "meh", "sia", "hor", "liao", "mah", "ah", "eh", "aiyo", "aiyah", "alamak", "shiok", "makan",
        "tabao", "dabao", "kena", "sian", "paiseh", "walao", "kopi", "teh", "jio", "bojio", "chope", "kaypoh", "atas",
        "lepak", "jialat", "siao", "kiasu", "ulu", "cheem", "suay", "huat", "lobang", "sabo", "swee", "kor", "jie", "mei",
        "seh", "pai", "wah", "lao", "lau", "nego", "can"
    ]

    static let contractions: [String: String] = [
        "dont": "don't", "cant": "can't", "wont": "won't", "im": "I'm", "ive": "I've", "didnt": "didn't", "doesnt": "doesn't",
        "isnt": "isn't", "wasnt": "wasn't", "arent": "aren't", "werent": "weren't", "couldnt": "couldn't",
        "shouldnt": "shouldn't", "wouldnt": "wouldn't", "havent": "haven't", "hasnt": "hasn't", "thats": "that's",
        "whats": "what's", "youre": "you're", "theyre": "they're", "theres": "there's", "i": "I"
    ]

    init(kept: [String]) {
        let available = UITextChecker.availableLanguages
        language = ["en_SG", "en_GB", "en_US", "en"].first { available.contains($0) } ?? "en_US"
        keptWords = Set(kept.map { $0.lowercased() })
    }

    /// Loads the spelling dictionary before the first key is pressed.
    func warmUp() {
        work.async {
            _ = self.checker.completions(forPartialWordRange: NSRange(location: 0, length: 2), in: "th", language: self.language)
        }
    }

    /// The user's own words and the Singlish list, sent by the app.
    func setWords(_ words: [String]) {
        work.sync {
            if words == userWords { return }
            userWords = words
            var set = EnglishHelper.everydaySinglish
            for entry in words {
                for piece in entry.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }) {
                    set.insert(String(piece))
                }
            }
            protected = set
            remembered.removeAll()
        }
    }

    func keep(_ word: String) {
        work.sync {
            keptWords.insert(word.lowercased())
            if keptWords.count > 500, let any = keptWords.first { keptWords.remove(any) }
            remembered.removeAll()
        }
    }

    /// The run of English letters right before the cursor.
    static func currentWord(in before: String) -> String {
        var chars: [Character] = []
        for ch in before.reversed() {
            if (ch.isLetter && ch.isASCII) || ch == "'" || ch == "\u{2019}" {
                chars.append(ch)
            } else {
                break
            }
        }
        return String(chars.reversed())
    }

    /// True when a word typed after `text` starts a sentence.
    static func startsSentence(after text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return true }
        return last == "\n" || ".?!".contains(last)
    }

    private static func shaped(_ word: String, like typed: String) -> String {
        guard let first = typed.first, first.isUppercase, let head = word.first, head.isLowercase else { return word }
        return head.uppercased() + word.dropFirst()
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a.lowercased())
        let y = Array(b.lowercased())
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var previous = row[0]
            row[0] = i
            for j in 1...y.count {
                let keep = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (x[i - 1] == y[j - 1] ? 0 : 1))
                previous = keep
            }
        }
        return row[y.count]
    }

    private func isKnown(_ lower: String) -> Bool {
        protected.contains(lower) || keptWords.contains(lower)
    }

    private func range(of word: String) -> NSRange {
        NSRange(location: 0, length: (word as NSString).length)
    }

    /// What the word should become when the user moves on, or nil to leave it alone.
    func correction(for word: String, startsSentence: Bool) -> String? {
        work.sync { rememberedCorrection(for: word, startsSentence: startsSentence) }
    }

    /// Up to three things to offer above the keys while a word is being typed.
    func suggestions(for word: String, startsSentence: Bool, correct: Bool) -> [Suggestion] {
        work.sync { findSuggestions(for: word, startsSentence: startsSentence, correct: correct) }
    }

    /// The same, worked out in the background and handed back on the main thread.
    func suggestions(for word: String, startsSentence: Bool, correct: Bool, then: @escaping ([Suggestion]) -> Void) {
        work.async {
            let found = self.findSuggestions(for: word, startsSentence: startsSentence, correct: correct)
            DispatchQueue.main.async { then(found) }
        }
    }

    // Everything below runs on `work`.

    private func rememberedCorrection(for word: String, startsSentence: Bool) -> String? {
        let key = (startsSentence ? "1" : "0") + word
        if let known = remembered[key] { return known }
        let found = findCorrection(for: word, startsSentence: startsSentence)
        if remembered.count > 300 { remembered.removeAll() }
        remembered[key] = found
        return found
    }

    private func findCorrection(for word: String, startsSentence: Bool) -> String? {
        let lower = word.lowercased()
        if lower.isEmpty || isKnown(lower) { return nil }
        if let fixed = EnglishHelper.contractions[lower] {
            let shapedFix = EnglishHelper.shaped(fixed, like: word)
            return shapedFix == word ? nil : shapedFix
        }
        if word.count < 3 { return nil }
        // A capital the user typed on purpose (a name), or capitals inside the word.
        if let first = word.first, first.isUppercase, !startsSentence { return nil }
        if word.dropFirst().contains(where: { $0.isUppercase }) { return nil }
        if word.contains("'") || word.contains("\u{2019}") { return nil }
        let whole = range(of: word)
        let wrong = checker.rangeOfMisspelledWord(in: word, range: whole, startingAt: 0, wrap: false, language: language)
        if wrong.location == NSNotFound { return nil }
        guard let guess = checker.guesses(forWordRange: whole, in: word, language: language)?.first else { return nil }
        let allowed = word.count <= 4 ? 1 : 2
        if EnglishHelper.distance(guess.replacingOccurrences(of: " ", with: ""), word) > allowed { return nil }
        let fixed = EnglishHelper.shaped(guess, like: word)
        return fixed == word ? nil : fixed
    }

    private func findSuggestions(for word: String, startsSentence: Bool, correct: Bool) -> [Suggestion] {
        if word.isEmpty { return [] }
        let lower = word.lowercased()
        var out: [Suggestion] = []
        func add(_ text: String, correction: Bool = false) {
            if text.isEmpty || text == word || out.contains(where: { $0.text.lowercased() == text.lowercased() }) { return }
            out.append(Suggestion(text: text, correction: correction))
        }
        if correct, let fixed = rememberedCorrection(for: word, startsSentence: startsSentence) {
            out.append(Suggestion(text: word, asTyped: true))
            add(fixed, correction: true)
        }
        if lower.count >= 2 {
            for mine in userWords where mine.lowercased().hasPrefix(lower) && mine.lowercased() != lower {
                add(mine)
                if out.count >= 3 { break }
            }
        }
        if out.count < 3 {
            let found = checker.completions(forPartialWordRange: range(of: word), in: word, language: language) ?? []
            for completion in found {
                add(EnglishHelper.shaped(completion, like: word))
                if out.count >= 3 { break }
            }
        }
        return Array(out.prefix(3))
    }
}
