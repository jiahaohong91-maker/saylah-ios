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

    // Live text while speaking (see LiveCaption.swift).
    /// Makes the connection for live text; nil switches live text off. The tests supply a stand-in.
    var makeLiveSocket: (() -> LiveSocket)?
    /// The words heard so far in this dictation.
    private(set) var liveText = ""
    /// Live text is running (or was, for the dictation now being written up).
    private(set) var liveActive = false
    /// Called whenever the live text changes.
    var onLive: (() -> Void)?
    /// The live text, typed the moment speech ends while the tidied version is still being written.
    var onEarlyText: ((String) -> Void)?
    /// The tidied version of text that `onEarlyText` already typed.
    /// The words typed at the stop ended in a guess; Google has now settled them. True if they were put in.
    var onSettledText: ((_ early: String, _ settled: String) -> Bool)?
    /// Gemini could not be reached and nothing was typed: the recording and its style, to be tried again.
    var onUnsent: ((Data, String) -> Void)?
    /// `quiet`: what was typed early was already tidied, so if the better text cannot go in, nothing need be said.
    var onBetterText: ((_ early: String, _ better: String, _ quiet: Bool) -> Void)?
    /// Something worth telling the user that is not a failure.
    var onNote: ((String) -> Void)?
    /// The tidied version of text already typed is still being written.
    private(set) var tidying = false {
        didSet { if tidying != oldValue { onChange?() } }
    }
    private var caption: LiveCaption?
    /// The dictation whose live text was typed early, and that text.
    private var early: (job: Int, text: String)?
    /// The dictation whose tidied text arrived before its live text did.
    private var finishedJob = 0

    /// When listening began, for the timer on the keyboard.
    private(set) var startedAt = Date()
    /// How loud the microphone is right now, 0...1, for the meter on the keyboard.
    private(set) var level: Float = 0
    /// Called a few times a second while listening, as the loudness changes.
    var onLevel: (() -> Void)?
    private var lastLevelAt = Date.distantPast

    /// The keyboard went out of sight during this dictation. Nothing can be
    /// typed then, so the live text is not typed early: the finished text is
    /// kept and typed when the keyboard is back.
    var keyboardGone = false

    /// A recording that was paused part-way: handed back by `pause`, and either
    /// carried on by `start(style:carrying:)` or written up as it is by `writeUp`.
    struct Carried {
        var pcm: Data
        var style: String
        /// The live text as it stood at the pause, to show again at once.
        var shown = ""
        /// The same once the streaming model has settled it, a moment later.
        var settled: Task<String, Never>?

        var seconds: Double { Double(pcm.count) / (WebAudioCapture.sampleRate * 2) }
    }
    /// The live text of the part recorded before a pause.
    private var shownBefore = ""
    private var settledBefore: Task<String, Never>?
    /// The paused recording being carried on, until the microphone is running again.
    private var carriedIn: Carried?

    /// A recording that would be lost if iOS ended the keyboard now (it is being
    /// written up, or waits to be): the keyboard keeps a copy on disk. Nil when the danger has passed.
    var onAudioAtRisk: ((Data?) -> Void)?
    /// The dictation whose sound is on disk.
    private var savedJob = 0
    /// Write-ups under way in this process, whichever keyboard started them.
    private(set) static var writeUpsUnderWay = 0
    /// How long one Gemini model is given to answer before the next is tried.
    /// A long recording takes longer to write up, so it is given longer.
    static func answerSeconds(forRecording seconds: Double) -> Double { min(60, max(20, 12 + seconds / 4)) }
    static let tidyAnsweredKey = "tidyAnsweredLast"
    /// How long the best model is waited for before the quick tidy of the live text is typed.
    /// Not at all: the live text is complete the moment the speaker stops, and tidying its
    /// words takes a second or two, where hearing the recording again can take many.
    static var quickSeconds = 0.0
    /// With nothing at all from Gemini this long after the stop, the live text is typed as heard.
    static var slowSeconds = 8.0
    /// Words are tidied in about a second. If the first model has not answered by then,
    /// the next is asked as well and the quicker answer is used.
    static let hedgeSeconds = 0.7
    /// When the best model is slow, type a quick tidy of the live text rather than wait (see `transcribe`).
    var quickFirst = true
    /// What was typed early is already tidied (the quick version), not raw live text.
    private(set) var earlyIsTidy = false

    private static func joined(_ a: String, _ b: String) -> String {
        [a, b].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// A keyboard has far less memory than an app, so its recordings are shorter.
    static let longestSeconds = 120.0

    /// The dictation whose recording ended by itself, before stop was tapped.
    private var cutShort = 0
    static let cutShortNote = "The microphone was interrupted, so this is what was heard up to then."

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

    /// Starts listening. With `carrying`, it carries on a recording that `pause` set aside.
    func start(style: String, carrying: Carried? = nil) {
        guard phase == .idle else { return }
        self.style = carrying?.style ?? style
        pcm = carrying?.pcm ?? Data()
        job += 1
        tidying = false
        keyboardGone = false
        earlyIsTidy = false
        shownBefore = carrying?.shown ?? ""
        settledBefore = carrying?.settled
        carriedIn = carrying
        startLiveText()
        if liveActive, !shownBefore.isEmpty {
            liveText = shownBefore
            onLive?()
        }
        phase = .starting
        if source.isReady { source.start() }
        // If the recorder never starts, give up and let the app record instead.
        let current = job
        startTimer?.invalidate()
        startTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.job == current, self.phase == .starting else { return }
                self.startFailed("The microphone did not start here.")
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
            writeUpWhatWasHeard()
        case .idle, .writing:
            break
        }
    }

    /// The microphone would not start. A recording that was being carried on
    /// is not lost with it: the part already made is written up.
    private func startFailed(_ message: String) {
        guard let carried = carriedIn else {
            giveUp(message, micUnavailable: true)
            return
        }
        carriedIn = nil
        startTimer?.invalidate()
        source.stop()
        endLiveText()
        pcm = Data()
        phase = .idle
        writeUp(carried, typedLater: false)
        cutShort = job
    }

    private func risk(_ audio: Data, job current: Int) {
        savedJob = current
        onAudioAtRisk?(audio)
    }

    /// Stops waiting for a write-up that is taking too long. If it does
    /// finish, the text is kept under Last and in History, but not typed.
    func stopWaiting() {
        guard phase == .writing else { return }
        job += 1
        endLiveText()
        phase = .idle
    }

    private func writeUpWhatWasHeard() {
        phase = .writing
        let current = job
        let audio = pcm
        pcm = Data()
        risk(audio, job: current)
        let live = caption
        caption = nil
        let before = settledBefore
        Task { await self.transcribe(audio, live: live, before: before, job: current) }
    }

    /// Stops listening but keeps the recording, to be carried on or written up
    /// later. Nil when there is nothing worth keeping yet.
    func pause() -> Carried? {
        if phase == .starting, let carried = carriedIn {
            // Paused again before the microphone was back: what was carried is handed back untouched.
            job += 1
            startTimer?.invalidate()
            source.stop()
            pcm = Data()
            endLiveText()
            shownBefore = ""
            settledBefore = nil
            carriedIn = nil
            phase = .idle
            return carried
        }
        guard phase == .listening else {
            cancel()
            return nil
        }
        source.stop()
        startTimer?.invalidate()
        var kept: Carried?
        if seconds >= 0.4 {
            let shown = liveText
            var settled = settledBefore
            if let live = caption {
                // The streaming model settles its last words a moment after the sound ends.
                let before = settledBefore
                let fallback = shown
                settled = Task { @MainActor in
                    let earlier = await before?.value ?? ""
                    let last = await live.finish(wait: 1.5)
                    let all = LocalDictation.joined(earlier, last)
                    return all.isEmpty ? fallback : all
                }
                caption = nil
            }
            kept = Carried(pcm: pcm, style: style, shown: shown, settled: settled)
        }
        job += 1
        pcm = Data()
        endLiveText()
        shownBefore = ""
        settledBefore = nil
        phase = .idle
        return kept
    }

    /// Writes up a paused recording as it is, with no more listening.
    /// `typedLater`: the text is not typed early, because the keyboard decides where it goes.
    func writeUp(_ carried: Carried, typedLater: Bool) {
        guard phase == .idle else { return }
        style = carried.style
        job += 1
        tidying = false
        keyboardGone = typedLater
        shownBefore = ""
        settledBefore = nil
        phase = .writing
        let current = job
        risk(carried.pcm, job: current)
        Task { await self.transcribe(carried.pcm, live: nil, before: carried.settled, job: current) }
    }

    /// Drops the recording without sending anything.
    func cancel() {
        guard phase == .starting || phase == .listening else { return }
        job += 1
        startTimer?.invalidate()
        pcm = Data()
        endLiveText()
        shownBefore = ""
        settledBefore = nil
        carriedIn = nil
        phase = .idle
        source.stop()
        // Cancelled means thrown away, the copy on disk included.
        onAudioAtRisk?(nil)
    }

    // MARK: live text

    private func startLiveText() {
        endLiveText()
        guard let make = makeLiveSocket, let pack = Kit.read(), !pack.key.isEmpty, pack.settings.liveText,
              let url = LiveText.address(base: pack.settings.apiBase, key: pack.key) else { return }
        let made = LiveCaption(socket: make())
        made.onText = { [weak self, weak made] text in
            guard let self = self, let made = made, self.caption === made else { return }
            self.liveText = LocalDictation.joined(self.shownBefore, text)
            self.onLive?()
        }
        made.onFailed = { [weak self, weak made] in
            guard let self = self, let made = made, self.caption === made else { return }
            // Carry on without it: the recording itself is unaffected.
            self.caption = nil
            self.liveActive = false
            self.liveText = ""
            self.shownBefore = ""
            self.onLive?()
        }
        caption = made
        liveActive = true
        made.start(url: url, vocabulary: LiveText.vocabulary(corrections: pack.corrections + Kit.learned()))
    }

    private func endLiveText() {
        caption?.cancel()
        caption = nil
        liveActive = false
        liveText = ""
    }

    private func giveUp(_ message: String, micUnavailable: Bool) {
        job += 1
        startTimer?.invalidate()
        pcm = Data()
        endLiveText()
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
        // The microphone is running again: the carried part is now part of this recording.
        carriedIn = nil
        // A recording that is carried on keeps counting from where it paused.
        startedAt = Date().addingTimeInterval(-seconds)
        level = 0
        phase = .listening
    }

    private func sourceAudio(_ data: Data, rms: Float) {
        if phase == .starting { sourceStarted() }
        guard phase == .listening else { return }
        pcm.append(data)
        caption?.feed(data)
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
            startFailed(denied ? "SayLah may not use the microphone yet. Open the SayLah app once to allow it."
                               : "The microphone did not start here.")
        case .listening:
            startTimer?.invalidate()
            if seconds < 0.4 {
                giveUp("The recording was interrupted.", micUnavailable: false)
                return
            }
            // Another app took the microphone, or the recorder stopped by itself.
            // What was said up to then is still written up, not thrown away.
            cutShort = job
            writeUpWhatWasHeard()
        case .idle, .writing:
            break
        }
    }

    // MARK: writing it up

    /// `before`: the settled live text of the part recorded before a pause, if there was one.
    private func transcribe(_ audio: Data, live: LiveCaption?, before: Task<String, Never>?, job current: Int) async {
        LocalDictation.writeUpsUnderWay += 1
        defer {
            LocalDictation.writeUpsUnderWay -= 1
            // Written up, or beyond help: the copy on disk has done its job.
            if savedJob == current { onAudioAtRisk?(nil) }
        }
        guard let pack = Kit.read(), !pack.key.isEmpty else {
            live?.cancel()
            finishWithProblem("Open the SayLah app once so the keyboard can use your Gemini key.", job: current)
            return
        }
        let s = pack.settings
        // My words from the app, and what the keyboard has learned since the app was last open.
        let corrections = pack.corrections + Kit.learned()
        func spaced(_ text: String) -> String {
            (s.trailingSpace && !text.hasSuffix("\n") && !text.hasSuffix(" ")) ? text + " " : text
        }
        let limits = Kit.limits()
        let began = Date()
        func typeEarly(_ text: String, tidy: Bool, outcome: String?) {
            guard job == current, finishedJob != current, phase == .writing, !keyboardGone, early?.job != current else { return }
            early = (current, text)
            earlyIsTidy = tidy
            tidying = true
            liveActive = false
            phase = .idle
            if let outcome = outcome { Bridge.noteOutcome(outcome) }
            onEarlyText?(text)
        }
        func wait(until seconds: Double) async {
            let left = seconds - Date().timeIntervalSince(began)
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
        }

        // Typing waits for nothing. The words are on show already when the speaker stops, so with
        // "type at once" on they go in at that instant, before any request is made: no model, slow
        // or silent, and no loss of signal can hold them up. What follows only improves them.
        let shownAtStop = live == nil ? "" : TextRules.applyAlways(liveText, corrections: corrections).trimmingCharacters(in: .whitespacesAndNewlines)
        if s.typeLiveFirst, !shownAtStop.isEmpty {
            typeEarly(spaced(shownAtStop), tidy: false, outcome: nil)
        }

        // The recording is heard again only when asked for: otherwise the write-up is a tidy of
        // the live text's words, and the recording goes only if there turn out to be none.
        let wordsFirst = live != nil && !s.rehear
        // Voice samples travel with a recording. They are a large file to read: it is left
        // alone when the words are already in hand.
        let samples = s.useSamples && !(wordsFirst && !shownAtStop.isEmpty) ? Array(Kit.readSamples().prefix(max(0, s.sampleCount))) : []
        var o = Prompt.Options()
        o.style = WritingStyle(rawValue: style) ?? s.defaultStyle
        o.level = s.tidy
        o.chineseScript = s.chineseScript
        o.profile = s.profile
        o.corrections = corrections
        o.condenseMinWords = s.condenseMinWords
        o.plainEnglish = s.writesPlainEnglish(in: o.style)
        let system = Prompt.systemInstruction(o)
        let length = (Double(audio.count) / (WebAudioCapture.sampleRate * 2) * 10).rounded() / 10
        let wav = Wav.encode(pcm16: audio)
        let parts = Prompt.userParts(audioBase64: wav.base64EncodedString(),
                                     references: samples.map { Prompt.Reference(text: $0.text, base64: $0.base64) })
        ShapeMemory.shared.attach(UserDefaults.standard, key: "requestShapes")
        let gemini = client ?? GeminiClient(transport: URLSessionTransport(), base: s.apiBase, memory: .shared)

        /// Kept even if the keyboard has gone away, so the words are never lost:
        /// the app adds it to History, and it is copied if that setting is on.
        /// The sound of a short dictation goes along too, so correcting it in the app can teach SayLah.
        func keep(transcript: String, finalText: String, model: String, truncated: Bool) -> String {
            Kit.post(HistoryEntry(style: o.style, level: s.tidy, transcript: transcript, finalText: finalText, durationSec: length,
                                  model: model, samplesUsed: samples.count, truncated: truncated, source: "keyboard"),
                     wav: s.learnFromFixes && length <= 30 ? wav : nil)
            if s.copyToClipboard { UIPasteboard.general.string = finalText }
            let out = spaced(finalText)
            Bridge.writeLast(text: out, exact: transcript)
            return out
        }

        // Google settles the last words a fraction of a second after speech ends.
        let heardTask = Task { @MainActor [weak self] () -> String in
            if live == nil && before == nil { return "" }
            let earlier = await before?.value ?? ""
            var words = ""
            if let live = live {
                _ = await live.finish(wait: 1.0)
                // Usually all of it is settled by now. When Google is slow, its guess for the last
                // words, which is what the speaker was shown, stands in for them rather than nothing.
                words = live.failed ? "" : live.text
            }
            let heard = TextRules.applyAlways(LocalDictation.joined(earlier, words), corrections: corrections)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self = self, self.job == current else { return heard }
            if live != nil {
                self.liveText = heard
                self.onLive?()
            }
            if live != nil, s.typeLiveFirst, !heard.isEmpty {
                let out = spaced(heard)
                if let typed = self.early, typed.job == current, !self.earlyIsTidy {
                    // What went in at the stop ended in Google's guess: this is what it settled on.
                    if typed.text != out, self.onSettledText?(typed.text, out) == true { self.early = (current, out) }
                } else {
                    // Nothing was on show yet at the stop.
                    typeEarly(out, tidy: false, outcome: nil)
                }
            }
            return heard
        }

        // With "type at once" off, the text is typed once, tidied. Even then nobody waits on a
        // slow model: if the recording is being heard again and that has not answered a few
        // seconds after the stop, a quick tidy of the live text is typed and the better text takes
        // its place when it comes; and when Gemini does not answer at all, the live text goes in
        // as heard rather than leave the keyboard on "Writing…".
        if quickFirst, live != nil, !s.typeLiveFirst {
            let quickAfter = LocalDictation.quickSeconds, rawAfter = LocalDictation.slowSeconds
            // The write-up below is itself a tidy of the live text when the best models are used up,
            // or when Whisper is to hear everything and cannot run here: no second one is needed.
            let wordsOnly = wordsFirst || ModelPlan.bestModelsOut(s, limits: limits)
                || (s.onDevice == .always && OnDevice.isDownloaded && !OnDevice.usableInKeyboard)
            Task { @MainActor [weak self] in
                let heard = await heardTask.value
                guard !heard.isEmpty, let self = self, self.job == current else { return }
                Task { @MainActor [weak self] in
                    await wait(until: rawAfter)
                    guard self != nil else { return }
                    typeEarly(spaced(heard), tidy: false, outcome: "Gemini had not answered after \(Int(rawAfter)) s: the live text was typed first.")
                }
                // A best model that answers within a second needs no second request at all.
                await wait(until: quickAfter * 0.3)
                guard !wordsOnly, self.job == current, self.finishedJob != current, self.phase == .writing else { return }
                guard let quick = try? await gemini.hedged(apiKey: pack.key, models: ModelPlan.tidyOrder(s, limits: limits), system: system,
                                                           parts: Prompt.userParts(heardText: heard), thinking: s.thinking,
                                                           hedgeAfter: LocalDictation.hedgeSeconds, timeout: 8, within: 8) else { return }
                let tidy = TextRules.applyAlways(quick.finalText, corrections: corrections).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tidy.isEmpty else { return }
                await wait(until: quickAfter)
                typeEarly(spaced(tidy), tidy: true, outcome: "The best model had not answered after \(Int(Date().timeIntervalSince(began))) s: a quick tidy (\(quick.model)) was typed first.")
            }
        }

        // The model on this iPhone tidies, first or second, when the settings say so.
        var localTidy: (@Sendable (String) async throws -> String)?
        if s.tidyBy.usesPhone {
            let options = o
            localTidy = { words in
                // "Exact words" asks for no tidying: there is nothing for a model to do.
                if options.level == .verbatim { return words }
                // It writes more slowly than a server does, so a long message is given longer.
                return try await LocalTidy.tidy(words, options: options, seconds: max(6, Double(words.count) / 50))
            }
        }
        // Of Gemini's models for tidying, the one that answered last time is asked first: on
        // the free tier one of them can sit on every request for an evening.
        var tidyModels = ModelPlan.tidyOrder(s, limits: limits)
        if let last = UserDefaults.standard.string(forKey: LocalDictation.tidyAnsweredKey),
           let i = tidyModels.firstIndex(of: last), i > 0 {
            tidyModels.insert(tidyModels.remove(at: i), at: 0)
        }
        let tidyOrder = tidyModels

        // Whisper on this iPhone, where the keyboard can run it and the settings allow it.
        var whisper: (@Sendable () async throws -> String)?
        if s.onDevice != .off, OnDevice.usableInKeyboard {
            whisper = { try await OnDevice.hearInKeyboard(pcm16: audio) }
        }
        let answer = LocalDictation.answerSeconds(forRecording: Double(audio.count) / (WebAudioCapture.sampleRate * 2))
        do {
            // Who listens (Gemini, Whisper here, or the live text) is decided in WriteUp.
            let r = try await WriteUp.run(client: gemini, apiKey: pack.key, settings: s, limits: limits, system: system, audioParts: parts,
                                          onDevice: whisper, liveText: { await heardTask.value },
                                          soundStaysHere: s.onDevice == .always && OnDevice.isDownloaded,
                                          wordsFirst: wordsFirst, wordsWithin: wordsFirst ? min(30, max(10, answer / 2)) : 45,
                                          hedgeWordsAfter: LocalDictation.hedgeSeconds,
                                          localTidy: localTidy, tidyModels: tidyOrder,
                                          timeout: answer, budget: answer * 2)
            Kit.noteDailyLimits(r.dailyLimited)
            if !r.tidyModel.isEmpty { UserDefaults.standard.set(r.tidyModel, forKey: LocalDictation.tidyAnsweredKey) }
            let transcript = TextRules.applyAlways(r.transcript, corrections: corrections)
            let finalText = TextRules.applyAlways(r.finalText, corrections: corrections)
            if current == job { finishedJob = current }
            let typedEarly = early?.job == current ? early?.text : nil
            if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let typedEarly = typedEarly {
                    // Gemini heard nothing but the live text did: keep what is typed.
                    let words = typedEarly.trimmingCharacters(in: .whitespacesAndNewlines)
                    _ = keep(transcript: words, finalText: words, model: LiveText.model, truncated: false)
                    settle(job: current)
                } else {
                    finishWithProblem("No words were heard in that recording.", job: current)
                }
                return
            }
            if let typedEarly = typedEarly, earlyIsTidy, !r.tidied {
                // The better model could not be reached, and all it has to offer is the untidied
                // words. The quick version, already typed, is the better text: it stays.
                let unchanged = current == job
                let words = typedEarly.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = keep(transcript: transcript, finalText: words, model: r.model, truncated: false)
                Bridge.noteOutcome("Kept the quick tidy: the better text could not be made. " + r.problem)
                settle(job: current)
                if unchanged, cutShort == current { onNote?(LocalDictation.cutShortNote) }
                return
            }
            let out = keep(transcript: transcript, finalText: finalText, model: r.model, truncated: r.truncated)
            // The words are as heard when the tidy-up could not be done: say so, and why.
            var note = cutShort == current ? LocalDictation.cutShortNote : ""
            if !r.tidied {
                switch r.listener {
                case .liveText: note = (typedEarly != nil ? "Kept the live text. " : "Typed the live text. ") + r.problem
                case .onDevice: note = "Typed as heard on this iPhone, not tidied. " + r.problem
                case .gemini: break
                }
            }
            let took = "\(Int(Date().timeIntervalSince(began).rounded())) s"
            let via = (r.fallbackFrom.isEmpty ? "" : ", after no answer from " + r.fallbackFrom.joined(separator: ", "))
                + (r.passedOver.isEmpty ? "" : ". The first choice did not do it: " + r.passedOver)
            if let typedEarly = typedEarly {
                let unchanged = current == job
                let quiet = earlyIsTidy
                settle(job: current)
                if unchanged, out != typedEarly {
                    Bridge.noteOutcome((quiet ? "The better text" : "The tidied text") + " came \(took) after the stop. \(r.model)\(via)")
                    onBetterText?(typedEarly, out, quiet)
                } else if unchanged, note.isEmpty {
                    Bridge.noteOutcome("The text typed first and the better text came out the same. \(took)")
                }
                if unchanged, !note.isEmpty {
                    Bridge.noteOutcome(note)
                    onNote?(note)
                }
                return
            }
            guard current == job else {
                Bridge.noteOutcome("Written up after the wait was given up: kept under Last, not typed.")
                return
            }
            endLiveText()
            phase = .idle
            // How it ended, in the keyboard's words and none of the speaker's (shown in the app's Keyboard speed screen).
            Bridge.noteOutcome(note.isEmpty ? "Tidied text typed after \(took). \(r.model)\(via)" : note)
            onText?(out)
            if !note.isEmpty { onNote?(note) }
        } catch {
            if let problem = error as? GeminiError { Kit.noteDailyLimits(problem.dailyLimited) }
            if early?.job == current {
                // The live text is already typed; nothing better could be made. It is kept as it is.
                let stillHere = current == job
                let words = (early?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { _ = keep(transcript: words, finalText: words, model: LiveText.model, truncated: false) }
                let quick = earlyIsTidy
                settle(job: current)
                // A quick tidy is proper text already: nothing for the person to do or know.
                if quick {
                    Bridge.noteOutcome("Kept the quick tidy: the better text could not be made. \(error.localizedDescription)")
                } else if stillHere {
                    Bridge.noteOutcome("Kept the live text, untidied. \(error.localizedDescription)")
                    onNote?("Kept the live text. \(error.localizedDescription)")
                }
                return
            }
            // Gemini was out of reach, not the recording at fault: it is kept, to be sent again with one tap.
            if let problem = error as? GeminiError, [.network, .timeout, .busy, .quota].contains(problem.kind),
               current == job, !keyboardGone, let onUnsent = onUnsent {
                onUnsent(audio, o.style.rawValue)
                finishWithProblem(error.localizedDescription + " Your recording is kept: tap Retry when you have signal.", job: current)
                return
            }
            finishWithProblem(error.localizedDescription, job: current)
        }
    }

    /// The write-up of a dictation whose live text was typed early is over.
    private func settle(job current: Int) {
        if early?.job == current { early = nil }
        guard current == job else { return }
        tidying = false
        if phase == .idle { endLiveText() }
    }

    private func finishWithProblem(_ message: String, job current: Int) {
        guard current == job else { return }
        endLiveText()
        phase = .idle
        Bridge.noteOutcome("Nothing typed: " + message)
        onProblem?(message, false)
    }
}
