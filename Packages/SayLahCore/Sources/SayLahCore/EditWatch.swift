import Foundation

/// Follows a dictation after it has been typed into a text field, to notice
/// the words the user then corrects there. A word that was changed to one
/// that sounds like it was most likely misheard, and is worth remembering.
///
/// A keyboard is only shown the text near the cursor, often one sentence, so
/// each look is a window on the text, not all of it. The watch keeps its own
/// copy of the whole text and works every window into it.
public struct EditWatch: Sendable {
    /// One correction: what the dictation had, and what the user made of it.
    public struct Fix: Equatable, Sendable {
        public var heard: String
        public var meant: String

        public init(heard: String, meant: String) {
            self.heard = heard
            self.meant = meant
        }
    }

    public enum Verdict: Equatable, Sendable {
        /// Remember it now.
        case learn
        /// Remember it once the same correction has been made twice.
        case ifRepeated
        /// A rewording, or nothing that can be learned.
        case no
    }

    /// The longest dictation that is followed, in words.
    public static let longestWords = 300

    struct Token: Equatable {
        var raw: String
        var key: String
        /// A full stop, question mark or line break follows it.
        var endsSentence: Bool
    }

    /// One word of the text as it now stands.
    struct Slot {
        /// The word now; empty when it was deleted.
        var text: String
        /// What the dictation had here; empty for a word that was added.
        var orig: String
        /// Part of the same change as the slot before it.
        var follows: Bool
        /// Inside the dictated text, not the text that was there before it.
        var ours: Bool
        var endsSentence: Bool

        var live: Bool { !text.isEmpty }
    }

    private var slots: [Slot]
    /// True once any change to the dictated text has been seen.
    public private(set) var changed = false

    /// `before` is what sat in front of the cursor when the dictation was typed.
    /// Nil when there is nothing to follow, or too much.
    public init?(typed: String, before: String = "") {
        let ours = EditWatch.tokens(typed)
        guard !ours.isEmpty, ours.count <= EditWatch.longestWords else { return nil }
        // Only the end of what came before: enough to anchor the first words.
        var lead = EditWatch.tokens(String(before.suffix(80)))
        if before.count > 80, !lead.isEmpty { lead.removeFirst() }
        slots = lead.map { Slot(text: $0.raw, orig: $0.raw, follows: false, ours: false, endsSentence: $0.endsSentence) }
            + ours.map { Slot(text: $0.raw, orig: $0.raw, follows: false, ours: true, endsSentence: $0.endsSentence) }
    }

    // MARK: reading text

    static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x3400...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value) || (0x20000...0x2FA1F).contains(scalar.value)
    }

    static func hasHan(_ text: String) -> Bool { text.unicodeScalars.contains(where: isHan) }

    private static let sentenceEnds: Set<Character> = [".", "?", "!", "。", "？", "！", "\n", "…"]

    /// Words, and Chinese characters one by one. Punctuation only marks where sentences end.
    static func tokens(_ text: String) -> [Token] {
        var out: [Token] = []
        var word = ""
        func close() {
            // A word does not begin or end with an apostrophe or hyphen.
            let trimmed = word.trimmingCharacters(in: CharacterSet(charactersIn: "'’-"))
            if !trimmed.isEmpty { out.append(Token(raw: trimmed, key: trimmed.lowercased().replacingOccurrences(of: "’", with: "'"), endsSentence: false)) }
            word = ""
        }
        for c in text {
            let han = c.unicodeScalars.contains(where: isHan)
            if han {
                close()
                out.append(Token(raw: String(c), key: String(c), endsSentence: false))
            } else if c.isLetter || c.isNumber || ((c == "'" || c == "’" || c == "-") && !word.isEmpty) {
                word.append(c)
            } else {
                close()
                if sentenceEnds.contains(c), !out.isEmpty { out[out.count - 1].endsSentence = true }
            }
        }
        close()
        return out
    }

    /// Words with a space between them, Chinese characters with none.
    static func joined(_ parts: [String]) -> String {
        var out = ""
        for part in parts where !part.isEmpty {
            if let last = out.unicodeScalars.last, let first = part.unicodeScalars.first, !(isHan(last) && isHan(first)) { out += " " }
            out += part
        }
        return out
    }

    // MARK: looking at the text field

    /// Works what the text field now shows into the copy. Returns false when
    /// the text is not recognisably the same text (another message, another field).
    @discardableResult
    public mutating func see(_ text: String) -> Bool {
        let seen = EditWatch.tokens(text)
        guard !seen.isEmpty, seen.count <= EditWatch.longestWords * 2 else { return false }
        let liveAt = slots.indices.filter { slots[$0].live }
        let have = liveAt.map { slots[$0].text.lowercased().replacingOccurrences(of: "’", with: "'") }
        let pairs = EditWatch.commonRun(have, seen.map { $0.key })

        struct Hunk {
            var range: Range<Int>
            var new: [Token]
        }
        var hunks: [Hunk] = []

        if pairs.isEmpty {
            // No word left in common. Only a very short text, wholly retyped, is still taken as the same text.
            guard liveAt.count <= 3, seen.count <= 3, slots.allSatisfy({ $0.ours }) else { return false }
            hunks.append(Hunk(range: 0..<slots.count, new: seen))
        } else {
            // One shared word is not enough to place a longer window.
            if pairs.count < 2 && (seen.count > 3 || liveAt.count > 3) { return false }
            if pairs.count * 3 < min(seen.count, liveAt.count) { return false }

            // Between two words that are still there.
            for i in 1..<max(1, pairs.count) {
                let left = pairs[i - 1], right = pairs[i]
                let range = (liveAt[left.0] + 1)..<liveAt[right.0]
                let new = Array(seen[(left.1 + 1)..<right.1])
                if !range.isEmpty || !new.isEmpty { hunks.append(Hunk(range: range, new: new)) }
            }

            // Before the first shared word: the window starts where a sentence starts, or it is cut off there.
            let first = pairs[0]
            let lead = Array(seen[0..<first.1])
            if !lead.isEmpty {
                let end = liveAt[first.0]
                var start = end
                var passed = 0
                var found = false
                while true {
                    if start == 0 { found = true; break }
                    // The nearest word before this point, deleted ones aside.
                    var before = start - 1
                    while before > 0 && !slots[before].live { before -= 1 }
                    if !slots[before].live { start = 0; found = true; break }
                    if slots[before].endsSentence { start = before + 1; found = true; break }
                    passed += 1
                    if passed > 3 { break }
                    start = before
                }
                if found {
                    let old = EditWatch.joined(slots[start..<end].filter { $0.live }.map { $0.text }).lowercased()
                    let new = EditWatch.joined(lead.map { $0.raw }).lowercased()
                    // A window cut off mid-word shows the end of a word, not a correction of it.
                    if old.isEmpty || !old.hasSuffix(new) { hunks.append(Hunk(range: start..<end, new: lead)) }
                }
            }

            // After the last shared word, likewise up to the end of its sentence.
            let last = pairs[pairs.count - 1]
            let tail = Array(seen[(last.1 + 1)...])
            if !tail.isEmpty {
                let start = liveAt[last.0] + 1
                var end = start
                var found = true
                if !seen[last.1].endsSentence {
                    var passed = 0
                    while end < slots.count {
                        if slots[end].live {
                            passed += 1
                            if passed > 3 { found = false; break }
                            if slots[end].endsSentence { end += 1; break }
                        }
                        end += 1
                    }
                }
                if found {
                    let old = EditWatch.joined(slots[start..<end].filter { $0.live }.map { $0.text }).lowercased()
                    let new = EditWatch.joined(tail.map { $0.raw }).lowercased()
                    // Cut off mid-word, or a word still being typed over the old one.
                    if old.isEmpty || !old.hasPrefix(new) { hunks.append(Hunk(range: start..<end, new: tail)) }
                }
            }

            // The shared words keep the user's capitals and sentence ends.
            for (ci, si) in pairs {
                slots[liveAt[ci]].text = seen[si].raw
                slots[liveAt[ci]].endsSentence = seen[si].endsSentence
            }
        }

        // From the end backwards, so earlier positions stay valid.
        for hunk in hunks.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            let old = Array(slots[hunk.range])
            let orig = EditWatch.joined(old.map { $0.orig })
            let ours: Bool
            if old.isEmpty {
                let left = hunk.range.lowerBound > 0 ? slots[hunk.range.lowerBound - 1].ours : true
                let right = hunk.range.upperBound < slots.count ? slots[hunk.range.upperBound].ours : true
                ours = left && right
            } else {
                ours = old.contains { $0.ours }
            }
            var made: [Slot] = []
            if hunk.new.isEmpty {
                if !orig.isEmpty { made = [Slot(text: "", orig: orig, follows: false, ours: ours, endsSentence: false)] }
            } else {
                for (i, token) in hunk.new.enumerated() {
                    made.append(Slot(text: token.raw, orig: i == 0 ? orig : "", follows: i > 0, ours: ours, endsSentence: token.endsSentence))
                }
            }
            slots.replaceSubrange(hunk.range, with: made)
            if ours { changed = true }
        }
        return true
    }

    /// The longest run of words the two share, in order (pairs of positions).
    static func commonRun(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        let n = a.count, m = b.count
        if n == 0 || m == 0 { return [] }
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var out: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] {
                out.append((i, j))
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return out
    }

    // MARK: what was corrected

    /// The words of the dictation that now read differently, each with what
    /// replaced it. Words that were only added or only deleted are not here.
    public func fixes() -> [Fix] {
        // Changes that touch each other count as one: "pie say" corrected word by word is one correction.
        struct Group {
            var orig: String
            var text: String
            var ours: Bool
        }
        var groups: [Group] = []
        for slot in slots {
            if slot.follows, !groups.isEmpty {
                groups[groups.count - 1].text = EditWatch.joined([groups[groups.count - 1].text, slot.text])
            } else {
                groups.append(Group(orig: slot.orig, text: slot.text, ours: slot.ours))
            }
        }
        func same(_ g: Group) -> Bool { EditWatch.letters(g.orig) == EditWatch.letters(g.text) }

        var out: [Fix] = []
        var heard: [String] = []
        var meant: [String] = []
        func close() {
            let h = EditWatch.joined(heard), m = EditWatch.joined(meant)
            heard = []
            meant = []
            guard !h.isEmpty, !m.isEmpty, EditWatch.letters(h) != EditWatch.letters(m) else { return }
            guard EditWatch.tokens(h).count <= 4, EditWatch.tokens(m).count <= 4 else { return }
            if !out.contains(Fix(heard: h, meant: m)) { out.append(Fix(heard: h, meant: m)) }
        }
        for g in groups {
            // A changed word of the dictation, or one deleted from it, carries the correction on.
            if g.ours, !g.orig.isEmpty, !same(g) {
                heard.append(g.orig)
                meant.append(g.text)
            } else {
                close()
            }
        }
        close()
        return out
    }

    // MARK: was it misheard, or reworded?

    /// Letters and digits only, lower case: what is left when capitals and punctuation do not count.
    static func letters(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Roughly how a word sounds: its consonants, with those that are easily mixed up counted as one.
    static func skeleton(_ text: String) -> String {
        let map: [Character: Character] = ["c": "k", "q": "k", "g": "k", "d": "t", "b": "p", "v": "f", "z": "s", "x": "s", "j": "s", "m": "n", "r": "l"]
        var out: [Character] = []
        for c in letters(text) where !"aeiouyhw".contains(c) && c.isLetter {
            let sound = map[c] ?? c
            if out.last != sound { out.append(sound) }
        }
        return String(out)
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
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

    static func likeness(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        return longest == 0 ? 0 : 1 - Double(distance(a, b)) / Double(longest)
    }

    /// Do the two sound enough alike that one could have been heard as the other?
    static func soundAlike(_ a: String, _ b: String) -> Bool {
        let x = letters(a), y = letters(b)
        if likeness(x, y) >= 0.6 { return true }
        let p = skeleton(a), q = skeleton(b)
        return !p.isEmpty && !q.isEmpty && likeness(p, q) >= 0.6
    }

    private static let endings = ["s", "es", "ed", "d", "ing", "ly", "er", "est", "'s", "n't"]

    /// Decides whether a correction is worth remembering. `isCommon` says
    /// whether a word is an everyday English word.
    public static func verdict(_ fix: Fix, isCommon: (String) -> Bool) -> Verdict {
        let h = letters(fix.heard), m = letters(fix.meant)
        if h.isEmpty || m.isEmpty || h == m { return .no }
        // Figures that were changed are a different figure, not a mishearing to remember.
        if m.allSatisfy({ $0.isNumber }) || h.allSatisfy({ $0.isNumber }) { return .no }
        let heardWords = tokens(fix.heard).filter { !hasHan($0.raw) }.map { $0.key }
        let meantWords = tokens(fix.meant).filter { !hasHan($0.raw) }.map { $0.key }
        let heardHan = hasHan(fix.heard), meantHan = hasHan(fix.meant)

        if heardHan || meantHan {
            // Sound cannot be compared across scripts here. An English word that
            // is no everyday word, where Chinese was said, is a mishearing; the rest may be a translation.
            if heardHan != meantHan {
                let latin = heardHan ? meantWords : heardWords
                return latin.contains { !isCommon($0) } ? .learn : .ifRepeated
            }
            return .ifRepeated
        }

        if !soundAlike(fix.heard, fix.meant) { return .no }
        // The same word with a different ending is grammar, not hearing.
        if heardWords.count == 1, meantWords.count == 1 {
            let a = heardWords[0], b = meantWords[0]
            let (short, long) = a.count <= b.count ? (a, b) : (b, a)
            if long.hasPrefix(short), endings.contains(String(long.dropFirst(short.count))) { return .no }
        }
        // A name, a Singlish word or a term: it will be said again, so remember it at once.
        if meantWords.contains(where: { !isCommon($0) }) { return .learn }
        // Two everyday words: a slip of the ear this once, unless it keeps happening.
        return .ifRepeated
    }
}
