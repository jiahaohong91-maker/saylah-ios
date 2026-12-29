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
        "whats": "what's", "youre": "you're", "theyre": "they're", "theres": "there's", "i": "I",
        "i'm": "I'm", "i'll": "I'll", "i've": "I've", "i'd": "I'd",
        "hes": "he's", "shes": "she's", "weve": "we've", "theyve": "they've", "youve": "you've",
        "youll": "you'll", "theyll": "they'll", "itll": "it'll", "thatll": "that'll",
        "whos": "who's", "heres": "here's", "wheres": "where's", "hows": "how's",
        "shouldve": "should've", "couldve": "could've", "wouldve": "would've", "mustve": "must've",
        "hadnt": "hadn't", "mustnt": "mustn't", "aint": "ain't", "yall": "y'all", "oclock": "o'clock"
    ]

    /// Slips common enough to fix without asking the dictionary: above all the
    /// swapped letters in short words, where the dictionary's own guesses
    /// cannot be trusted.
    static let slips: [String: String] = [
        "adn": "and", "nad": "and", "hte": "the", "yuo": "you", "taht": "that", "thta": "that", "tihs": "this",
        "thsi": "this", "wiht": "with", "waht": "what", "whta": "what", "jsut": "just", "nto": "not", "liek": "like",
        "konw": "know", "knwo": "know", "wnat": "want", "tehn": "then", "tehy": "they", "ahve": "have", "hvae": "have",
        "wich": "which", "whcih": "which", "woudl": "would", "shoudl": "should", "coudl": "could", "doign": "doing",
        "goign": "going", "nwo": "now", "hwo": "how", "thier": "their", "freind": "friend", "becuase": "because",
        "beacuse": "because", "alot": "a lot", "thankyou": "thank you", "ofcourse": "of course", "aswell": "as well",
        "tommorow": "tomorrow", "tomorow": "tomorrow", "tommorrow": "tomorrow", "untill": "until", "dotn": "don't",
        "cnat": "can't", "fro": "for", "ot": "to",
        "ans": "and", "amd": "and", "anf": "and", "abd": "and", "tge": "the", "tje": "the", "yhe": "the", "rhe": "the",
        "thw": "the", "pf": "of", "og": "of", "iz": "is", "ut": "it", "iy": "it"
    ]

    /// Short forms people type on purpose. They are never "corrected".
    static let shorthand: Set<String> = [
        "abt", "alr", "ard", "bcos", "bcoz", "cos", "coz", "cuz", "dun", "dunno", "gonna", "wanna", "gotta", "kinda",
        "lemme", "gimme", "ya", "yah", "yup", "yep", "nope", "nah", "haha", "hahaha", "hehe", "lol", "omg", "idk", "imo",
        "fyi", "asap", "eta", "otw", "omw", "ok", "okay", "ytd", "tml", "tdy", "tonite", "nite", "thanku", "tks", "plz",
        "sori", "oso", "abit", "u", "ur", "wat", "wad", "dat", "dis", "den", "tat", "hav", "pic", "pics", "info", "app",
        "wifi", "ig", "tele", "aka", "etc", "eg", "ie", "coe", "erp", "ntuc", "kpi", "roi", "eod", "cob", "wip", "tba",
        "poc", "sop", "sku", "pov", "kiv", "faq", "diy", "atm", "usd", "ceo", "cfo", "coo", "qa", "ui", "ux", "api",
        "ai", "cna", "ns", "nus", "ntu", "smu", "sia", "uob", "ocbc", "posb", "dbs", "grab", "gojek",
        "thks", "thnks", "thnx", "thx", "pls", "plss", "ppl", "pple", "msg", "msgs", "mths", "hrs", "wks", "yrs", "nxt",
        "wknd", "bday", "tmr", "tmrw", "sry", "srsly", "rmb", "bcz", "btwn", "shd", "shld", "cld", "wld", "hv", "hvnt",
        "frm", "wth", "tgt", "nvr", "nvm", "ltr", "lmk", "cfm", "btw", "brb", "gtg", "tbh", "ngl", "irl", "tbc", "tbd",
        "hr", "mr", "ms", "dr", "st", "hw", "bs", "wd", "cd", "dk", "jk", "jp", "kr", "sg", "kl", "jb", "hk", "bk", "pm",
        "tv", "pc", "ft", "kg", "km", "cm", "mm", "ml", "lb", "ps", "vs", "nd", "rd", "th", "jr", "sr", "dm", "bf", "gf",
        "np", "gd", "gg", "gn", "gm", "tq", "bt", "nt", "tt", "fb", "vp", "hq", "rn", "bc", "mb", "gb", "kb", "wk", "yr"
    ]

    /// The only two-letter words a pair of consonants is turned into.
    static let commonTwo: Set<String> = [
        "it", "is", "in", "on", "of", "to", "at", "as", "be", "by", "do", "go", "he", "if", "me", "my", "or", "so",
        "up", "us", "we", "an", "am", "no"
    ]

    /// Names with capitals of their own, which the dictionary does not know or
    /// would turn into something else. Typed in small letters, or with a slip
    /// or two, they come out as written here.
    static let properNames: [String: String] = {
        let names = [
            "Singlish", "Singapore", "Singaporean", "WhatsApp", "PayNow", "Shopee", "Lazada", "TikTok", "Carousell",
            "Changi", "Sentosa", "Jurong", "Tampines", "Bedok", "Yishun", "Woodlands", "Punggol", "Sengkang", "Bishan",
            "Hougang", "Serangoon", "Clementi", "Queenstown", "Somerset", "Novena", "Geylang", "Katong",
            "Kallang", "Bugis", "Johor", "Malaysia", "Hokkien", "Teochew", "Cantonese", "Hainanese", "Peranakan"
        ]
        return Dictionary(uniqueKeysWithValues: names.map { ($0.lowercased(), $0) })
    }()

    /// The only four-letter words a word with no vowel is turned into.
    static let commonFour: Set<String> = [
        "that", "with", "have", "this", "will", "your", "from", "they", "know", "want", "been", "good", "much", "some",
        "time", "very", "when", "come", "here", "just", "like", "long", "make", "many", "more", "only", "over", "such",
        "take", "than", "them", "well", "were", "what", "need", "back", "also", "then", "into", "call", "work", "home",
        "done", "sure", "next", "last", "week", "send", "sent", "soon"
    ]

    /// A short word with no vowel is normally a short form typed on purpose
    /// (tmr, pls, thx). The exception is one whose vowel was missed for the
    /// key beside it: "jt" for "it", "nkw" for "now", "thr" for "the", "wjth" for "with".
    /// Returns the everyday word, when exactly one fits.
    static func vowelSlip(_ lower: String) -> String? {
        let letters = Array(lower)
        guard (2...4).contains(letters.count) else { return nil }
        let everyday = letters.count == 2 ? commonTwo : (letters.count == 3 ? commonThree : commonFour)
        var found: Set<String> = []
        for (i, letter) in letters.enumerated() {
            for vowel in "aeiou" where areNeighbours(letter, vowel) {
                var changed = letters
                changed[i] = vowel
                let word = String(changed)
                if everyday.contains(word) { found.insert(word) }
            }
        }
        return found.count == 1 ? found.first : nil
    }

    /// The only three-letter words the dictionary's guess is trusted for.
    static let commonThree: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "all", "can", "her", "was", "one", "our", "out", "day", "get",
        "has", "him", "his", "how", "its", "may", "new", "now", "old", "see", "two", "way", "who", "did", "let", "put",
        "say", "she", "too", "use", "yes", "yet", "why", "got", "off", "any", "ask", "bad", "big", "buy", "far", "few",
        "job", "lot", "own", "pay", "run", "sit", "try", "win", "had", "man", "men", "end", "eat", "ago", "bit", "car"
    ]

    /// Everyday English words and how common each is: 1 for the most used.
    /// From the Google Books Ngram list (see the README's credits).
    static let everyday: [String: Int] = {
        guard let url = Bundle(for: EnglishHelper.self).url(forResource: "words-en", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(10_000)
        for (i, line) in text.split(separator: "\n").enumerated() where ranks[String(line)] == nil {
            ranks[String(line)] = i + 1
        }
        // The list was counted from books, where the words of a chat are rarer than they are in messages.
        for word in chatWords {
            ranks[word] = min(ranks[word] ?? 120, 120)
        }
        return ranks
    }()

    /// Words far commoner in messages than in books.
    static let chatWords = [
        "hello", "hi", "hey", "okay", "ok", "yeah", "yes", "thanks", "thank", "sorry", "please", "tomorrow", "today",
        "tonight", "later", "soon", "meeting", "lunch", "dinner", "call", "message", "email", "phone", "sure", "great",
        "nice", "cool", "morning", "night", "bye", "welcome", "haha", "weekend", "busy", "free", "late", "early"
    ]

    /// How much a word's rarity counts against it when choosing between possible corrections.
    static func rarity(_ rank: Int?) -> Double {
        log10(Double(rank ?? 30_000) + 9) * 0.12
    }

    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz")

    private static let neighbourKeys: [Character: [Character]] = {
        var map: [Character: [Character]] = [:]
        for a in alphabet {
            map[a] = alphabet.filter { $0 != a && areNeighbours(a, $0) }
        }
        return map
    }()

    /// The everyday words that `lower` could be a slip of the fingers for,
    /// each with what that slip costs: a wrong letter (less for the key next
    /// door), an extra letter, two letters swapped, a letter missed, or two
    /// neighbouring keys hit instead of the right ones.
    static func slipCandidates(_ lower: String) -> [String: Double] {
        let letters = Array(lower)
        let n = letters.count
        guard n >= 3, n <= 16, letters.allSatisfy({ neighbourKeys[$0] != nil }) else { return [:] }
        var found: [String: Double] = [:]
        func offer(_ candidate: [Character], _ cost: Double) {
            let word = String(candidate)
            guard word != lower, everyday[word] != nil else { return }
            if cost < (found[word] ?? .greatestFiniteMagnitude) { found[word] = cost }
        }
        for i in 0..<n {
            for c in alphabet where c != letters[i] {
                var changed = letters
                changed[i] = c
                offer(changed, areNeighbours(letters[i], c) ? 0.6 : 1.0)
            }
            if n > 3 {
                var shorter = letters
                shorter.remove(at: i)
                let doubled = (i > 0 && letters[i] == letters[i - 1]) || (i + 1 < n && letters[i] == letters[i + 1])
                let brushed = (i > 0 && areNeighbours(letters[i], letters[i - 1])) || (i + 1 < n && areNeighbours(letters[i], letters[i + 1]))
                offer(shorter, doubled ? 0.6 : (brushed ? 0.8 : 1.0))
            }
            if i + 1 < n, letters[i] != letters[i + 1] {
                var swapped = letters
                swapped.swapAt(i, i + 1)
                offer(swapped, 0.7)
            }
        }
        for i in 0...n {
            for c in alphabet {
                var longer = letters
                longer.insert(c, at: i)
                let doubling = (i > 0 && letters[i - 1] == c) || (i < n && letters[i] == c)
                offer(longer, doubling ? 0.6 : 1.0)
            }
        }
        if n >= 4 {
            for i in 0..<(n - 1) {
                for a in neighbourKeys[letters[i]] ?? [] {
                    for j in (i + 1)..<n {
                        for b in neighbourKeys[letters[j]] ?? [] {
                            var changed = letters
                            changed[i] = a
                            changed[j] = b
                            offer(changed, 1.2)
                        }
                    }
                }
            }
        }
        return found
    }

    private static let keyPlaces: [Character: (x: Double, row: Int)] = {
        var places: [Character: (x: Double, row: Int)] = [:]
        for (row, (letters, offset)) in [("qwertyuiop", 0.0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)].enumerated() {
            for (column, letter) in letters.enumerated() {
                places[letter] = (Double(column) + offset, row)
            }
        }
        return places
    }()

    /// Whether two letters sit side by side on the keyboard, so that one is easily hit for the other.
    static func areNeighbours(_ a: Character, _ b: Character) -> Bool {
        guard let p = keyPlaces[a], let q = keyPlaces[b] else { return false }
        return abs(p.row - q.row) <= 1 && abs(p.x - q.x) <= 1.1
    }

    /// How unlikely it is that `typed` was a slip for `meant`: 0 for the same
    /// word, about 1 for each wrong, missing or extra letter, and less for the
    /// slips fingers really make: a neighbouring key, two letters swapped, a
    /// letter doubled or a double letter typed once.
    static func slipCost(_ typed: String, _ meant: String) -> Double {
        let a = Array(typed.lowercased())
        let b = Array(meant.lowercased())
        if a.isEmpty { return Double(b.count) }
        if b.isEmpty { return Double(a.count) }
        var d = Array(repeating: Array(repeating: 0.0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = Double(i) }
        for j in 0...b.count { d[0][j] = Double(j) }
        for i in 1...a.count {
            for j in 1...b.count {
                let swap = a[i - 1] == b[j - 1] ? 0.0 : (areNeighbours(a[i - 1], b[j - 1]) ? 0.6 : 1.0)
                let extra = (i > 1 && a[i - 1] == a[i - 2]) ? 0.6 : 1.0
                let missing = (j > 1 && b[j - 1] == b[j - 2]) ? 0.6 : 1.0
                var best = min(d[i - 1][j - 1] + swap, d[i - 1][j] + extra, d[i][j - 1] + missing)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1], a[i - 1] != a[i - 2] {
                    best = min(best, d[i - 2][j - 2] + 0.7)
                }
                d[i][j] = best
            }
        }
        return d[a.count][b.count]
    }

    init(kept: [String]) {
        let available = UITextChecker.availableLanguages
        language = ["en_SG", "en_GB", "en_US", "en"].first { available.contains($0) } ?? "en_US"
        keptWords = Set(kept.map { $0.lowercased() })
    }

    /// Loads the spelling dictionary before the first key is pressed.
    func warmUp() {
        work.async {
            _ = EnglishHelper.everyday.count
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

    /// Forgets every word it was told to leave alone.
    func forgetKept() {
        work.sync {
            keptWords.removeAll()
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
    /// `automatic` says whether the correction will be made by itself when the
    /// user moves on; where it will not (a search box, a form that asks for
    /// no auto-correction), the fix is only offered.
    func suggestions(for word: String, startsSentence: Bool, correct: Bool, automatic: Bool = true) -> [Suggestion] {
        work.sync { findSuggestions(for: word, startsSentence: startsSentence, correct: correct, automatic: automatic) }
    }

    /// The same, worked out in the background and handed back on the main thread.
    func suggestions(for word: String, startsSentence: Bool, correct: Bool, automatic: Bool = true,
                     then: @escaping ([Suggestion]) -> Void) {
        work.async {
            let found = self.findSuggestions(for: word, startsSentence: startsSentence, correct: correct, automatic: automatic)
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
        // A name with capitals of its own, typed in small letters.
        if let proper = EnglishHelper.properNames[lower] {
            let plainlyTyped = word == lower || word == lower.prefix(1).uppercased() + lower.dropFirst()
            return plainlyTyped && proper != word ? proper : nil
        }
        if let fixed = EnglishHelper.contractions[lower] {
            let shapedFix = EnglishHelper.shaped(fixed, like: word)
            return shapedFix == word ? nil : shapedFix
        }
        // A capital the user typed on purpose (a name), or capitals inside the word.
        if let first = word.first, first.isUppercase, !startsSentence { return nil }
        if word.dropFirst().contains(where: { $0.isUppercase }) { return nil }
        if let fixed = EnglishHelper.slips[lower] {
            return EnglishHelper.shaped(fixed, like: word)
        }
        if word.contains("'") || word.contains("\u{2019}") { return nil }
        // Short forms typed on purpose: a known one, or any word with no vowel
        // (tmr, pls, thx), unless a vowel was plainly missed for the key beside it.
        if lower.count < 2 || EnglishHelper.shorthand.contains(lower) { return nil }
        // An everyday word, typed right.
        if EnglishHelper.everyday[lower] != nil { return nil }
        if !lower.contains(where: { "aeiouy".contains($0) }) {
            return EnglishHelper.vowelSlip(lower).map { EnglishHelper.shaped($0, like: word) }
        }
        if lower.count < 3 { return nil }
        let whole = range(of: word)
        let wrong = checker.rangeOfMisspelledWord(in: word, range: whole, startingAt: 0, wrap: false, language: language)
        if wrong.location == NSNotFound { return nil }

        // Everything the word could have been meant as, with what the slip
        // would cost and how common the word is.
        struct Option {
            var text: String
            var cost: Double
            var rank: Int?
            var own = false
            var score: Double { cost + EnglishHelper.rarity(rank) }
        }
        var options: [Option] = []
        // The dictionary's own first few guesses.
        for (place, guess) in (checker.guesses(forWordRange: whole, in: word, language: language) ?? []).prefix(6).enumerated() {
            let plain = guess.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "'", with: "").lowercased()
            options.append(Option(text: guess, cost: EnglishHelper.slipCost(lower, plain) + Double(place) * 0.02,
                                  rank: EnglishHelper.everyday[guess.lowercased()]))
        }
        // Everyday words a slip of the fingers away.
        for (candidate, cost) in EnglishHelper.slipCandidates(lower) {
            options.append(Option(text: candidate, cost: cost, rank: EnglishHelper.everyday[candidate]))
        }
        // The speaker's own words and local names, which no dictionary offers.
        if lower.count >= 5 {
            let singleWords = userWords.filter { !$0.contains(" ") && $0.count >= 5 }
            for form in Array(EnglishHelper.properNames.values) + singleWords where abs(form.count - lower.count) <= 2 {
                let cost = EnglishHelper.slipCost(lower, form.lowercased())
                if cost <= 1.3 { options.append(Option(text: form, cost: cost, rank: 50, own: true)) }
            }
        }
        // The likeliest first; the same word offered twice keeps its better score.
        options.sort { $0.score != $1.score ? $0.score < $1.score : $0.text < $1.text }
        for option in options {
            let everydayRank = option.rank ?? Int.max
            let accepted: Bool
            if option.own {
                accepted = true
            } else if lower.count == 3 {
                // Three letters leave too much room: only a small slip for a very common word is fixed.
                accepted = option.cost <= 0.72 && (everydayRank <= 400 || EnglishHelper.commonThree.contains(option.text.lowercased()))
            } else if lower.count == 4 {
                accepted = option.cost <= 0.82 || (option.cost <= 1.02 && everydayRank <= 10_000) || (option.cost <= 1.22 && everydayRank <= 1_500)
            } else {
                accepted = option.cost <= (lower.count <= 6 ? 1.6 : 2.0)
            }
            if !accepted { continue }
            if option.own && option.text != option.text.lowercased() {
                // A name's own capitals are kept.
                return option.text == word ? nil : option.text
            }
            let fixed = EnglishHelper.shaped(option.text, like: word)
            return fixed == word ? nil : fixed
        }
        return nil
    }

    private func findSuggestions(for word: String, startsSentence: Bool, correct: Bool, automatic: Bool) -> [Suggestion] {
        if word.isEmpty { return [] }
        let lower = word.lowercased()
        var out: [Suggestion] = []
        func add(_ text: String, correction: Bool = false) {
            if text.isEmpty || text == word || out.contains(where: { $0.text.lowercased() == text.lowercased() }) { return }
            out.append(Suggestion(text: text, correction: correction))
        }
        if correct, let fixed = rememberedCorrection(for: word, startsSentence: startsSentence) {
            if automatic {
                out.append(Suggestion(text: word, asTyped: true))
                add(fixed, correction: true)
            } else {
                add(fixed)
            }
        }
        if lower.count >= 2 {
            for mine in userWords where mine.lowercased().hasPrefix(lower) && mine.lowercased() != lower {
                add(mine)
                if out.count >= 3 { break }
            }
        }
        if out.count < 3 {
            // The dictionary's completions, with the commoner word first.
            let offered = checker.completions(forPartialWordRange: range(of: word), in: word, language: language) ?? []
            let found = offered.enumerated().sorted { a, b in
                let ra = EnglishHelper.everyday[a.element.lowercased()] ?? 20_000 + a.offset
                let rb = EnglishHelper.everyday[b.element.lowercased()] ?? 20_000 + b.offset
                return ra != rb ? ra < rb : a.offset < b.offset
            }.map { $0.element }
            for completion in found {
                add(EnglishHelper.shaped(completion, like: word))
                if out.count >= 3 { break }
            }
        }
        return Array(out.prefix(3))
    }
}
