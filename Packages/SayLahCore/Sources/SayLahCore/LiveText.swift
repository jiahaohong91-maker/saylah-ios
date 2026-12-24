import Foundation

/// Live text while speaking: the messages exchanged with Gemini's streaming
/// speech model ("Gemini 3.5 Transcribe Live"), which hears the sound as it is
/// recorded and sends words back while the person is still talking.
///
/// Only the wording of the messages lives here, so it can be tested anywhere.
/// The connection itself is made by the keyboard.
public enum LiveText {
    public static let model = "gemini-3.5-transcribe-live"

    /// Sound is sent in pieces of about a tenth of a second (16 kHz, 16-bit, mono).
    public static let pieceBytes = 3200

    /// The address to connect to. `base` is the app's "API address" setting
    /// (empty for Google's own).
    public static func address(base: String, key: String) -> URL? {
        var name = "generativelanguage.googleapis.com"
        var port: Int?
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            // A custom server must be reached over a protected connection, like Google's.
            guard let custom = URLComponents(string: trimmed), let host = custom.host, custom.scheme == "https" else { return nil }
            name = host
            port = custom.port
        }
        var parts = URLComponents()
        parts.scheme = "wss"
        parts.host = name
        parts.port = port
        parts.path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        parts.queryItems = [URLQueryItem(name: "key", value: key)]
        return parts.url
    }

    /// The words to listen out for: the person's own words first, then the
    /// Singlish list. Google advises about a hundred at most.
    public static func vocabulary(corrections: [Correction], limit: Int = 100) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for word in corrections.map({ $0.meant }) + Singlish.terms.map({ $0.spelling }) {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.count > 60 || !seen.insert(trimmed.lowercased()).inserted { continue }
            out.append(trimmed)
            if out.count >= limit { break }
        }
        return out
    }

    private static func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    /// The first message: which model, which words to expect, and that the
    /// keyboard itself says when speech starts and ends.
    public static func setup(vocabulary: [String], model: String = LiveText.model) -> String {
        json(["setup": [
            "model": "models/" + model,
            "generationConfig": ["responseModalities": ["TEXT"]],
            "inputAudioTranscription": ["languageCodes": [String](), "customVocabulary": vocabulary, "mode": "VERBATIM"],
            "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]]
        ]])
    }

    public static let speechStarts = json(["realtimeInput": ["activityStart": [String: String]()]])
    public static let speechEnds = json(["realtimeInput": ["activityEnd": [String: String]()]])

    /// One piece of sound.
    public static func sound(_ pcm: Data) -> String {
        json(["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }

    public enum Event: Equatable, Sendable {
        /// Google is ready for sound.
        case ready
        /// A guess at the words being spoken right now. Replaces the last guess.
        case guess(String)
        /// A settled stretch of speech. Added after the earlier ones.
        case settled(String)
        /// Google has finished with the speech it was given.
        case done
        /// Google refused or ended the session.
        case problem(String)
    }

    /// What one message from Google says. Unknown messages give nothing.
    public static func read(_ message: Data) -> [Event] {
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { return [] }
        var events: [Event] = []
        if object["setupComplete"] != nil { events.append(.ready) }
        if let content = object["serverContent"] as? [String: Any] {
            if let text = (content["interimInputTranscription"] as? [String: Any])?["text"] as? String, !text.isEmpty {
                events.append(.guess(text))
            }
            if let text = (content["inputTranscription"] as? [String: Any])?["text"] as? String, !text.isEmpty {
                events.append(.settled(text))
            }
            if (content["generationComplete"] as? Bool) == true || (content["turnComplete"] as? Bool) == true {
                events.append(.done)
            }
        }
        if let error = object["error"] as? [String: Any] {
            events.append(.problem((error["message"] as? String) ?? "Google reported a problem."))
        }
        if object["goAway"] != nil { events.append(.problem("Google is ending the session.")) }
        return events
    }

    /// How loud a piece of sound is, 0...1.
    public static func loudness(_ pcm: Data) -> Double {
        let count = pcm.count / 2
        if count == 0 { return 0 }
        var total = 0.0
        pcm.withUnsafeBytes { raw in
            for i in 0..<count {
                let low = UInt16(raw[i * 2])
                let high = UInt16(raw[i * 2 + 1])
                let sample = Double(Int16(bitPattern: low | (high << 8)))
                total += sample * sample
            }
        }
        return (total / Double(count)).squareRoot() / 32768
    }

    /// Google settles the text of one stretch of speech at a time, when the
    /// keyboard says the stretch has ended. One stretch was tested up to about
    /// a minute, so a longer dictation is sent as several: after a while, the
    /// next short pause starts a new stretch, and with no pause a new one
    /// starts anyway. (The next stretch may only start once Google has
    /// answered for the last; the keyboard holds the sound back until then.)
    public struct Stretch: Equatable, Sendable {
        public static let splitAfter = 45.0
        public static let pause = 0.4
        public static let atMost = 60.0
        public static let quiet = 0.012

        private var bytes = 0
        private var quietBytes = 0

        /// How long the current stretch has run, and how long it has been quiet at the end.
        public var seconds: Double { Double(bytes) / 32_000 }
        public var quietFor: Double { Double(quietBytes) / 32_000 }

        public init() {}

        /// Call after sending each piece. True means: end this stretch and start the next.
        public mutating func splitsAfter(_ piece: Data) -> Bool {
            bytes += piece.count
            quietBytes = LiveText.loudness(piece) < Stretch.quiet ? quietBytes + piece.count : 0
            if (seconds >= Stretch.splitAfter && quietFor >= Stretch.pause) || seconds >= Stretch.atMost {
                bytes = 0
                quietBytes = 0
                return true
            }
            return false
        }
    }

    /// Builds the text to show from the events, in order.
    public struct Page: Equatable, Sendable {
        public private(set) var settled = ""
        public private(set) var guess = ""

        public init() {}

        public mutating func apply(_ event: Event) {
            switch event {
            case .guess(let text):
                // In a silent moment Google has been seen to guess the word list itself
                // ('Kor Kor', 'Jie Jie', …). Speech never comes back looking like that.
                if text.contains("', '") { return }
                guess = text
            case .settled(let text):
                settled = LiveText.join(settled, text)
                guess = ""
            case .ready, .done, .problem:
                break
            }
        }

        /// Forgets the current guess (Google ended the stretch without settling it).
        public mutating func dropGuess() { guess = "" }

        /// Everything heard so far, settled words first. For showing: the
        /// guess at the end may still change, so only `settled` is ever typed.
        public var text: String { LiveText.join(settled, guess) }
        public var isEmpty: Bool { text.isEmpty }
    }

    /// Puts two stretches of speech together with one space, except between
    /// Chinese characters, which are written without spaces.
    static func join(_ a: String, _ b: String) -> String {
        let left = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        if let last = left.unicodeScalars.last, let first = right.unicodeScalars.first, isHan(last), isHan(first) {
            return left + right
        }
        return left + " " + right
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
            || (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
    }
}
