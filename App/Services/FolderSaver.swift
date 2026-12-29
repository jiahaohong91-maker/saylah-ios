import Foundation
import SayLahCore

/// Saves each dictation into a daily text file. By default that is the
/// app's own Documents folder (visible in the Files app under "On My
/// iPhone > SayLah"). The user can instead pick any folder the Files app
/// offers, such as iCloud Drive.
enum FolderSaver {
    private static let bookmarkKey = "saveFolderBookmark"

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var hasCustomFolder: Bool {
        UserDefaults.standard.data(forKey: bookmarkKey) != nil
    }

    static var folderName: String {
        guard let url = resolve() else { return "On My iPhone > SayLah" }
        return url.lastPathComponent
    }

    static func setFolder(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return false }
        UserDefaults.standard.set(data, forKey: bookmarkKey)
        return true
    }

    static func clearFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }

    private static func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
        return url
    }

    /// Saves a voice note as its own text file in a "Notes" folder, named
    /// after the date and the note's title (its first line). Returns nil on
    /// success, or a message to show.
    static func saveNote(_ entry: HistoryEntry) -> String? {
        let custom = resolve()
        let base = custom ?? documents
        let scoped = custom?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { custom?.stopAccessingSecurityScopedResource() } }

        let folder = base.appendingPathComponent("Notes", isDirectory: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        let firstLine = entry.finalText.split(whereSeparator: { $0 == "\n" }).first.map(String.init) ?? ""
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let title = String(firstLine.unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
            .trimmingCharacters(in: .whitespaces).prefix(50))
        let stem = "\(stamp.string(from: entry.ts)) \(title.isEmpty ? "Voice note" : title)"
        guard let data = (entry.finalText + "\n").data(using: .utf8) else { return "Could not prepare the note to save." }

        var failure: String?
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordError) { target in
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                // A second note in the same minute with the same first line gets a number, not the first one's place.
                var file = target.appendingPathComponent(stem + ".txt")
                var copy = 2
                while FileManager.default.fileExists(atPath: file.path), copy < 100 {
                    file = target.appendingPathComponent("\(stem) \(copy).txt")
                    copy += 1
                }
                try data.write(to: file, options: [.atomic])
            } catch {
                failure = "Could not save the note to \(base.lastPathComponent): \(error.localizedDescription)"
            }
        }
        if let e = coordError { failure = "Could not save the note to \(base.lastPathComponent): \(e.localizedDescription)" }
        return failure
    }

    /// Returns nil on success, or a message to show.
    static func append(_ entry: HistoryEntry, includeOriginal: Bool) -> String? {
        let custom = resolve()
        let folder = custom ?? documents
        let scoped = custom?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { custom?.stopAccessingSecurityScopedResource() } }

        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm"
        let file = folder.appendingPathComponent("SayLah \(day.string(from: entry.ts)).md")

        var block = "## \(time.string(from: entry.ts))\n\n\(entry.finalText)\n\n"
        if includeOriginal && entry.transcript != entry.finalText && !entry.transcript.isEmpty {
            block += "> Original: \(entry.transcript.replacingOccurrences(of: "\n", with: " "))\n\n"
        }
        guard let data = block.data(using: .utf8) else { return "Could not prepare the text to save." }

        var failure: String?
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: &coordError) { target in
            do {
                if FileManager.default.fileExists(atPath: target.path) {
                    let handle = try FileHandle(forWritingTo: target)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } else {
                    try data.write(to: target, options: [.atomic])
                }
            } catch {
                failure = "Could not save to \(folder.lastPathComponent): \(error.localizedDescription)"
            }
        }
        if let e = coordError { failure = "Could not save to \(folder.lastPathComponent): \(e.localizedDescription)" }
        return failure
    }
}
