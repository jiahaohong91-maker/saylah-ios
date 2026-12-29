import Foundation
import SayLahCore

/// What the keyboard needs to turn a recording into text by itself, when it
/// records without opening the app. The app writes the pack and the voice
/// samples; the keyboard reads them and leaves finished dictations in an
/// inbox for the app's history.
///
/// The pack holds the Gemini key, because the keyboard cannot read the app's
/// Keychain. It lives in the App Group container, which only SayLah and its
/// keyboard can open, is encrypted by iOS until the phone is first unlocked,
/// and is left out of backups. It is removed when "Record inside the
/// keyboard" is switched off.
enum Kit {
    struct Pack: Codable {
        var key = ""
        var settings = AppSettings()
        var corrections: [Correction] = []
    }

    struct Sample: Codable {
        var text: String
        var base64: String
    }

    private static func url(_ name: String) -> URL? {
        Bridge.container?.appendingPathComponent(name)
    }

    private static func save<T: Encodable>(_ name: String, _ value: T) {
        guard var file = url(name), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    private static func load<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        guard let file = url(name), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func write(_ pack: Pack) { save("kit.json", pack) }
    static func read() -> Pack? { load("kit.json", Pack.self) }

    static func writeSamples(_ samples: [Sample]) { save("kit-samples.json", samples) }
    static func readSamples() -> [Sample] { load("kit-samples.json", [Sample].self) ?? [] }

    static func clear() {
        for name in ["kit.json", "kit-samples.json"] {
            if let file = url(name) { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: words learned from corrections made in a text field, waiting for the app

    /// The keyboard uses these at once; the app moves them into My words when it next opens.
    static func learned() -> [Correction] { load("kit-learned.json", [Correction].self) ?? [] }

    /// Returns false when the same correction is already there.
    @discardableResult
    static func learn(_ correction: Correction) -> Bool {
        var all = learned()
        if all.contains(where: { same($0, correction) }) { return false }
        all.append(correction)
        // The newest are the ones that matter if the app is not opened for a long time.
        save("kit-learned.json", Array(all.suffix(100)))
        return true
    }

    static func same(_ a: Correction, _ b: Correction) -> Bool {
        a.heard.lowercased() == b.heard.lowercased() && a.meant.lowercased() == b.meant.lowercased()
    }

    /// Returns what the keyboard learned and empties the list.
    static func drainLearned() -> [Correction] {
        let all = learned()
        if let file = url("kit-learned.json") { try? FileManager.default.removeItem(at: file) }
        return all
    }

    // MARK: finished dictations, waiting for the app

    private static var inbox: URL? {
        guard let dir = url("inbox") else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// `wav` is the sound of a short dictation, kept so that correcting its
    /// text in the app can become a voice sample.
    static func post(_ entry: HistoryEntry, wav: Data? = nil) {
        guard let dir = inbox, let data = try? JSONEncoder().encode(entry) else { return }
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        if let wav = wav { try? wav.write(to: dir.appendingPathComponent("\(entry.id).wav"), options: options) }
        try? data.write(to: dir.appendingPathComponent("\(entry.id).json"), options: options)
        trimInbox(dir)
    }

    /// The app keeps the sound of the 20 most recent short dictations. Until it
    /// next opens, the keyboard holds no more than that either, and no more than 200 texts.
    static let soundsKept = 20
    private static func trimInbox(_ dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        func newestFirst(_ ext: String) -> [URL] {
            files.filter { $0.pathExtension == ext }.sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
        }
        for old in newestFirst("wav").dropFirst(soundsKept) { try? FileManager.default.removeItem(at: old) }
        for old in newestFirst("json").dropFirst(200) {
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.removeItem(at: old.deletingPathExtension().appendingPathExtension("wav"))
        }
    }

    /// Returns what the keyboard left, oldest first, and empties the inbox.
    static func drain() -> [(entry: HistoryEntry, wav: Data?)] {
        guard let dir = inbox,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [(entry: HistoryEntry, wav: Data?)] = []
        for file in files where file.pathExtension == "json" {
            let sound = file.deletingPathExtension().appendingPathExtension("wav")
            if let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data) {
                out.append((entry, try? Data(contentsOf: sound)))
            }
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: sound)
        }
        // Sounds left without their text (a write that was cut short) are not kept.
        for file in files where file.pathExtension == "wav" { try? FileManager.default.removeItem(at: file) }
        return out.sorted { $0.entry.ts < $1.entry.ts }
    }

    // MARK: which models are over their daily limit (shared by app and keyboard)

    private static var memoryLimits = ModelLimits()

    static func limits() -> ModelLimits {
        if Bridge.container == nil { return memoryLimits }
        return load("limits.json", ModelLimits.self) ?? ModelLimits()
    }

    /// Remembers that these models said their free daily limit is used up.
    static func noteDailyLimits(_ models: [String]) {
        if models.isEmpty { return }
        var current = limits()
        guard current.mark(models) else { return }
        if Bridge.container == nil {
            memoryLimits = current
        } else {
            save("limits.json", current)
        }
    }

    static func clearLimits() {
        memoryLimits = ModelLimits()
        if let file = url("limits.json") { try? FileManager.default.removeItem(at: file) }
    }
}
