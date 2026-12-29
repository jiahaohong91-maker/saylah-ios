import Foundation

/// Who tidies the words once they have been heard: Gemini, over the network, or the
/// language model built into the iPhone (iOS 26 and later, with Apple Intelligence).
public enum TidyBy: String, Codable, CaseIterable, Sendable {
    case gemini, geminiThenPhone, phoneThenGemini, phone

    public var label: String {
        switch self {
        case .gemini: return "Gemini only"
        case .geminiThenPhone: return "Gemini, then this iPhone"
        case .phoneThenGemini: return "This iPhone, then Gemini"
        case .phone: return "This iPhone only"
        }
    }

    public var usesPhone: Bool { self != .gemini }
}

public enum TidyLevel: String, Codable, CaseIterable, Sendable {
    case verbatim, clean, condense

    public var label: String {
        switch self {
        case .verbatim: return "Exact words"
        case .clean: return "Clean up"
        case .condense: return "Clean up + shorten rambling"
        }
    }
}

public enum WritingStyle: String, Codable, CaseIterable, Sendable {
    case casual, work, neutral

    public var label: String {
        switch self {
        case .casual: return "Casual chat"
        case .work: return "Work"
        case .neutral: return "Leave as spoken"
        }
    }

    public var short: String {
        switch self {
        case .casual: return "Chat"
        case .work: return "Work"
        case .neutral: return "As said"
        }
    }
}

/// What happens to Singlish in the text that is typed. The speech is always
/// understood as Singlish; this is only about how it is written down.
public enum SinglishWriting: String, Codable, CaseIterable, Sendable {
    /// Written as spoken.
    case keep
    /// Turned into plain English in Work style only.
    case workOnly
    /// Turned into plain English in every style.
    case plain

    public var label: String {
        switch self {
        case .keep: return "Keep it as spoken"
        case .workOnly: return "Plain English in Work style"
        case .plain: return "Plain English everywhere"
        }
    }
}

public enum ChineseScript: String, Codable, CaseIterable, Sendable {
    case simplified, traditional, pinyin

    public var label: String {
        switch self {
        case .simplified: return "Simplified characters (简体)"
        case .traditional: return "Traditional characters (繁體)"
        case .pinyin: return "Pinyin, e.g. baobei"
        }
    }
}

public struct Correction: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var heard: String
    public var meant: String
    public var note: String
    public var always: Bool

    public init(id: String = UUID().uuidString, heard: String = "", meant: String, note: String = "", always: Bool = false) {
        self.id = id
        self.heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        self.meant = meant.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        self.always = always
    }
}

public struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var ts: Date
    public var style: WritingStyle
    public var level: TidyLevel
    public var transcript: String
    public var finalText: String
    public var durationSec: Double
    public var model: String
    public var samplesUsed: Int
    public var truncated: Bool
    public var source: String

    public init(id: String = UUID().uuidString, ts: Date = Date(), style: WritingStyle, level: TidyLevel, transcript: String, finalText: String,
                durationSec: Double = 0, model: String = "", samplesUsed: Int = 0, truncated: Bool = false, source: String = "app") {
        self.id = id
        self.ts = ts
        self.style = style
        self.level = level
        self.transcript = transcript
        self.finalText = finalText
        self.durationSec = durationSec
        self.model = model
        self.samplesUsed = samplesUsed
        self.truncated = truncated
        self.source = source
    }
}

public struct VoiceSample: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var durationSec: Double
    public var createdAt: Date
    public var use: Bool
    public var baselineErr: Double?
    public var tunedErr: Double?
    /// Made from a dictation the user corrected, not from a practice sentence.
    public var learned: Bool?

    public init(id: String = UUID().uuidString, text: String, durationSec: Double, createdAt: Date = Date(), use: Bool = true) {
        self.id = id
        self.text = text
        self.durationSec = durationSec
        self.createdAt = createdAt
        self.use = use
    }
}

/// Everything the user can change. Every field has a default and decoding
/// tolerates missing keys, so settings saved by an older version still load.
/// When the speech model on the phone (Whisper) does the listening instead of Gemini.
public enum OnDeviceUse: String, Codable, CaseIterable, Sendable {
    /// Never.
    case off
    /// When the most accurate Gemini models have no free allowance left today, or Gemini cannot be reached.
    case fallback
    /// For every dictation.
    case always
}

public struct AppSettings: Codable, Equatable, Sendable {
    // Flash-Lite by default: on a free key Google allows it far more requests
    // a day than the larger Flash models, which matters for all-day dictation.
    public var model = "gemini-3.5-flash-lite"
    public var backupModel = "gemini-3.1-flash-lite"
    public var thinking = "low"
    public var tidy: TidyLevel = .clean
    public var condenseMinWords = 60
    public var chineseScript: ChineseScript = .simplified
    public var profile = ""
    public var defaultStyle: WritingStyle = .neutral
    /// Kept so that settings saved by an older version still load; `singlish` has replaced it.
    public var workStandardEnglish = true
    public var singlish: SinglishWriting = .plain
    public var useSamples = true
    public var sampleCount = 8
    public var maxSeconds = 240
    public var keepMicMinutes = 3
    public var copyToClipboard = true
    public var trailingSpace = true
    public var sounds = true
    public var autocorrect = true
    public var keyHaptics = true
    /// The keyboard's mic button records without opening the app, where iOS allows it.
    public var keyboardMic = true
    /// Use the most accurate model first and step down as each reaches its daily limit.
    public var smartModels = true
    /// Keep the sound of recent short dictations, so a correction can become a voice sample.
    public var learnFromFixes = true
    /// Show the words on the keyboard while speaking (Gemini's streaming speech model).
    public var liveText = true
    /// Type the live text the moment speech ends, then swap in the tidied version. Nothing
    /// is waited for, so nothing can hold the typing up. Stored under a new name: the old
    /// one was switched off for everybody at a time when the swap was slow and unreliable.
    public var typeLiveFirst = true
    /// Also send the recording to Gemini's best model to be heard a second time. Off: the
    /// words the live text heard are tidied, which takes a second or two and uploads no sound.
    public var rehear = false
    /// Which model tidies the words, and which comes first when both may.
    public var tidyBy = TidyBy.gemini
    /// Holding the keyboard's mic key records until it is let go.
    public var holdToTalk = true
    /// When Whisper on this iPhone listens instead of Gemini. Nothing happens until its model is downloaded.
    public var onDevice: OnDeviceUse = .fallback
    public var saveToFolder = false
    public var saveOriginal = false
    public var historyDays = 90
    public var customSentences: [String] = []
    public var consentAccepted = false
    public var onboardingDone = false
    public var apiBase = ""

    public init() {}

    /// Whether Singlish is to be written as plain English in this style.
    public func writesPlainEnglish(in style: WritingStyle) -> Bool {
        switch singlish {
        case .keep: return false
        case .workOnly: return style == .work
        case .plain: return true
        }
    }

    private enum CodingKeys: String, CodingKey {
        case model, backupModel, thinking, tidy, condenseMinWords, chineseScript, profile, defaultStyle, workStandardEnglish
        case singlish
        case useSamples, sampleCount, maxSeconds, keepMicMinutes, copyToClipboard, trailingSpace, sounds
        case saveToFolder, saveOriginal, historyDays, customSentences, consentAccepted, onboardingDone, apiBase
        case autocorrect, keyHaptics, keyboardMic, smartModels, learnFromFixes, liveText, holdToTalk, onDevice
        case typeLiveFirst = "typeAtOnce"
        case rehear, tidyBy
    }

    public init(from decoder: Decoder) throws {
        let d = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? d.model
        backupModel = (try? c.decodeIfPresent(String.self, forKey: .backupModel)) ?? d.backupModel
        thinking = (try? c.decodeIfPresent(String.self, forKey: .thinking)) ?? d.thinking
        tidy = (try? c.decodeIfPresent(TidyLevel.self, forKey: .tidy)) ?? d.tidy
        condenseMinWords = (try? c.decodeIfPresent(Int.self, forKey: .condenseMinWords)) ?? d.condenseMinWords
        chineseScript = (try? c.decodeIfPresent(ChineseScript.self, forKey: .chineseScript)) ?? d.chineseScript
        profile = (try? c.decodeIfPresent(String.self, forKey: .profile)) ?? d.profile
        defaultStyle = (try? c.decodeIfPresent(WritingStyle.self, forKey: .defaultStyle)) ?? d.defaultStyle
        workStandardEnglish = (try? c.decodeIfPresent(Bool.self, forKey: .workStandardEnglish)) ?? d.workStandardEnglish
        singlish = (try? c.decodeIfPresent(SinglishWriting.self, forKey: .singlish)) ?? d.singlish
        useSamples = (try? c.decodeIfPresent(Bool.self, forKey: .useSamples)) ?? d.useSamples
        sampleCount = (try? c.decodeIfPresent(Int.self, forKey: .sampleCount)) ?? d.sampleCount
        maxSeconds = (try? c.decodeIfPresent(Int.self, forKey: .maxSeconds)) ?? d.maxSeconds
        keepMicMinutes = (try? c.decodeIfPresent(Int.self, forKey: .keepMicMinutes)) ?? d.keepMicMinutes
        copyToClipboard = (try? c.decodeIfPresent(Bool.self, forKey: .copyToClipboard)) ?? d.copyToClipboard
        trailingSpace = (try? c.decodeIfPresent(Bool.self, forKey: .trailingSpace)) ?? d.trailingSpace
        sounds = (try? c.decodeIfPresent(Bool.self, forKey: .sounds)) ?? d.sounds
        autocorrect = (try? c.decodeIfPresent(Bool.self, forKey: .autocorrect)) ?? d.autocorrect
        keyHaptics = (try? c.decodeIfPresent(Bool.self, forKey: .keyHaptics)) ?? d.keyHaptics
        keyboardMic = (try? c.decodeIfPresent(Bool.self, forKey: .keyboardMic)) ?? d.keyboardMic
        smartModels = (try? c.decodeIfPresent(Bool.self, forKey: .smartModels)) ?? d.smartModels
        learnFromFixes = (try? c.decodeIfPresent(Bool.self, forKey: .learnFromFixes)) ?? d.learnFromFixes
        liveText = (try? c.decodeIfPresent(Bool.self, forKey: .liveText)) ?? d.liveText
        typeLiveFirst = (try? c.decodeIfPresent(Bool.self, forKey: .typeLiveFirst)) ?? d.typeLiveFirst
        rehear = (try? c.decodeIfPresent(Bool.self, forKey: .rehear)) ?? d.rehear
        tidyBy = (try? c.decodeIfPresent(TidyBy.self, forKey: .tidyBy)) ?? d.tidyBy
        holdToTalk = (try? c.decodeIfPresent(Bool.self, forKey: .holdToTalk)) ?? d.holdToTalk
        onDevice = (try? c.decodeIfPresent(OnDeviceUse.self, forKey: .onDevice)) ?? d.onDevice
        saveToFolder = (try? c.decodeIfPresent(Bool.self, forKey: .saveToFolder)) ?? d.saveToFolder
        saveOriginal = (try? c.decodeIfPresent(Bool.self, forKey: .saveOriginal)) ?? d.saveOriginal
        historyDays = (try? c.decodeIfPresent(Int.self, forKey: .historyDays)) ?? d.historyDays
        customSentences = (try? c.decodeIfPresent([String].self, forKey: .customSentences)) ?? d.customSentences
        consentAccepted = (try? c.decodeIfPresent(Bool.self, forKey: .consentAccepted)) ?? d.consentAccepted
        onboardingDone = (try? c.decodeIfPresent(Bool.self, forKey: .onboardingDone)) ?? d.onboardingDone
        apiBase = (try? c.decodeIfPresent(String.self, forKey: .apiBase)) ?? d.apiBase
    }
}

public struct CheckRow: Codable, Identifiable, Equatable, Sendable {
    public struct Arm: Codable, Equatable, Sendable {
        public var text: String
        public var errors: Int
        public var tokens: Int
        public var fixes: [Fix]

        public init(text: String, errors: Int, tokens: Int, fixes: [Fix]) {
            self.text = text
            self.errors = errors
            self.tokens = tokens
            self.fixes = fixes
        }
    }

    public struct Fix: Codable, Equatable, Hashable, Sendable {
        public var heard: String
        public var meant: String

        public init(heard: String, meant: String) {
            self.heard = heard
            self.meant = meant
        }
    }

    public var id: String
    public var text: String
    public var base: Arm?
    public var tuned: Arm?

    public init(id: String, text: String, base: Arm? = nil, tuned: Arm? = nil) {
        self.id = id
        self.text = text
        self.base = base
        self.tuned = tuned
    }
}

public struct CheckSummary: Codable, Equatable, Sendable {
    public var at: Date
    public var model: String
    public var sentences: Int
    public var baseRate: Double
    public var tunedRate: Double
    public var stopped: String
    public var rows: [CheckRow]

    public init(at: Date = Date(), model: String, rows: [CheckRow], stopped: String = "") {
        self.at = at
        self.model = model
        self.rows = rows
        self.stopped = stopped
        let full = rows.filter { $0.base != nil && $0.tuned != nil }
        self.sentences = full.count
        let tokens = full.reduce(0) { $0 + ($1.base?.tokens ?? 0) }
        let baseErrors = full.reduce(0) { $0 + ($1.base?.errors ?? 0) }
        let tunedErrors = full.reduce(0) { $0 + ($1.tuned?.errors ?? 0) }
        self.baseRate = tokens > 0 ? Double(baseErrors) / Double(tokens) : 0
        self.tunedRate = tokens > 0 ? Double(tunedErrors) / Double(tokens) : 0
    }
}
