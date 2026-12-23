import Foundation
import SQLite3

/// Basic pinyin input: looks up Chinese words by their unaccented pinyin in
/// a small read-only dictionary bundled with the keyboard.
///
/// The first choice is the whole run of letters written out word by word
/// ("jintiantianqihenhao" offers 今天天气很好), picked by how common each
/// word is. After it come single words, longest first, so any part can be
/// chosen by hand. Words the user picks are remembered and offered first next
/// time. It has no sense of grammar, so it is less accurate on long
/// sentences than the Apple keyboard.
final class PinyinEngine {
    struct Candidate: Equatable {
        var word: String
        /// How many typed letters this word uses up.
        var consumed: Int
    }

    private var db: OpaquePointer?
    private var exact: OpaquePointer?
    private var prefix: OpaquePointer?
    private var total: Double = 60_000_000
    private var bestCache: [String: (word: String, freq: Double)?] = [:]
    /// Letters -> the word the user chose for them last time.
    var learned: [String: String] = [:]

    init?() {
        guard let path = Bundle(for: PinyinEngine.self).path(forResource: "pinyin", ofType: "sqlite") else { return nil }
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
            sqlite3_close(db)
            return nil
        }
        sqlite3_prepare_v2(db, "SELECT word FROM d WHERE py = ?1 ORDER BY freq DESC LIMIT ?2", -1, &exact, nil)
        sqlite3_prepare_v2(db, "SELECT word, py FROM d WHERE py > ?1 AND py < ?2 ORDER BY freq DESC LIMIT ?3", -1, &prefix, nil)
        if exact == nil || prefix == nil { return nil }
        var sum: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT SUM(freq) FROM d", -1, &sum, nil) == SQLITE_OK, sqlite3_step(sum) == SQLITE_ROW {
            let value = sqlite3_column_double(sum, 0)
            if value > 0 { total = value }
        }
        sqlite3_finalize(sum)
    }

    /// Remembers that the user picked `word` for these letters.
    func learn(_ letters: String, _ word: String) {
        if letters.isEmpty || word.isEmpty { return }
        if learned.count > 400, let any = learned.keys.first { learned[any] = nil }
        learned[letters] = word
        bestCache[letters] = nil
    }

    /// The most likely single word for exactly these letters.
    private func best(_ py: String) -> (word: String, freq: Double)? {
        if let known = learned[py] { return (known, total / 50) }
        if let cached = bestCache[py] { return cached }
        var found: (word: String, freq: Double)?
        if let stmt = bestStatement {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, py, -1, transient)
            if sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
                found = (String(cString: c), max(1, sqlite3_column_double(stmt, 1)))
            }
        }
        if bestCache.count > 4000 { bestCache.removeAll() }
        bestCache[py] = found
        return found
    }

    private lazy var bestStatement: OpaquePointer? = {
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT word, freq FROM d WHERE py = ?1 ORDER BY freq DESC LIMIT 1", -1, &stmt, nil)
        return stmt
    }()

    /// The letters written out as a run of words: the split whose words are
    /// most common overall. Covers as many letters as can be read as pinyin.
    func sentence(for letters: String) -> (candidate: Candidate, words: Int)? {
        let chars = Array(letters.prefix(60))
        let n = chars.count
        if n < 2 { return nil }
        var cost = [Double](repeating: Double.infinity, count: n + 1)
        var from = [Int](repeating: -1, count: n + 1)
        var word = [String](repeating: "", count: n + 1)
        var count = [Int](repeating: 0, count: n + 1)
        cost[0] = 0
        for i in 0..<n where cost[i] < Double.infinity {
            for length in 1...min(24, n - i) {
                guard let hit = best(String(chars[i..<(i + length)])) else { continue }
                // The fixed 2.0 per word favours fewer, longer words.
                let c = cost[i] - log(hit.freq / total) + 2.0
                if c < cost[i + length] {
                    cost[i + length] = c
                    from[i + length] = i
                    word[i + length] = hit.word
                    count[i + length] = count[i] + 1
                }
            }
        }
        var end = n
        while end > 0 && cost[end] == Double.infinity { end -= 1 }
        if end == 0 { return nil }
        var pieces: [String] = []
        var at = end
        while at > 0 {
            pieces.append(word[at])
            at = from[at]
        }
        return (Candidate(word: pieces.reversed().joined(), consumed: end), count[end])
    }

    deinit {
        sqlite3_finalize(exact)
        sqlite3_finalize(prefix)
        sqlite3_finalize(bestStatement)
        sqlite3_close(db)
    }

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func exactMatches(_ py: String, limit: Int32) -> [String] {
        guard let stmt = exact else { return [] }
        sqlite3_reset(stmt)
        sqlite3_bind_text(stmt, 1, py, -1, transient)
        sqlite3_bind_int(stmt, 2, limit)
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) { out.append(String(cString: c)) }
        }
        return out
    }

    private func completions(_ py: String, limit: Int32) -> [String] {
        guard let stmt = prefix else { return [] }
        sqlite3_reset(stmt)
        sqlite3_bind_text(stmt, 1, py, -1, transient)
        sqlite3_bind_text(stmt, 2, py + "{", -1, transient)
        sqlite3_bind_int(stmt, 3, limit)
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) { out.append(String(cString: c)) }
        }
        return out
    }

    /// `letters` must be lowercase a-z.
    func candidates(for letters: String) -> [Candidate] {
        let n = letters.count
        if n == 0 { return [] }
        var out: [Candidate] = []
        var seen = Set<String>()
        func add(_ words: [String], _ consumed: Int) {
            for w in words where !seen.contains(w) {
                seen.insert(w)
                out.append(Candidate(word: w, consumed: consumed))
            }
        }
        // What the user picked for these letters before, then the whole run as a sentence.
        if let known = learned[letters] {
            add([known], n)
        }
        if let whole = sentence(for: letters), whole.words >= 2 {
            add([whole.candidate.word], whole.candidate.consumed)
        }
        let capped = min(n, 28)
        if capped == n {
            add(exactMatches(letters, limit: 30), n)
            if n >= 2 { add(completions(letters, limit: 12), n) }
        }
        var len = min(capped, n - 1)
        while len >= 1 && out.count < 60 {
            add(exactMatches(String(letters.prefix(len)), limit: len <= 2 ? 30 : 10), len)
            len -= 1
        }
        return Array(out.prefix(60))
    }
}
