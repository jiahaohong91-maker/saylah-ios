import Foundation

public enum TextRules {
    /// Whole-word, case-insensitive replacement for corrections marked "always".
    public static func applyAlways(_ text: String, corrections: [Correction]) -> String {
        var out = text
        for c in corrections where c.always && !c.heard.isEmpty && !c.meant.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: c.heard)
            let asciiWord = c.heard.unicodeScalars.allSatisfy { u in
                u.isASCII && (CharacterSet.alphanumerics.contains(u) || u == "'" || u == " " || u == "-" || u == "_")
            }
            let pattern = asciiWord ? "(?<![\\p{L}\\p{N}])\(escaped)(?![\\p{L}\\p{N}])" : escaped
            guard let re = try? NSRegularExpression(pattern: pattern, options: asciiWord ? [.caseInsensitive] : []) else { continue }
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = re.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: NSRegularExpression.escapedTemplate(for: c.meant))
        }
        return out
    }

    /// Lines of a text file turned into practice sentences.
    public static func sentences(fromFile text: String) -> [String] {
        var t = text
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        var out: [String] = []
        for raw in t.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            // Drop list markers such as "- ", "* ", "3. " or "3) ".
            if let re = try? NSRegularExpression(pattern: "^(?:[-*•]|\\d+[.)])\\s+", options: []) {
                let r = NSRange(line.startIndex..<line.endIndex, in: line)
                line = re.stringByReplacingMatches(in: line, options: [], range: r, withTemplate: "")
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.count >= 2 && line.count <= 400 && !out.contains(line) { out.append(line) }
        }
        return out
    }

    public static func wordCount(_ text: String) -> Int {
        Score.tokenize(text).count
    }
}
