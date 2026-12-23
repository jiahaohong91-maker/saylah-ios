import Foundation

/// Everyday Singlish words: the spelling SayLah types, and the other
/// spellings people use for the same word.
///
/// Two uses. The list is given to Gemini so these words are recognised and
/// spelled one way, and the accuracy check treats every spelling of a word as
/// the same word, so "paiseh" against "pai seh" is not counted as a mistake.
/// A person's own My words always win over this list.
public enum Singlish {
    public struct Term: Sendable {
        public var spelling: String
        public var meaning: String
        public var others: [String]

        init(_ spelling: String, _ meaning: String = "", _ others: [String] = []) {
            self.spelling = spelling
            self.meaning = meaning
            self.others = others
        }
    }

    public static let terms: [Term] = [
        // Family
        Term("Kor Kor", "older brother", ["korkor", "gor gor", "gorgor", "ko ko", "koko"]),
        Term("Jie Jie", "older sister", ["jiejie", "che che", "cheche", "jeh jeh"]),
        Term("Mei Mei", "younger sister", ["meimei"]),
        Term("Di Di", "younger brother", ["didi"]),
        Term("Ah Ma", "grandmother", ["ahma"]),
        Term("Ah Gong", "grandfather", ["ahgong", "ah kong", "ahkong"]),
        // Exclamations
        Term("Alamak", "oh no", ["ala mak", "allamak"]),
        Term("Aiyo", "", ["aiyoh", "ai yo", "aiyoo"]),
        Term("Aiyah", "", ["aiya", "ai ya", "aiyaa"]),
        Term("Wa Lao Eh", "an exclamation of disbelief", ["walao eh", "walaoeh", "wah lau eh", "wah lao eh", "wa lau eh", "walau eh", "walaueh"]),
        Term("Wa Lao", "", ["walao", "wah lau", "wah lao", "wa lau", "walau"]),
        Term("Wah Piang", "", ["wa piang", "wapiang", "wah piang eh"]),
        // Everyday words
        Term("Pai Seh", "sorry, embarrassed", ["paiseh", "pai sei", "paisei", "pai say", "paisay"]),
        Term("shiok", "very good", ["syok", "shiock"]),
        Term("makan", "eat, food"),
        Term("tabao", "takeaway", ["dabao", "da bao", "ta bao", "tapao", "dapao", "ta pau", "tapau", "tapow", "ta pow", "dapow"]),
        Term("kena", "", ["kana"]),
        Term("sian", "bored, tired of it", ["sien"]),
        Term("bo jio", "did not invite", ["bojio", "boh jio"]),
        Term("jio", "invite"),
        Term("chope", "reserve a seat"),
        Term("kaypoh", "nosy", ["kay poh", "kaypo", "kepo"]),
        Term("atas", "posh"),
        Term("lepak", "relax"),
        Term("jialat", "bad, in trouble", ["jia lat", "jialak"]),
        Term("siao", "crazy"),
        Term("kiasu", "afraid to lose out", ["kia su"]),
        Term("kiasi", "", ["kia si"]),
        Term("ang moh", "", ["angmoh", "ang mo", "angmo"]),
        Term("kopitiam", "coffee shop", ["kopi tiam"]),
        Term("ulu", "remote"),
        Term("cheem", "deep, hard to understand", ["chim"]),
        Term("paktor", "dating", ["pak tor"]),
        Term("tompang", "", ["tumpang"]),
        Term("agak agak", "roughly"),
        Term("buay tahan", "cannot stand it", ["buey tahan", "bue tahan", "beh tahan"]),
        Term("tahan", "endure"),
        Term("suay", "unlucky", ["sway", "suey"]),
        Term("huat", "prosper"),
        Term("lobang", "a good deal or contact", ["lubang"]),
        Term("zhun", "accurate", ["zun"]),
        Term("chiong", "rush"),
        Term("sibeh", "very", ["sibei", "si beh", "si bei"]),
        Term("hao lian", "boastful", ["haolian", "how lian", "howlian"]),
        Term("bo liao", "nothing better to do", ["boliao", "boh liao"]),
        Term("sabo", "to set someone up"),
        Term("swee", "nice"),
        Term("gostan", "reverse", ["go stan"]),
        // Sentence-ending particles
        Term("lah", "", ["la"]),
        Term("leh"),
        Term("lor", "", ["loh"]),
        Term("meh"),
        Term("sia", "", ["siah", "sial"]),
        Term("hor"),
        Term("liao", "already")
    ]

    /// One line for Gemini's instructions.
    public static var promptLine: String {
        let words = terms.map { $0.meaning.isEmpty ? $0.spelling : "\($0.spelling) (\($0.meaning))" }
        return "Singlish words the speaker may use, with the spelling to type: " + words.joined(separator: ", ") + "."
    }

    private static func key(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
    }

    /// Every spelling, as lowercase words, mapped to one token per term.
    private static let lookup: [[String]: String] = {
        var map: [[String]: String] = [:]
        for term in terms {
            let token = key(term.spelling).joined()
            for form in [term.spelling] + term.others {
                let words = key(form)
                if !words.isEmpty { map[words] = token }
            }
            map[[token]] = token
        }
        return map
    }()

    private static let longest: Int = lookup.keys.map { $0.count }.max() ?? 1

    /// Replaces each spelling of a listed word with one shared token, so
    /// different spellings compare as equal. Takes lowercase tokens.
    public static func normalize(_ tokens: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < tokens.count {
            var matched = false
            var length = min(longest, tokens.count - i)
            while length >= 1 {
                if let token = lookup[Array(tokens[i..<(i + length)])] {
                    out.append(token)
                    i += length
                    matched = true
                    break
                }
                length -= 1
            }
            if !matched {
                out.append(tokens[i])
                i += 1
            }
        }
        return out
    }
}
