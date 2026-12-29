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

    /// Found once and kept: asking iOS where the shared folder is, and making
    /// sure it exists, is slow enough to matter when done several times a second.
    private static var foundContainer: URL?

    static var container: URL? {
        if let o = overrideDirectory { return o }
        if let known = foundContainer { return known }
        let id = groupID
        if id.isEmpty { return nil }
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) else { return nil }
        let dir = base.appendingPathComponent("bridge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        foundContainer = dir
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
        /// A word corrected in the text field after a dictation is remembered.
        var learnFixes: Bool = true
        /// Whisper is set to hear every dictation: a recording must never be sent to Gemini.
        var soundStaysHere: Bool = false
        /// When "Delete all my data" was last used, so the keyboard empties its own lists too.
        var wipedAt: Double = 0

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
            learnFixes = (try? c.decodeIfPresent(Bool.self, forKey: .learnFixes)) ?? true
            soundStaysHere = (try? c.decodeIfPresent(Bool.self, forKey: .soundStaysHere)) ?? false
            wipedAt = (try? c.decodeIfPresent(Double.self, forKey: .wipedAt)) ?? 0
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

    /// How quickly the keyboard's keys respond, measured on the phone itself
    /// and shown in the app under Settings > Keyboard speed. Counts and
    /// times only: never what was typed.
    struct Typing: Codable, Equatable {
        /// Letters and symbols typed since `since`.
        var keys = 0
        /// Key presses that were timed from the finger touching the glass.
        var timed = 0
        /// Taps that landed in a gap between keys and typed the nearest key.
        var betweenKeys = 0
        /// Fingers that slid from one letter to another before lifting.
        var slid = 0
        /// Touches iOS took away from the keyboard, and how many of them were typed all the same.
        var takenAway = 0
        var rescued = 0
        /// Letters typed because the next key was touched before the finger lifted (two thumbs overlapping).
        var rolledOver = 0
        /// Milliseconds from the finger touching the glass to the keyboard being told.
        var reachTotal = 0.0
        var reachWorst = 0.0
        /// How many took longer than `slowReach`.
        var reachSlow = 0
        /// Milliseconds the keyboard took to hand a letter to the app.
        var typeTotal = 0.0
        var typeWorst = 0.0
        /// How many took longer than `slowType`.
        var typeSlow = 0
        /// Seconds since 1970.
        var since = 0.0
        var build = ""

        static let slowReach = 50.0
        static let slowType = 30.0

        var reachAverage: Double { timed > 0 ? reachTotal / Double(timed) : 0 }
        var typeAverage: Double { keys > 0 ? typeTotal / Double(keys) : 0 }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            keys = (try? c.decodeIfPresent(Int.self, forKey: .keys)) ?? 0
            timed = (try? c.decodeIfPresent(Int.self, forKey: .timed)) ?? 0
            betweenKeys = (try? c.decodeIfPresent(Int.self, forKey: .betweenKeys)) ?? 0
            slid = (try? c.decodeIfPresent(Int.self, forKey: .slid)) ?? 0
            takenAway = (try? c.decodeIfPresent(Int.self, forKey: .takenAway)) ?? 0
            rescued = (try? c.decodeIfPresent(Int.self, forKey: .rescued)) ?? 0
            rolledOver = (try? c.decodeIfPresent(Int.self, forKey: .rolledOver)) ?? 0
            reachTotal = (try? c.decodeIfPresent(Double.self, forKey: .reachTotal)) ?? 0
            reachWorst = (try? c.decodeIfPresent(Double.self, forKey: .reachWorst)) ?? 0
            reachSlow = (try? c.decodeIfPresent(Int.self, forKey: .reachSlow)) ?? 0
            typeTotal = (try? c.decodeIfPresent(Double.self, forKey: .typeTotal)) ?? 0
            typeWorst = (try? c.decodeIfPresent(Double.self, forKey: .typeWorst)) ?? 0
            typeSlow = (try? c.decodeIfPresent(Int.self, forKey: .typeSlow)) ?? 0
            since = (try? c.decodeIfPresent(Double.self, forKey: .since)) ?? 0
            build = (try? c.decodeIfPresent(String.self, forKey: .build)) ?? ""
        }
    }

    static func readTyping() -> Typing? { read("typing.json", Typing.self) }
    static func writeTyping(_ t: Typing) { write("typing.json", t) }

    static func clearTyping() {
        if let url = container?.appendingPathComponent("typing.json") { try? FileManager.default.removeItem(at: url) }
    }

    /// How a recent dictation on the keyboard ended, in SayLah's own words and
    /// none of the speaker's: for finding out why a text came out untidied.
    struct Outcome: Codable, Equatable {
        var at: Double
        var what: String
    }

    static func readOutcomes() -> [Outcome] { read("outcomes.json", [Outcome].self) ?? [] }

    static func noteOutcome(_ what: String) {
        var all = readOutcomes()
        all.append(Outcome(at: Date().timeIntervalSince1970, what: what))
        write("outcomes.json", Array(all.suffix(12)))
    }

    static func clearOutcomes() {
        if let url = container?.appendingPathComponent("outcomes.json") { try? FileManager.default.removeItem(at: url) }
    }
}
