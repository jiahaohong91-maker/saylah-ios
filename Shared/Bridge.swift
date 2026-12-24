import Foundation

/// How the app and its keyboard talk to each other.
///
/// iOS does not officially let a keyboard use the microphone, so the app can
/// do the recording and the Gemini call. They share a folder (the App Group
/// container) and send each other wake-up signals (Darwin notifications,
/// which carry no data).
///
///   keyboard -> app : signals "start.<style>", "stop", "cancel"
///   app -> keyboard : files state.json / result.json / config.json, plus a
///                     "changed" signal so the keyboard re-reads them
///
/// Typing only ever READS the shared folder, so it keeps working without Full
/// Access. Recording inside the keyboard (see Kit.swift) needs Full Access
/// and writes finished dictations to the shared folder for the app's history.
enum Bridge {
    static var groupID: String {
        (Bundle.main.object(forInfoDictionaryKey: "SLAppGroup") as? String) ?? ""
    }

    static var urlScheme: String {
        (Bundle.main.object(forInfoDictionaryKey: "SLURLScheme") as? String) ?? "saylah"
    }

    /// The automated tests point this at a temporary folder.
    static var overrideDirectory: URL?

    static var container: URL? {
        if let o = overrideDirectory { return o }
        let id = groupID
        if id.isEmpty { return nil }
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) else { return nil }
        let dir = base.appendingPathComponent("bridge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: signals

    /// The automated tests use this to keep one test's signals away from another's.
    static var signalPrefixOverride: String?

    static func signal(_ name: String) -> String { "\(signalPrefixOverride ?? groupID).\(name)" }
    static let startSignals = ["start.casual", "start.work", "start.neutral"]
    static let stopSignal = "stop"
    static let cancelSignal = "cancel"
    static let changedSignal = "changed"

    // MARK: files

    enum Phase: String, Codable {
        case idle, listening, transcribing, error
    }

    struct State: Codable, Equatable {
        var phase: Phase = .idle
        /// Seconds since 1970. The app refreshes this while its microphone
        /// session is alive; a stale value means the app is not running.
        var heartbeat: Double = 0
        var message: String = ""
        var micReady: Bool = false
        /// When listening began (seconds since 1970), for the keyboard's timer.
        var since: Double = 0
        /// How loud the microphone is right now, 0...1.
        var level: Float = 0

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            phase = (try? c.decodeIfPresent(Phase.self, forKey: .phase)) ?? .idle
            heartbeat = (try? c.decodeIfPresent(Double.self, forKey: .heartbeat)) ?? 0
            message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
            micReady = (try? c.decodeIfPresent(Bool.self, forKey: .micReady)) ?? false
            since = (try? c.decodeIfPresent(Double.self, forKey: .since)) ?? 0
            level = (try? c.decodeIfPresent(Float.self, forKey: .level)) ?? 0
        }

        var isAlive: Bool {
            Date().timeIntervalSince1970 - heartbeat < 2.5
        }
    }

    struct Result: Codable, Equatable {
        var id: String = ""
        var text: String = ""
        var at: Double = 0

        init(id: String = "", text: String = "", at: Double = 0) {
            self.id = id
            self.text = text
            self.at = at
        }

        var isFresh: Bool {
            !id.isEmpty && Date().timeIntervalSince1970 - at < 180
        }
    }

    struct Config: Codable, Equatable {
        var ready: Bool = false
        var hasKey: Bool = false
        var defaultStyle: String = "neutral"
        var trailingSpace: Bool = true
        var sounds: Bool = true
        /// Typing help on the keyboard.
        var autocorrect: Bool = true
        var keyHaptics: Bool = true
        /// The user's own words: never auto-corrected, and offered while typing.
        var words: [String] = []
        /// The mic button may record inside the keyboard instead of opening the app.
        var localMic: Bool = false
        /// Holding the mic key records until it is let go (only when recording inside the keyboard).
        var holdToTalk: Bool = true

        init() {}

        /// Missing keys keep their defaults, so the app and keyboard can be
        /// updated in either order.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ready = (try? c.decodeIfPresent(Bool.self, forKey: .ready)) ?? false
            hasKey = (try? c.decodeIfPresent(Bool.self, forKey: .hasKey)) ?? false
            defaultStyle = (try? c.decodeIfPresent(String.self, forKey: .defaultStyle)) ?? "neutral"
            trailingSpace = (try? c.decodeIfPresent(Bool.self, forKey: .trailingSpace)) ?? true
            sounds = (try? c.decodeIfPresent(Bool.self, forKey: .sounds)) ?? true
            autocorrect = (try? c.decodeIfPresent(Bool.self, forKey: .autocorrect)) ?? true
            keyHaptics = (try? c.decodeIfPresent(Bool.self, forKey: .keyHaptics)) ?? true
            words = (try? c.decodeIfPresent([String].self, forKey: .words)) ?? []
            localMic = (try? c.decodeIfPresent(Bool.self, forKey: .localMic)) ?? false
            holdToTalk = (try? c.decodeIfPresent(Bool.self, forKey: .holdToTalk)) ?? true
        }
    }

    private static func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        guard let url = container?.appendingPathComponent(name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    private static func write<T: Encodable>(_ name: String, _ value: T) -> Bool {
        guard let url = container?.appendingPathComponent(name), let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    /// The most recent dictation, so the keyboard can type it again.
    struct Last: Codable, Equatable {
        var text: String = ""
        var exact: String = ""
        var at: Double = 0
    }

    static func readLast() -> Last? {
        guard let last = read("last.json", Last.self), !last.text.isEmpty else { return nil }
        return last
    }

    static func writeLast(text: String, exact: String) {
        write("last.json", Last(text: text, exact: exact, at: Date().timeIntervalSince1970))
    }

    static func clearLast() {
        if let url = container?.appendingPathComponent("last.json") { try? FileManager.default.removeItem(at: url) }
    }

    static func readState() -> State { read("state.json", State.self) ?? State() }
    static func readResult() -> Result? { read("result.json", Result.self) }
    static func readConfig() -> Config { read("config.json", Config.self) ?? Config() }

    static func writeState(_ s: State) { write("state.json", s) }
    static func writeResult(_ r: Result) { write("result.json", r) }
    static func writeConfig(_ c: Config) { write("config.json", c) }

    static func clearResult() {
        if let url = container?.appendingPathComponent("result.json") { try? FileManager.default.removeItem(at: url) }
    }
}
