import Foundation

/// Mixed error rate for English + Chinese text: English is compared word by
/// word and Chinese character by character, the usual way to score speech
/// that switches between the two.
public enum Score {
    public struct Op: Equatable, Sendable {
        public enum Kind: String, Sendable { case ok, sub, del, ins }
        public var kind: Kind
        public var ref: String
        public var hyp: String
    }

    public struct Result: Sendable {
        public var errors: Int
        public var refTokens: Int
        public var rate: Double
        public var ops: [Op]
    }

    static func isCJK(_ u: Unicode.Scalar) -> Bool {
        let v = u.value
        return (v >= 0x3400 && v <= 0x4DBF) || (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0xF900 && v <= 0xFAFF)
    }

    static func isCJK(_ s: String) -> Bool {
        guard let u = s.unicodeScalars.first else { return false }
        return isCJK(u)
    }

    public static func tokenize(_ text: String) -> [String] {
        var out: [String] = []
        var word = ""
        let apostrophe = CharacterSet(charactersIn: "'")
        func flush() {
            if !word.isEmpty {
                let w = word.trimmingCharacters(in: apostrophe)
                if !w.isEmpty { out.append(w) }
                word = ""
            }
        }
        let s = text.precomposedStringWithCompatibilityMapping
            .lowercased()
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
        for ch in s {
            if let u = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, isCJK(u) {
                flush()
                out.append(String(ch))
            } else if ch.isLetter || ch.isNumber || ch == "'" {
                word.append(ch)
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    /// Levenshtein distance over tokens, with the list of edits so the UI
    /// can show which words were wrong.
    public static func align(_ ref: [String], _ hyp: [String]) -> (distance: Int, ops: [Op]) {
        let n = ref.count
        let m = hyp.count
        var d = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 { for i in 1...n { d[i][0] = i } }
        if m > 0 { for j in 1...m { d[0][j] = j } }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let cost = ref[i - 1] == hyp[j - 1] ? 0 : 1
                    d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                }
            }
        }
        var ops: [Op] = []
        var i = n
        var j = m
        while i > 0 || j > 0 {
            if i > 0 && j > 0 && ref[i - 1] == hyp[j - 1] && d[i][j] == d[i - 1][j - 1] {
                ops.append(Op(kind: .ok, ref: ref[i - 1], hyp: hyp[j - 1]))
                i -= 1
                j -= 1
            } else if i > 0 && j > 0 && d[i][j] == d[i - 1][j - 1] + 1 {
                ops.append(Op(kind: .sub, ref: ref[i - 1], hyp: hyp[j - 1]))
                i -= 1
                j -= 1
            } else if i > 0 && d[i][j] == d[i - 1][j] + 1 {
                ops.append(Op(kind: .del, ref: ref[i - 1], hyp: ""))
                i -= 1
            } else {
                ops.append(Op(kind: .ins, ref: "", hyp: hyp[j - 1]))
                j -= 1
            }
        }
        ops.reverse()
        return (d[n][m], ops)
    }

    public static func errorRate(reference: String, hypothesis: String) -> Result {
        // Singlish words have no fixed spelling, so every spelling counts as the same word.
        let ref = Singlish.normalize(tokenize(reference))
        let hyp = Singlish.normalize(tokenize(hypothesis))
        let a = align(ref, hyp)
        let rate: Double
        if ref.isEmpty {
            rate = hyp.isEmpty ? 0 : 1
        } else {
            rate = Double(a.distance) / Double(ref.count)
        }
        return Result(errors: a.distance, refTokens: ref.count, rate: rate, ops: a.ops)
    }

    /// Pairs of (heard -> meant) worth offering as corrections. Neighbouring
    /// mistakes are merged so "day vee" -> "devi" is suggested as one fix.
    public static func suggestCorrections(_ ops: [Op]) -> [CheckRow.Fix] {
        var groups: [(heard: [String], meant: [String])] = []
        var cur: (heard: [String], meant: [String])?
        for o in ops {
            if o.kind == .ok {
                if let c = cur { groups.append(c) }
                cur = nil
                continue
            }
            var c = cur ?? (heard: [], meant: [])
            if !o.hyp.isEmpty { c.heard.append(o.hyp) }
            if !o.ref.isEmpty { c.meant.append(o.ref) }
            cur = c
        }
        if let c = cur { groups.append(c) }
        func join(_ toks: [String]) -> String {
            var acc = ""
            for t in toks {
                if acc.isEmpty {
                    acc = t
                } else {
                    let glue = (isCJK(t) && isCJK(String(acc.suffix(1)))) ? "" : " "
                    acc += glue + t
                }
            }
            return acc
        }
        return groups
            .filter { !$0.heard.isEmpty && !$0.meant.isEmpty && $0.heard.count <= 4 && $0.meant.count <= 4 }
            .map { CheckRow.Fix(heard: join($0.heard), meant: join($0.meant)) }
    }
}
