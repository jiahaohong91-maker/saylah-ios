import UIKit
import SayLahCore

/// A whole dictation done by the keyboard itself: record, send to Gemini,
/// hand back the text. Used when "Record inside the keyboard" is on, so the
/// mic button works without opening the SayLah app.
@MainActor
final class LocalDictation {
    enum Phase: Equatable {
        case idle, starting, listening, writing
    }

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onChange?() } }
    }

    /// Called whenever the phase changes.
    var onChange: (() -> Void)?
    /// The finished text, ready to type.
    var onText: ((String) -> Void)?
    /// Something went wrong. `micUnavailable` means recording inside the
    /// keyboard did not work at all, so the app should record instead.
    var onProblem: ((_ message: String, _ micUnavailable: Bool) -> Void)?

    /// The automated tests replace this with a canned reply.
    var client: GeminiClient?

    /// When listening began, for the timer on the keyboard.
    private(set) var startedAt = Date()
    /// How loud the microphone is right now, 0...1, for the meter on the keyboard.
    private(set) var level: Float = 0
    /// Called a few times a second while listening, as the loudness changes.
    var onLevel: (() -> Void)?
    private var lastLevelAt = Date.distantPast

    /// A keyboard has far less memory than an app, so its recordings are shorter.
    static let longestSeconds = 120.0

    private let source: KeyboardAudioSource
    private var pcm = Data()
    private var style = "neutral"
    private var job = 0
    private var startTimer: Timer?

    init(source: KeyboardAudioSource) {
        self.source = source
        source.onReady = { [weak self] in self?.sourceReady() }
        source.onStarted = { [weak self] in self?.sourceStarted() }
        source.onAudio = { [weak self] data, rms in self?.sourceAudio(data, rms: rms) }
        source.onEnded = { [weak self] reason in self?.sourceEnded(reason) }
    }

    var isBusy: Bool { phase != .idle }

    private var seconds: Double { Double(pcm.count) / (WebAudioCapture.sampleRate * 2) }

    func start(style: String) {
        guard phase == .idle else { return }
        self.style = style
        pcm = Data()
        job += 1
        phase = .starting
        if source.isReady { source.start() }
        // If the recorder never starts, give up and let the app record instead.
        let current = job
        startTimer?.invalidate()
        startTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.job == current, self.phase == .starting else { return }
                self.giveUp("The microphone did not start here.", micUnavailable: true)
            }
        }
    }

    /// Ends the recording and writes it up.
    func stop() {
        switch phase {
        case .starting:
            cancel()
        case .listening:
            source.stop()
            startTimer?.invalidate()
            if seconds < 0.4 {
                giveUp("That was too short. Tap the mic, speak, then tap again.", micUnavailable: false)
                return
            }
            phase = .writing
            let current = job
            let audio = pcm
            pcm = Data()
            Task { await self.transcribe(audio, job: current) }
        case .idle, .writing:
            break
        }
    }

    /// Drops the recording without sending anything.
    func cancel() {
        guard phase == .starting || phase == .listening else { return }
        job += 1
        startTimer?.invalidate()
        pcm = Data()
        phase = .idle
        source.stop()
    }

    private func giveUp(_ message: String, micUnavailable: Bool) {
        job += 1
        startTimer?.invalidate()
        pcm = Data()
        phase = .idle
        source.stop()
        onProblem?(message, micUnavailable)
    }

    // MARK: what the recorder reports

    private func sourceReady() {
        if phase == .starting && !source.isCapturing { source.start() }
    }

    private func sourceStarted() {
        guard phase == .starting else { return }
        startTimer?.invalidate()
        startedAt = Date()
        level = 0
        phase = .listening
    }

    private func sourceAudio(_ data: Data, rms: Float) {
        if phase == .starting { sourceStarted() }
        guard phase == .listening else { return }
        pcm.append(data)
        // Speech is quiet as a raw number, so stretch it to fill the meter.
        let shown = min(1, max(0, rms).squareRoot() * 1.8)
        level = max(shown, level * 0.6)
        if Date().timeIntervalSince(lastLevelAt) > 0.1 {
            lastLevelAt = Date()
            onLevel?()
        }
        if seconds >= LocalDictation.longestSeconds { stop() }
    }

    private func sourceEnded(_ reason: String) {
        // "stopped" is our own doing; anything else is the recorder giving up.
        if reason == "stopped" { return }
        switch phase {
        case .starting:
            let denied = reason.contains("NotAllowed") || reason.contains("denied")
            giveUp(denied ? "SayLah may not use the microphone yet. Open the SayLah app once to allow it."
                          : "The microphone did not start here.", micUnavailable: true)
        case .listening:
            giveUp("The recording was interrupted.", micUnavailable: false)
        case .idle, .writing:
            break
        }
    }

    // MARK: writing it up

    private func transcribe(_ audio: Data, job current: Int) async {
        guard let pack = Kit.read(), !pack.key.isEmpty else {
            finishWithProblem("Open the SayLah app once so the keyboard can use your Gemini key.", job: current)
            return
        }
        let s = pack.settings
        let samples = s.useSamples ? Array(Kit.readSamples().prefix(max(0, s.sampleCount))) : []
        var o = Prompt.Options()
        o.style = WritingStyle(rawValue: style) ?? s.defaultStyle
        o.level = s.tidy
        o.chineseScript = s.chineseScript
        o.profile = s.profile
        o.corrections = pack.corrections
        o.condenseMinWords = s.condenseMinWords
        o.workStandardEnglish = s.workStandardEnglish
        let system = Prompt.systemInstruction(o)
        let length = (Double(audio.count) / (WebAudioCapture.sampleRate * 2) * 10).rounded() / 10
        let wav = Wav.encode(pcm16: audio)
        let parts = Prompt.userParts(audioBase64: wav.base64EncodedString(),
                                     references: samples.map { Prompt.Reference(text: $0.text, base64: $0.base64) })
        let gemini = client ?? GeminiClient(transport: URLSessionTransport(), base: s.apiBase)
        // Smart model order: best model first, skipping any that are over today's free limit.
        let order = ModelPlan.order(s, limits: Kit.limits())
        do {
            let r = try await gemini.generate(apiKey: pack.key, models: order, system: system, parts: parts, thinking: s.thinking)
            Kit.noteDailyLimits(r.dailyLimited)
            let transcript = TextRules.applyAlways(r.transcript, corrections: pack.corrections)
            let finalText = TextRules.applyAlways(r.finalText, corrections: pack.corrections)
            if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finishWithProblem("No words were heard in that recording.", job: current)
                return
            }
            // Kept even if the keyboard has gone away, so the words are never lost:
            // the app adds it to History, and it is copied if that setting is on.
            // The sound of a short dictation goes along too, so correcting it in the app can teach SayLah.
            Kit.post(HistoryEntry(style: o.style, level: s.tidy, transcript: transcript, finalText: finalText, durationSec: length,
                                  model: r.model, samplesUsed: samples.count, truncated: r.truncated, source: "keyboard"),
                     wav: s.learnFromFixes && length <= 30 ? wav : nil)
            if s.copyToClipboard { UIPasteboard.general.string = finalText }
            let out = (s.trailingSpace && !finalText.hasSuffix("\n") && !finalText.hasSuffix(" ")) ? finalText + " " : finalText
            Bridge.writeLast(text: out, exact: transcript)
            guard current == job else { return }
            phase = .idle
            onText?(out)
        } catch {
            if let problem = error as? GeminiError { Kit.noteDailyLimits(problem.dailyLimited) }
            finishWithProblem(error.localizedDescription, job: current)
        }
    }

    private func finishWithProblem(_ message: String, job current: Int) {
        guard current == job else { return }
        phase = .idle
        onProblem?(message, false)
    }
}
