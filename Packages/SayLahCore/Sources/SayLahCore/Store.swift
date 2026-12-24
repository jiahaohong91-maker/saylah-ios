import Foundation

/// Small JSON-file store. Files are written atomically, so a crash mid-write
/// cannot leave a half-written file behind. Use from one thread (the main one).
public final class FileStore {
    public let dir: URL
    public let samplesDir: URL

    public private(set) var settings: AppSettings
    public private(set) var history: [HistoryEntry]
    public private(set) var corrections: [Correction]
    public private(set) var samples: [VoiceSample]

    private let fm = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(dir: URL) {
        self.dir = dir
        self.samplesDir = dir.appendingPathComponent("samples", isDirectory: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .millisecondsSince1970
        encoder = e
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        decoder = d
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: samplesDir, withIntermediateDirectories: true)
        settings = AppSettings()
        history = []
        corrections = []
        samples = []
        settings = read("settings", AppSettings.self) ?? AppSettings()
        history = read("history", [HistoryEntry].self) ?? []
        corrections = read("corrections", [Correction].self) ?? []
        samples = read("samples", [VoiceSample].self) ?? []
        pruneHistory()
    }

    private func file(_ name: String) -> URL {
        dir.appendingPathComponent(name + ".json")
    }

    private func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        let url = file(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let value = try? decoder.decode(type, from: data) { return value }
        // Keep the unreadable file for inspection instead of overwriting it.
        let aside = dir.appendingPathComponent("\(name).json.broken-\(Int(Date().timeIntervalSince1970))")
        try? fm.moveItem(at: url, to: aside)
        return nil
    }

    private func write<T: Encodable>(_ name: String, _ value: T) {
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: file(name), options: [.atomic])
    }

    // MARK: settings

    public func update(_ change: (inout AppSettings) -> Void) {
        var s = settings
        change(&s)
        settings = s
        write("settings", s)
    }

    // MARK: history

    public func pruneHistory() {
        let before = history.count
        if settings.historyDays > 0 {
            let cutoff = Date().addingTimeInterval(-Double(settings.historyDays) * 86400)
            history = history.filter { $0.ts >= cutoff }
        }
        if history.count > 3000 { history = Array(history.prefix(3000)) }
        if history.count != before { write("history", history) }
    }

    @discardableResult
    public func addHistory(_ entry: HistoryEntry) -> HistoryEntry {
        history.insert(entry, at: 0)
        pruneHistory()
        write("history", history)
        return entry
    }

    public func searchHistory(_ query: String, limit: Int = 300) -> [HistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = q.isEmpty ? history : history.filter { ($0.finalText + " " + $0.transcript).lowercased().contains(q) }
        return Array(list.prefix(limit))
    }

    public func updateHistory(id: String, _ change: (inout HistoryEntry) -> Void) {
        guard let i = history.firstIndex(where: { $0.id == id }) else { return }
        change(&history[i])
        write("history", history)
    }

    public func deleteHistory(id: String) {
        history.removeAll { $0.id == id }
        write("history", history)
        deleteRecentAudio(id: id)
    }

    public func clearHistory() {
        history = []
        write("history", history)
        deleteAllRecentAudio()
    }

    // MARK: corrections

    @discardableResult
    public func saveCorrection(_ c: Correction) -> Correction? {
        let clean = Correction(id: c.id, heard: c.heard, meant: c.meant, note: c.note, always: c.always && !c.heard.isEmpty)
        if clean.meant.isEmpty { return nil }
        if let i = corrections.firstIndex(where: { $0.id == clean.id }) {
            corrections[i] = clean
        } else if let i = corrections.firstIndex(where: { $0.heard.lowercased() == clean.heard.lowercased() && $0.meant.lowercased() == clean.meant.lowercased() }) {
            var merged = clean
            merged.id = corrections[i].id
            corrections[i] = merged
        } else {
            corrections.insert(clean, at: 0)
        }
        write("corrections", corrections)
        return clean
    }

    public func deleteCorrection(id: String) {
        corrections.removeAll { $0.id == id }
        write("corrections", corrections)
    }

    // MARK: voice samples

    public func samplePath(_ id: String) -> URL {
        samplesDir.appendingPathComponent(id + ".wav")
    }

    /// One recording per sentence: a re-recording replaces the old one.
    @discardableResult
    public func addSample(text: String, wav: Data, durationSec: Double) -> VoiceSample? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || wav.isEmpty { return nil }
        let s = VoiceSample(text: t, durationSec: (durationSec * 10).rounded() / 10)
        do {
            try wav.write(to: samplePath(s.id), options: [.atomic])
        } catch {
            return nil
        }
        for old in samples where old.text == t { try? fm.removeItem(at: samplePath(old.id)) }
        samples.removeAll { $0.text == t }
        samples.append(s)
        write("samples", samples)
        return s
    }

    // MARK: learning from corrections

    private var recentDir: URL { dir.appendingPathComponent("recent", isDirectory: true) }

    private func recentPath(_ id: String) -> URL {
        recentDir.appendingPathComponent(id + ".wav")
    }

    /// Keeps the sound of a short dictation for a while, so that correcting
    /// its text later can teach SayLah how the speaker said it. Only the
    /// newest few are kept.
    public func saveRecentAudio(id: String, wav: Data, keep: Int = 20) {
        if id.isEmpty || wav.isEmpty { return }
        try? fm.createDirectory(at: recentDir, withIntermediateDirectories: true)
        try? wav.write(to: recentPath(id), options: [.atomic])
        let files = ((try? fm.contentsOfDirectory(at: recentDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "wav" }
        if files.count <= keep { return }
        let dated = files.map { url -> (URL, Date) in
            (url, ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate) ?? .distantPast)
        }
        for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(keep) { try? fm.removeItem(at: url) }
    }

    public func recentAudio(id: String) -> Data? {
        try? Data(contentsOf: recentPath(id))
    }

    public func hasRecentAudio(id: String) -> Bool {
        fm.fileExists(atPath: recentPath(id).path)
    }

    public func deleteRecentAudio(id: String) {
        try? fm.removeItem(at: recentPath(id))
    }

    public func deleteAllRecentAudio() {
        try? fm.removeItem(at: recentDir)
    }

    /// Turns a corrected dictation into a voice sample: its sound plus the
    /// words the speaker really said. Correcting the same dictation again
    /// replaces the sample. `missed` is how much of it Gemini got wrong, so
    /// the samples it struggled with most are sent first.
    @discardableResult
    public func learn(entryID: String, exactWords: String, missed: Double) -> VoiceSample? {
        let text = exactWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let wav = recentAudio(id: entryID) else { return nil }
        let seconds = Wav.duration(wav: wav)
        if seconds < 0.6 || seconds > 30 { return nil }
        let id = "fix-" + entryID
        var s = VoiceSample(id: id, text: text, durationSec: (seconds * 10).rounded() / 10)
        s.learned = true
        s.baselineErr = max(0.2, min(1, missed))
        do {
            try wav.write(to: samplePath(id), options: [.atomic])
        } catch {
            return nil
        }
        for old in samples where old.id != id && old.text == text { try? fm.removeItem(at: samplePath(old.id)) }
        samples.removeAll { $0.id == id || $0.text == text }
        samples.append(s)
        write("samples", samples)
        return s
    }

    public func updateSample(id: String, _ change: (inout VoiceSample) -> Void) {
        guard let i = samples.firstIndex(where: { $0.id == id }) else { return }
        change(&samples[i])
        write("samples", samples)
    }

    public func deleteSample(id: String) {
        try? fm.removeItem(at: samplePath(id))
        samples.removeAll { $0.id == id }
        write("samples", samples)
    }

    public func deleteAllSamples() {
        for s in samples { try? fm.removeItem(at: samplePath(s.id)) }
        samples = []
        write("samples", samples)
    }

    public func sampleData(_ id: String) -> Data? {
        try? Data(contentsOf: samplePath(id))
    }

    /// The samples sent along with each dictation. Ones Gemini got wrong on
    /// its own (from the accuracy check) teach it the most, so they go first.
    public func pickSamples(count: Int, excluding: String? = nil, maxTotalSeconds: Double = 90) -> [Prompt.Reference] {
        if count <= 0 { return [] }
        let usable = samples.enumerated().filter { $0.element.use && $0.element.id != excluding }
        let sorted = usable.sorted { a, b in
            let ka = a.element.baselineErr ?? 0.15
            let kb = b.element.baselineErr ?? 0.15
            if ka != kb { return ka > kb }
            return a.offset < b.offset
        }
        var out: [Prompt.Reference] = []
        var total = 0.0
        for item in sorted {
            if out.count >= count { break }
            let s = item.element
            if total + s.durationSec > maxTotalSeconds { continue }
            guard let data = sampleData(s.id), !data.isEmpty else { continue }
            out.append(Prompt.Reference(text: s.text, base64: data.base64EncodedString()))
            total += s.durationSec
        }
        return out
    }

    // MARK: accuracy check

    public func lastCheck() -> CheckSummary? {
        read("check", CheckSummary.self)
    }

    public func saveCheck(_ c: CheckSummary) {
        write("check", c)
    }

    // MARK: everything

    public func wipeAll() {
        deleteAllSamples()
        deleteAllRecentAudio()
        history = []
        corrections = []
        settings = AppSettings()
        for name in ["settings", "history", "corrections", "samples", "check"] {
            try? fm.removeItem(at: file(name))
        }
    }
}
