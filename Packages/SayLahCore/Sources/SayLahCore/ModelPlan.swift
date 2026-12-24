import Foundation

/// Which models have used up their free daily allowance, and until when.
public struct ModelLimits: Codable, Equatable, Sendable {
    public var until: [String: Date] = [:]

    public init() {}

    public func isLimited(_ model: String, now: Date = Date()) -> Bool {
        (until[model] ?? .distantPast) > now
    }

    /// Returns true if anything changed.
    @discardableResult
    public mutating func mark(_ models: [String], now: Date = Date()) -> Bool {
        var changed = false
        let reset = ModelPlan.nextReset(after: now)
        for m in models where !m.isEmpty && until[m] != reset {
            until[m] = reset
            changed = true
        }
        let before = until.count
        until = until.filter { $0.value > now }
        return changed || until.count != before
    }
}

/// Smart model order: the most accurate model first, stepping down as each
/// one reaches its free daily limit, and back up again when the limits reset.
public enum ModelPlan {
    /// Most accurate first. On a free key the two Flash models allow few
    /// requests a day and the two Flash-Lite models allow many.
    public static let smartChain = ["gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite"]

    /// The models this user's settings ask for, best first.
    public static func chosen(_ s: AppSettings) -> [String] {
        var out: [String] = []
        for m in (s.smartModels ? smartChain : [s.model, s.backupModel]) where !m.isEmpty && !out.contains(m) { out.append(m) }
        return out
    }

    /// The models to try now: the chosen ones minus any known to be over
    /// their daily limit. If every one is over, all are tried anyway, in
    /// case the record is out of date.
    public static func order(_ s: AppSettings, limits: ModelLimits, now: Date = Date()) -> [String] {
        let all = chosen(s)
        let open = all.filter { !limits.isLimited($0, now: now) }
        return open.isEmpty ? all : open
    }

    /// The models that hear best: the top two of the smart order, or the
    /// chosen main model when the smart order is off.
    public static func best(_ s: AppSettings) -> [String] {
        s.smartModels ? Array(smartChain.prefix(2)) : [s.model].filter { !$0.isEmpty }
    }

    /// True when every one of the models that hear best is over its free
    /// daily limit: the moment a different listener is worth using.
    public static func bestModelsOut(_ s: AppSettings, limits: ModelLimits, now: Date = Date()) -> Bool {
        let top = best(s)
        return !top.isEmpty && top.allSatisfy { limits.isLimited($0, now: now) }
    }

    /// The models to tidy text with (no sound to hear): the Flash-Lite ones
    /// first, since tidying is easy work and they have by far the larger
    /// free allowance, then the others. Ones over their limit are skipped.
    public static func tidyOrder(_ s: AppSettings, limits: ModelLimits, now: Date = Date()) -> [String] {
        var all: [String] = []
        let known = smartChain + chosen(s)
        for m in known.filter({ $0.contains("lite") }) + known.filter({ !$0.contains("lite") }) where !m.isEmpty && !all.contains(m) {
            all.append(m)
        }
        let open = all.filter { !limits.isLimited($0, now: now) }
        return open.isEmpty ? all : open
    }

    /// Google resets free daily limits at midnight Pacific time.
    public static func nextReset(after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? TimeZone(secondsFromGMT: -8 * 3600) ?? calendar.timeZone
        let startOfToday = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now.addingTimeInterval(86400)
    }
}

/// My words as a file that can be shared with someone else and imported.
public enum WordList {
    private struct File: Codable {
        var saylahWords: Int
        var words: [Word]
    }

    private struct Word: Codable {
        var meant: String
        var heard: String?
        var note: String?
        var always: Bool?
    }

    public static func export(_ corrections: [Correction]) -> Data {
        let words = corrections.filter { !$0.meant.isEmpty }.map {
            Word(meant: $0.meant, heard: $0.heard.isEmpty ? nil : $0.heard, note: $0.note.isEmpty ? nil : $0.note, always: $0.always ? true : nil)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(File(saylahWords: 1, words: words))) ?? Data()
    }

    /// Reads a file made by `export`, or plain text with one word per line.
    /// A text line may also be "heard => meant" to record a mishearing.
    public static func parse(_ data: Data) -> [Correction] {
        if let file = try? JSONDecoder().decode(File.self, from: data) {
            return file.words.compactMap { w in
                let meant = clean(w.meant)
                if meant.isEmpty { return nil }
                let heard = clean(w.heard ?? "")
                return Correction(heard: heard, meant: meant, note: clean(w.note ?? ""), always: (w.always ?? false) && !heard.isEmpty)
            }
        }
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var out: [Correction] = []
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = String(raw)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { continue }
            let parts = line.components(separatedBy: "=>")
            let meant = clean(parts.last ?? "")
            if meant.isEmpty { continue }
            out.append(Correction(heard: parts.count > 1 ? clean(parts[0]) : "", meant: meant))
        }
        return Array(out.prefix(2000))
    }

    private static func clean(_ s: String) -> String {
        String(s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }
}
