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

    // MARK: finished dictations, waiting for the app

    private static var inbox: URL? {
        guard let dir = url("inbox") else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func post(_ entry: HistoryEntry) {
        guard let dir = inbox, let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: dir.appendingPathComponent("\(entry.id).json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Returns what the keyboard left, oldest first, and empties the inbox.
    static func drain() -> [HistoryEntry] {
        guard let dir = inbox,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [HistoryEntry] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data) {
                out.append(entry)
            }
            try? FileManager.default.removeItem(at: file)
        }
        return out.sorted { $0.ts < $1.ts }
    }
}
