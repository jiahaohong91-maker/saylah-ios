import AVFoundation
import Foundation
import SayLahCore
import SwiftUI
import UIKit

/// Runs one dictation at a time: microphone -> Gemini -> text, and keeps the
/// keyboard informed through the shared folder.
@MainActor
final class DictationController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case listening
        case transcribing
        case error(String)
    }

    enum Source {
        case app
        case keyboard
        /// A longer recording turned into notes and saved as a file.
        case note
    }

    /// The longest a voice note may run.
    static let noteSeconds = 300.0

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var level: Float = 0
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var micReady = false
    @Published private(set) var lastFinal = ""
    @Published private(set) var lastTranscript = ""
    @Published private(set) var lastNote = ""
    @Published private(set) var lastWasNote = false
    /// True while a keyboard-started dictation is waiting to be picked up.
    @Published private(set) var resultWaitingForKeyboard = false

    private weak var model: AppModel?
    private let recorder = AudioRecorder()
    private var observers: [DarwinObserver] = []
    private var ticker: Timer?
    private var startedAt = Date()
    private var keepMicUntil: Date?
    private var source: Source = .app
    private var style: WritingStyle = .neutral
    private var jobID = 0
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var inForeground = true
    private var trainingCapture = false

    init(model: AppModel) {
        self.model = model
        recorder.onLevel = { [weak self] l in
            guard let self = self else { return }
            if self.phase == .listening || self.trainingCapture { self.level = l }
        }
        recorder.onInterrupted = { [weak self] in
            self?.micLost("The microphone was taken by another app.")
        }
        for name in Bridge.startSignals {
            let styleName = String(name.dropFirst("start.".count))
            observers.append(DarwinObserver(name: Bridge.signal(name)) { [weak self] in
                Task { @MainActor in await self?.start(style: WritingStyle(rawValue: styleName), source: .keyboard) }
            })
        }
        observers.append(DarwinObserver(name: Bridge.signal(Bridge.stopSignal)) { [weak self] in
            Task { @MainActor in self?.stop() }
        })
        observers.append(DarwinObserver(name: Bridge.signal(Bridge.cancelSignal)) { [weak self] in
            Task { @MainActor in self?.cancel() }
        })
        NotificationCenter.default.addObserver(forName: AVAudioSessionInterruption.name, object: nil, queue: .main) { [weak self] note in
            let began = AVAudioSessionInterruption.began(note)
            Task { @MainActor in if began { self?.micLost("The microphone was interrupted, for example by a call.") } }
        }
        publishState()
    }

    var isBusy: Bool {
        phase == .listening || phase == .transcribing
    }

    // MARK: lifecycle

    func appBecameActive() {
        inForeground = true
        publishState()
    }

    func appEnteredBackground() {
        inForeground = false
        // Never hold the microphone in the background unless the user asked
        // for it (keep-ready time) or a dictation is in progress.
        if !isBusy && !trainingCapture {
            let keep = keepMicUntil.map { $0 > Date() } ?? false
            if !keep { shutdownMic() }
        }
    }

    // MARK: dictation

    func start(style requested: WritingStyle?, source: Source) async {
        guard let model = model else { return }
        if isBusy || trainingCapture { return }
        if !model.settings.consentAccepted {
            fail("Open SayLah and finish the setup first.")
            return
        }
        if !model.hasKey {
            fail("Add your Gemini API key in SayLah's Settings first.")
            return
        }
        if !recorder.running {
            // iOS only lets an app turn the microphone on while it is on screen.
            if !inForeground {
                fail("Open SayLah to start the microphone.")
                return
            }
            let granted = await AudioRecorder.requestPermission()
            if !granted {
                fail(AudioRecorder.Failure.permission.localizedDescription)
                return
            }
            do {
                try recorder.startEngine()
            } catch {
                // Just after the app is brought to the front, iOS can still
                // refuse the microphone for a moment. Try once more.
                try? await Task.sleep(nanoseconds: 500_000_000)
                do {
                    try recorder.startEngine()
                } catch {
                    fail(error.localizedDescription)
                    return
                }
            }
        }
        if isBusy || trainingCapture { return }
        micReady = true
        self.source = source
        self.style = requested ?? model.settings.defaultStyle
        jobID += 1
        recorder.beginCapture()
        startedAt = Date()
        elapsed = 0
        lastNote = ""
        phase = .listening
        resultWaitingForKeyboard = false
        if model.settings.sounds { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        startTicker()
        publishState()
    }

    func stop() {
        guard phase == .listening, let model = model else { return }
        let captured = recorder.endCapture()
        let seconds = Wav.duration(pcm16Bytes: captured.pcm.count)
        if model.settings.sounds { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        if seconds < 0.4 {
            fail("Too short. Speak, then tap stop.")
            return
        }
        if captured.peak < 0.004 {
            fail("The microphone picked up no sound.")
            return
        }
        phase = .transcribing
        level = 0
        publishState()
        beginBackgroundTask()
        let id = jobID
        let style = self.style
        let source = self.source
        Task { await self.transcribe(pcm: captured.pcm, seconds: seconds, style: style, source: source, id: id) }
    }

    func cancel() {
        guard isBusy else { return }
        jobID += 1
        if phase == .listening { _ = recorder.endCapture() }
        phase = .idle
        level = 0
        lastNote = "Cancelled"
        // Nothing is left to show on the listening screen.
        model?.showListening = false
        finishSession()
    }

    func clearError() {
        if case .error = phase {
            phase = .idle
            publishState()
        }
    }

    private func transcribe(pcm: Data, seconds: Double, style: WritingStyle, source: Source, id: Int) async {
        guard let model = model else { return }
        let s = model.settings
        // What the keyboard has learned from corrections since the app was last on screen.
        model.importLearnedWords()
        let corrections = model.store.corrections
        let isNote = source == .note
        // A note's own recording is long, so it travels with fewer voice samples.
        let refs = s.useSamples ? model.store.pickSamples(count: s.sampleCount, maxTotalSeconds: isNote ? 30 : 90) : []
        var o = Prompt.Options()
        o.note = isNote
        o.style = style
        o.level = s.tidy
        o.chineseScript = s.chineseScript
        o.profile = s.profile
        o.corrections = corrections
        o.condenseMinWords = s.condenseMinWords
        o.plainEnglish = s.writesPlainEnglish(in: style)
        let system = Prompt.systemInstruction(o)
        let wav = Wav.encode(pcm16: pcm)
        let parts = Prompt.userParts(audioBase64: wav.base64EncodedString(), references: refs)
        // Whisper on this iPhone, once its model is downloaded and the settings allow it.
        var whisper: (@Sendable () async throws -> String)?
        if s.onDevice != .off, OnDevice.usableInApp {
            whisper = { try await OnDevice.hearInApp(pcm16: pcm) }
        }
        do {
            // Who listens (Gemini with the best model that has allowance left, or Whisper here) is decided in WriteUp.
            let r = try await WriteUp.run(client: model.gemini, apiKey: Keychain.readKey(), settings: s, limits: Kit.limits(),
                                          system: system, audioParts: parts, onDevice: whisper,
                                          soundStaysHere: s.onDevice == .always && OnDevice.isDownloaded,
                                          timeout: isNote ? 240 : 60)
            Kit.noteDailyLimits(r.dailyLimited)
            if id != jobID { return }
            let transcript = TextRules.applyAlways(r.transcript, corrections: corrections)
            let finalText = TextRules.applyAlways(r.finalText, corrections: corrections)
            if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fail("No words were heard in that recording.")
                return
            }
            let entry = HistoryEntry(style: style, level: s.tidy, transcript: transcript, finalText: finalText, durationSec: (seconds * 10).rounded() / 10,
                                     model: r.model, samplesUsed: refs.count, truncated: r.truncated,
                                     source: isNote ? "note" : (source == .keyboard ? "keyboard" : "app"))
            model.recordDictation(entry)
            // Keep the sound of a short dictation, so correcting it later can teach SayLah.
            if s.learnFromFixes && !isNote && seconds <= 30 { model.store.saveRecentAudio(id: entry.id, wav: wav) }
            lastFinal = finalText
            lastTranscript = transcript
            lastWasNote = isNote
            var note = r.fallbackFrom.isEmpty ? "" : "Used \(r.model) because the model before it was busy or over its limit. "
            if r.listener == .onDevice {
                note += r.tidied ? "Heard by Whisper on this iPhone. " : "Typed as heard by Whisper on this iPhone, not tidied. \(r.problem) "
            }
            if r.truncated { note += "The message was cut short. " }
            if isNote {
                note += FolderSaver.saveNote(entry) ?? "Saved to Files, in \(FolderSaver.folderName) > Notes."
            } else if s.saveToFolder, let problem = FolderSaver.append(entry, includeOriginal: s.saveOriginal) {
                note += problem
            }
            lastNote = note.trimmingCharacters(in: .whitespaces)
            let out = (s.trailingSpace && !finalText.hasSuffix("\n") && !finalText.hasSuffix(" ")) ? finalText + " " : finalText
            if s.copyToClipboard { UIPasteboard.general.string = finalText }
            if !isNote { Bridge.writeLast(text: out, exact: transcript) }
            if source == .keyboard {
                Bridge.writeResult(Bridge.Result(id: entry.id, text: out, at: Date().timeIntervalSince1970))
                resultWaitingForKeyboard = true
            }
            phase = .idle
            finishSession()
        } catch {
            if let problem = error as? GeminiError { Kit.noteDailyLimits(problem.dailyLimited) }
            if id != jobID { return }
            fail(error.localizedDescription)
        }
    }

    /// Types the previous dictation again (or its exact words) via the keyboard.
    func resend(exactWords: Bool) {
        let text = exactWords ? lastTranscript : lastFinal
        if text.isEmpty { return }
        UIPasteboard.general.string = text
        Bridge.writeResult(Bridge.Result(id: UUID().uuidString, text: text, at: Date().timeIntervalSince1970))
        Signal.post(Bridge.signal(Bridge.changedSignal))
    }

    private func fail(_ message: String) {
        jobID += 1
        if recorder.running { _ = recorder.endCapture() }
        phase = .error(message)
        level = 0
        finishSession()
    }

    /// The system took the microphone (a call, Siri, another recording app).
    private func micLost(_ message: String) {
        trainingCapture = false
        if phase == .listening {
            jobID += 1
            _ = recorder.endCapture()
            phase = .error(message)
        }
        // A request already on its way to Gemini does not need the microphone.
        keepMicUntil = nil
        if phase != .transcribing {
            ticker?.invalidate()
            ticker = nil
        }
        if recorder.running { recorder.stopEngine() }
        micReady = false
        level = 0
        publishState()
        Signal.post(Bridge.signal(Bridge.changedSignal))
    }

    /// After a dictation ends: keep the microphone ready for a while if the
    /// user chose that, otherwise release it.
    private func finishSession() {
        endBackgroundTask()
        let minutes = model?.settings.keepMicMinutes ?? 0
        if minutes > 0 && recorder.running {
            keepMicUntil = Date().addingTimeInterval(Double(minutes) * 60)
            startTicker()
            publishState()
            Signal.post(Bridge.signal(Bridge.changedSignal))
        } else {
            shutdownMic()
        }
    }

    func shutdownMic() {
        if isBusy || trainingCapture { return }
        ticker?.invalidate()
        ticker = nil
        keepMicUntil = nil
        if recorder.running { recorder.stopEngine() }
        micReady = false
        level = 0
        publishState()
        Signal.post(Bridge.signal(Bridge.changedSignal))
    }

    // MARK: voice training (uses the same microphone engine)

    func beginTrainingCapture() async throws {
        if isBusy { throw AudioRecorder.Failure.engine("a dictation is in progress") }
        if !recorder.running {
            let granted = await AudioRecorder.requestPermission()
            if !granted { throw AudioRecorder.Failure.permission }
            try recorder.startEngine()
            micReady = true
        }
        trainingCapture = true
        recorder.beginCapture()
        startedAt = Date()
        elapsed = 0
        startTicker()
    }

    func endTrainingCapture() -> (wav: Data, seconds: Double, peak: Float) {
        let captured = recorder.endCapture()
        trainingCapture = false
        level = 0
        return (Wav.encode(pcm16: captured.pcm), Wav.duration(pcm16Bytes: captured.pcm.count), captured.peak)
    }

    // MARK: heartbeat

    private func startTicker() {
        if ticker != nil { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        if phase == .listening || trainingCapture {
            elapsed = Date().timeIntervalSince(startedAt)
        }
        if phase == .listening, let model = model {
            let limit = source == .note ? DictationController.noteSeconds : Double(min(300, max(10, model.settings.maxSeconds)))
            if elapsed >= limit { stop() }
        }
        if !isBusy && !trainingCapture {
            let keep = keepMicUntil.map { $0 > Date() } ?? false
            if !keep {
                // Nothing in progress and no keep-ready time left: let go of the microphone.
                shutdownMic()
                return
            }
        }
        publishState()
    }

    private func publishState() {
        var s = Bridge.State()
        switch phase {
        case .idle:
            s.phase = .idle
            s.message = lastNote
        case .listening:
            s.phase = .listening
            s.since = startedAt.timeIntervalSince1970
            s.level = level
        case .transcribing:
            s.phase = .transcribing
        case .error(let m):
            s.phase = .error
            s.message = m
        }
        s.micReady = recorder.running
        s.heartbeat = recorder.running || isBusy ? Date().timeIntervalSince1970 : 0
        Bridge.writeState(s)
    }

    private func beginBackgroundTask() {
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "saylah-transcribe") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}

enum AVAudioSessionInterruption {
    static var name: Notification.Name { AVAudioSession.interruptionNotification }

    static func began(_ note: Notification) -> Bool {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return false }
        return type == .began
    }
}
