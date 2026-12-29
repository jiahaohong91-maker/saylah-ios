import Foundation
import SayLahCore
import SwiftUI
import UIKit

/// The app's single source of truth. Views read from here and call its methods.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let store: FileStore
    let gemini: GeminiClient
    private(set) lazy var dictation = DictationController(model: self)

    @Published private(set) var settings: AppSettings
    @Published private(set) var history: [HistoryEntry]
    @Published private(set) var corrections: [Correction]
    @Published private(set) var samples: [VoiceSample]
    @Published private(set) var hasKey: Bool
    @Published private(set) var models: [String] = []
    @Published var toast: String?
    /// Problems shown next to the control that caused them (a passing message is easy to miss).
    @Published var keyProblem = ""
    @Published var modelsProblem = ""
    @Published var showListening = false
    @Published var selectedTab = 0

    // Accuracy check
    @Published private(set) var checkRunning = false
    @Published private(set) var checkDone = 0
    @Published private(set) var checkTotal = 0
    @Published private(set) var checkNote = ""
    @Published private(set) var checkSummary: CheckSummary?
    private var checkTask: Task<Void, Never>?

    // Whisper on this iPhone (see Shared/OnDevice.swift)
    @Published private(set) var whisper = OnDevice.read()
    @Published private(set) var whisperDownloaded = OnDevice.isDownloaded
    /// 0...1 while the model is downloading.
    @Published private(set) var whisperProgress: Double?
    /// The model is being prepared or is listening.
    @Published private(set) var whisperBusy = false
    @Published private(set) var whisperProblem = ""
    @Published private(set) var whisperTest = ""
    /// The model is being brought into memory, for a dictation or ahead of one.
    @Published private(set) var whisperLoading = false

    static var isUITest: Bool { TestSupport.isUITest }

    private init() {
        let fm = FileManager.default
        let base: URL
        if AppModel.isUITest {
            base = fm.temporaryDirectory.appendingPathComponent("saylah-uitest-\(UUID().uuidString)", isDirectory: true)
        } else {
            let support = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
            base = support.appendingPathComponent("SayLah", isDirectory: true)
        }
        let st = FileStore(dir: base)
        store = st
        #if DEBUG
        let transport: HTTPTransport = TestSupport.fake ? FakeGeminiTransport() : URLSessionTransport()
        #else
        let transport: HTTPTransport = URLSessionTransport()
        #endif
        gemini = GeminiClient(transport: transport, base: st.settings.apiBase)
        settings = st.settings
        history = st.history
        corrections = st.corrections
        samples = st.samples
        hasKey = TestSupport.fake ? true : (AppModel.isUITest ? false : !Keychain.readKey().isEmpty)
        checkSummary = st.lastCheck()
        // The real Whisper model; the automated tests supply a stand-in when they need one.
        if !TestSupport.fake && !AppModel.isUITest && OnDevice.makeModel == nil {
            OnDevice.makeModel = { WhisperSpeechModel() }
        }
        // Once, for people who had the app before build 18: "Type it at once, tidy after" was on
        // from the start, and on some apps the tidied text never replaced the live text. It is
        // switched off; anyone who wants it can switch it back on.
        if !TestSupport.fake && !AppModel.isUITest && UserDefaults.standard.integer(forKey: "settingsStep") < 1 {
            UserDefaults.standard.set(1, forKey: "settingsStep")
            if settings.typeLiveFirst {
                store.update { $0.typeLiveFirst = false }
                settings = store.settings
            }
        }
        syncKeyboardConfig()
        importKeyboardDictations()
        importLearnedWords()
        OnDevice.onLoadingInApp = { loading in
            Task { @MainActor in AppModel.shared.whisperLoading = loading }
        }
        preloadWhisper()
    }

    /// With Whisper set to hear every dictation, it is loaded as soon as the app starts rather
    /// than when the first dictation ends: loading can take a minute the first time after an update.
    func preloadWhisper() {
        guard settings.onDevice == .always, OnDevice.usableInApp, !TestSupport.fake, !AppModel.isUITest else { return }
        Task { @MainActor in try? await OnDevice.loadInApp() }
    }

    // MARK: settings

    func update(_ change: (inout AppSettings) -> Void) {
        let before = settings
        store.update(change)
        settings = store.settings
        if before.historyDays != settings.historyDays {
            store.pruneHistory()
            history = store.history
        }
        if before.apiBase != settings.apiBase {
            let base = settings.apiBase
            Task { await gemini.setBase(base) }
        }
        if before.keepMicMinutes != settings.keepMicMinutes && settings.keepMicMinutes == 0 {
            dictation.shutdownMic()
        }
        if before.onDevice != settings.onDevice { preloadWhisper() }
        syncKeyboardConfig()
    }

    func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: keyPath] }, set: { value in self.update { $0[keyPath: keyPath] = value } })
    }

    func syncKeyboardConfig() {
        var c = Bridge.Config()
        c.ready = settings.consentAccepted
        c.hasKey = hasKey
        c.defaultStyle = settings.defaultStyle.rawValue
        c.trailingSpace = settings.trailingSpace
        c.sounds = settings.sounds
        c.autocorrect = settings.autocorrect
        c.keyHaptics = settings.keyHaptics
        // The user's own words first, then the built-in Singlish spellings.
        c.words = Array(corrections.map { $0.meant }.filter { !$0.isEmpty }.prefix(300)) + Singlish.terms.map { $0.spelling }
        c.localMic = settings.keyboardMic
        c.holdToTalk = settings.holdToTalk
        c.learnFixes = settings.learnFromFixes
        c.soundStaysHere = settings.onDevice == .always && OnDevice.isDownloaded
        c.wipedAt = UserDefaults.standard.double(forKey: "wipedAt")
        Bridge.writeConfig(c)
        syncKit()
        Signal.post(Bridge.signal(Bridge.changedSignal))
    }

    private var kitSamplesSignature = ""

    /// Gives the keyboard what it needs to transcribe by itself (see Kit.swift),
    /// or takes it away when recording inside the keyboard is switched off.
    private func syncKit() {
        guard settings.keyboardMic, settings.consentAccepted, hasKey else {
            Kit.clear()
            kitSamplesSignature = ""
            return
        }
        var pack = Kit.Pack()
        pack.key = Keychain.readKey()
        pack.settings = settings
        pack.corrections = corrections
        Kit.write(pack)
        // The voice samples are large, so they are only rewritten when they change.
        let chosen = samples.filter { $0.use }.map { "\($0.id):\($0.baselineErr ?? -1)" }.joined(separator: ",")
        let signature = "\(settings.useSamples)|\(settings.sampleCount)|\(chosen)"
        if signature != kitSamplesSignature {
            // Half the app's allowance: a keyboard has much less memory to work with.
            let refs = settings.useSamples ? store.pickSamples(count: settings.sampleCount, maxTotalSeconds: 45) : []
            Kit.writeSamples(refs.map { Kit.Sample(text: $0.text, base64: $0.base64) })
            kitSamplesSignature = signature
        }
    }

    /// Dictations the keyboard made by itself wait in a shared inbox until
    /// the app is next opened; this moves them into History.
    func importKeyboardDictations() {
        let waiting = Kit.drain()
        if waiting.isEmpty { return }
        let known = Set(store.history.map { $0.id })
        for item in waiting where !known.contains(item.entry.id) {
            store.addHistory(item.entry)
            if settings.learnFromFixes, let wav = item.wav { store.saveRecentAudio(id: item.entry.id, wav: wav) }
            if settings.saveToFolder { _ = FolderSaver.append(item.entry, includeOriginal: settings.saveOriginal) }
        }
        history = store.history
    }

    /// Words the keyboard learned from corrections made in a text field: they join My words.
    func importLearnedWords() {
        let waiting = Kit.drainLearned()
        if waiting.isEmpty { return }
        var added = false
        for c in waiting where !store.corrections.contains(where: { Kit.same($0, c) }) {
            if store.saveCorrection(Correction(heard: c.heard, meant: c.meant, note: c.note, always: false)) != nil { added = true }
        }
        if added {
            corrections = store.corrections
            syncKeyboardConfig()
        }
    }

    func say(_ message: String) {
        toast = message
        // The message disappears by itself, so read it out for VoiceOver users.
        UIAccessibility.post(notification: .announcement, argument: message)
        let shown = message
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self.toast == shown { self.toast = nil }
        }
    }

    // MARK: key and models

    /// Returns false when the key could not be stored.
    @discardableResult
    func saveKey(_ key: String) -> Bool {
        if Keychain.saveKey(key) {
            hasKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            keyProblem = ""
            modelsProblem = ""
            syncKeyboardConfig()
            dictation.clearError()
            say(hasKey ? "Key saved" : "Key removed")
            return true
        } else {
            keyProblem = "The key could not be saved to this iPhone's Keychain. Restart the iPhone and try again."
            return false
        }
    }

    func loadModels() async {
        do {
            let list = try await gemini.listModels(apiKey: Keychain.readKey())
            models = list
            modelsProblem = ""
            say("\(list.count) models available on your key")
        } catch {
            modelsProblem = error.localizedDescription
        }
    }

    func modelChoices(including current: String, allowNone: Bool) -> [String] {
        var out = models
        if !current.isEmpty && !out.contains(current) { out.insert(current, at: 0) }
        if allowNone { out.insert("", at: 0) }
        return out
    }

    // MARK: history and words

    func recordDictation(_ entry: HistoryEntry) {
        store.addHistory(entry)
        history = store.history
    }

    func deleteHistory(_ id: String) {
        store.deleteHistory(id: id)
        history = store.history
    }

    func clearHistory() {
        store.clearHistory()
        history = store.history
    }

    func saveCorrection(_ c: Correction) -> Bool {
        let ok = store.saveCorrection(c) != nil
        corrections = store.corrections
        syncKeyboardConfig()
        return ok
    }

    func deleteCorrection(_ id: String) {
        store.deleteCorrection(id: id)
        corrections = store.corrections
        syncKeyboardConfig()
    }

    /// Fixing a word in History: updates that entry and remembers the fix.
    func fix(entryID: String, heard: String, meant: String, note: String, always: Bool) -> Bool {
        let c = Correction(heard: heard, meant: meant, note: note, always: always)
        guard saveCorrection(c) else { return false }
        if !c.heard.isEmpty {
            let before = store.history.first { $0.id == entryID }?.transcript ?? ""
            let once = [Correction(heard: c.heard, meant: c.meant, always: true)]
            store.updateHistory(id: entryID) { e in
                e.finalText = TextRules.applyAlways(e.finalText, corrections: once)
                e.transcript = TextRules.applyAlways(e.transcript, corrections: once)
            }
            history = store.history
            learn(entryID: entryID, heardBefore: before)
        }
        return true
    }

    // MARK: learning from corrections

    /// True while SayLah still has the sound of this dictation to learn from.
    func canLearn(from entryID: String) -> Bool {
        settings.learnFromFixes && store.hasRecentAudio(id: entryID)
    }

    /// After a dictation's exact words were corrected: pairs its sound with
    /// the corrected words as a new voice sample. Returns true if one was made.
    @discardableResult
    func learn(entryID: String, heardBefore: String) -> Bool {
        guard settings.learnFromFixes, let entry = store.history.first(where: { $0.id == entryID }),
              entry.transcript != heardBefore, store.hasRecentAudio(id: entryID) else { return false }
        let score = Score.errorRate(reference: entry.transcript, hypothesis: heardBefore)
        let missed = score.refTokens > 0 ? Double(score.errors) / Double(score.refTokens) : 0
        guard store.learn(entryID: entryID, exactWords: entry.transcript, missed: missed) != nil else { return false }
        samples = store.samples
        syncKeyboardConfig()
        return true
    }

    /// The user rewrote what they really said. Returns true if SayLah learned from it.
    @discardableResult
    func teach(entryID: String, exactWords: String) -> Bool {
        let text = exactWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let entry = store.history.first(where: { $0.id == entryID }) else { return false }
        let before = entry.transcript
        if text == before { return false }
        store.updateHistory(id: entryID) { e in
            // When nothing had been tidied, what was typed is the same text.
            if e.finalText == before { e.finalText = text }
            e.transcript = text
        }
        history = store.history
        return learn(entryID: entryID, heardBefore: before)
    }

    // MARK: sharing My words

    /// Writes My words to a file that can be shared. Nil when there are none.
    func wordsFile() -> URL? {
        if corrections.isEmpty { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SayLah words.json")
        do {
            try WordList.export(corrections).write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    func importWords(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            say("That file could not be read.")
            return
        }
        let incoming = WordList.parse(data)
        if incoming.isEmpty {
            say("No words found in that file.")
            return
        }
        let before = store.corrections.count
        for c in incoming { _ = store.saveCorrection(Correction(heard: c.heard, meant: c.meant, note: c.note, always: c.always)) }
        corrections = store.corrections
        syncKeyboardConfig()
        let added = corrections.count - before
        say(added > 0 ? "\(added) words added" : "You already had all of those words")
    }

    // MARK: voice samples

    var sentences: [String] {
        settings.customSentences + Sentences.builtIn
    }

    func importSentences(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count <= 1_048_576 else {
            say("Could not read that file (use a text file under 1 MB).")
            return
        }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let lines = TextRules.sentences(fromFile: text)
        var merged = settings.customSentences
        var added = 0
        for l in lines where !merged.contains(l) && merged.count < 500 {
            merged.append(l)
            added += 1
        }
        update { $0.customSentences = merged }
        say(added > 0 ? "\(added) sentences added" : "No new sentences found")
    }

    func addSample(text: String, wav: Data, seconds: Double, peak: Float) -> String? {
        if seconds < 0.6 { return "That was too short. Read the whole sentence." }
        if seconds > 30 { return "Keep each practice sentence under 30 seconds." }
        if peak < 0.004 { return "The microphone picked up no sound." }
        guard store.addSample(text: text, wav: wav, durationSec: seconds) != nil else { return "Could not save the recording." }
        samples = store.samples
        syncKeyboardConfig()
        return nil
    }

    func setSampleUse(_ id: String, _ use: Bool) {
        store.updateSample(id: id) { $0.use = use }
        samples = store.samples
        syncKeyboardConfig()
    }

    func deleteSample(_ id: String) {
        store.deleteSample(id: id)
        samples = store.samples
        syncKeyboardConfig()
    }

    func deleteAllSamples() {
        store.deleteAllSamples()
        samples = store.samples
        syncKeyboardConfig()
    }

    // MARK: accuracy check

    func cancelCheck() {
        checkTask?.cancel()
    }

    /// Runs each practice recording through Gemini twice: on its own, and
    /// with the other recordings as examples (never its own, which would
    /// simply hand Gemini the answer).
    func runCheck(limit: Int, model modelName: String, gapSeconds: Double = 6.5) {
        if checkRunning { return }
        let key = Keychain.readKey()
        let usable = Array(store.samples.filter { $0.use }.prefix(max(2, limit)))
        if key.isEmpty { checkNote = "Add your Gemini API key in Settings first."; return }
        if usable.count < 2 { checkNote = "Record at least 2 practice sentences first."; return }
        let s = settings
        let corrections = store.corrections
        var plain = Prompt.Options()
        plain.level = .verbatim
        plain.chineseScript = s.chineseScript
        plain.numbersAsWords = true
        var trained = plain
        trained.profile = s.profile
        trained.corrections = corrections
        let plainSystem = Prompt.systemInstruction(plain)
        let trainedSystem = Prompt.systemInstruction(trained)
        let name = modelName.isEmpty ? s.model : modelName
        // The pause keeps a real key inside Gemini's free per-minute limit.
        let gap = TestSupport.fake ? 0.05 : gapSeconds

        checkRunning = true
        checkDone = 0
        checkTotal = usable.count * 2
        checkNote = "Starting…"
        checkTask = Task { [weak self] in
            guard let self = self else { return }
            var rows: [CheckRow] = []
            var stopped = ""

            @MainActor func ask(_ system: String, _ parts: [Prompt.Part]) async throws -> String {
                var attempt = 0
                while true {
                    try Task.checkCancellation()
                    do {
                        return try await self.gemini.generateOnce(apiKey: key, model: name, system: system, parts: parts, thinking: s.thinking).transcript
                    } catch let e as GeminiError {
                        attempt += 1
                        if e.kind == .quota && !e.daily && attempt < 3 {
                            let wait = min(70, max(e.retryAfterSec, 20))
                            self.checkNote = "Gemini asked to slow down. Waiting \(wait) seconds."
                            try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                            continue
                        }
                        if (e.kind == .busy || e.kind == .timeout) && attempt < 3 {
                            try await Task.sleep(nanoseconds: 4_000_000_000)
                            continue
                        }
                        throw e
                    }
                }
            }

            do {
                for sample in usable {
                    try Task.checkCancellation()
                    guard let data = self.store.sampleData(sample.id) else { continue }
                    let audio = data.base64EncodedString()
                    var row = CheckRow(id: sample.id, text: sample.text)
                    let baseText = try await ask(plainSystem, Prompt.userParts(audioBase64: audio, references: []))
                    let base = Score.errorRate(reference: sample.text, hypothesis: baseText)
                    row.base = CheckRow.Arm(text: baseText, errors: base.errors, tokens: base.refTokens, fixes: Score.suggestCorrections(base.ops))
                    self.checkDone += 1
                    self.checkNote = "\(self.checkDone) of \(self.checkTotal) done"
                    try await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))

                    let refs = self.store.pickSamples(count: max(1, s.sampleCount), excluding: sample.id)
                    let tunedRaw = try await ask(trainedSystem, Prompt.userParts(audioBase64: audio, references: refs))
                    let tunedText = TextRules.applyAlways(tunedRaw, corrections: corrections)
                    let tuned = Score.errorRate(reference: sample.text, hypothesis: tunedText)
                    row.tuned = CheckRow.Arm(text: tunedText, errors: tuned.errors, tokens: tuned.refTokens, fixes: Score.suggestCorrections(tuned.ops))
                    rows.append(row)
                    self.store.updateSample(id: sample.id) { $0.baselineErr = base.rate; $0.tunedErr = tuned.rate }
                    self.samples = self.store.samples
                    self.checkDone += 1
                    self.checkNote = "\(self.checkDone) of \(self.checkTotal) done"
                    self.checkSummary = CheckSummary(model: name, rows: rows)
                    try await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))
                }
            } catch is CancellationError {
                stopped = "Cancelled"
            } catch {
                stopped = error.localizedDescription
            }
            let summary = CheckSummary(model: name, rows: rows, stopped: stopped)
            if summary.sentences > 0 {
                self.store.saveCheck(summary)
                self.checkSummary = summary
                // The check re-ranks the voice samples, so pass the new order to the keyboard.
                self.samples = self.store.samples
                self.syncKeyboardConfig()
            }
            self.checkNote = stopped
            self.checkRunning = false
        }
    }

    // MARK: links and setup

    /// The keyboard (or a Shortcut) opened the app: saylah://dictate?style=work
    func handle(url: URL) {
        guard url.scheme == Bridge.urlScheme else { return }
        if url.host == "dictate" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let style = items.first(where: { $0.name == "style" })?.value.flatMap { WritingStyle(rawValue: $0) }
            startFromOutside(style: style)
        }
    }

    func startFromOutside(style: WritingStyle?) {
        guard settings.onboardingDone else { return }
        // Being opened by a link or a Shortcut means the app is on screen,
        // even if the scene has not finished reporting it yet.
        dictation.appBecameActive()
        showListening = true
        Task { await dictation.start(style: style, source: .keyboard) }
    }

    #if DEBUG
    /// Test builds only: skips the first-run screens.
    func finishSetupForTests() {
        update {
            $0.consentAccepted = true
            $0.onboardingDone = true
        }
    }
    #endif

    var keyboardAdded: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let list = (UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String]) ?? []
        return list.contains { $0.hasPrefix(id + ".") }
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    // MARK: Whisper on this iPhone

    func refreshWhisper() {
        whisper = OnDevice.read()
        whisperDownloaded = OnDevice.isDownloaded
    }

    /// Fetches the model (about 630 MB, once), then loads it for the first
    /// time, which prepares it for this iPhone and can take a while.
    func downloadWhisper() {
        guard whisperProgress == nil, !whisperBusy else { return }
        whisperProblem = ""
        whisperTest = ""
        whisperProgress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                let folder = try await WhisperSpeechModel.download { fraction in
                    Task { @MainActor in
                        if AppModel.shared.whisperProgress != nil { AppModel.shared.whisperProgress = min(0.99, max(0, fraction)) }
                    }
                }
                OnDevice.downloaded(to: folder)
                whisperProgress = nil
                whisperBusy = true
                refreshWhisper()
                do {
                    try await OnDevice.loadInApp()
                } catch {
                    whisperProblem = "Downloaded, but it could not be loaded: \(error.localizedDescription)"
                }
            } catch {
                whisperProblem = "The download did not finish: \(error.localizedDescription) Tap Download to carry on."
            }
            whisperProgress = nil
            whisperBusy = false
            UIApplication.shared.isIdleTimerDisabled = false
            refreshWhisper()
        }
    }

    func deleteWhisper() {
        guard whisperProgress == nil, !whisperBusy else { return }
        Task {
            await OnDevice.unload()
            OnDevice.delete()
            whisperTest = ""
            whisperProblem = ""
            refreshWhisper()
        }
    }

    /// Runs Whisper on the most recent dictation whose sound is still kept, to show what it hears and how fast.
    func testWhisper() {
        guard !whisperBusy, whisperProgress == nil else { return }
        guard let entry = history.first(where: { store.hasRecentAudio(id: $0.id) }),
              let wav = store.recentAudio(id: entry.id), wav.count > 44 else {
            whisperTest = "Dictate something short in the app first (with \"Learn from my corrections\" on), then come back and test."
            return
        }
        whisperBusy = true
        whisperTest = "Listening to your last dictation…"
        Task {
            do {
                // The sound follows the 44-byte header of the saved recording.
                let heard = try await OnDevice.hearInApp(pcm16: Data(wav.dropFirst(44)))
                whisperTest = "Whisper heard: \(heard.isEmpty ? "(nothing)" : heard)\n\nGemini's exact words were: \(entry.transcript)"
            } catch {
                whisperTest = "It could not run: \(error.localizedDescription)"
            }
            whisperBusy = false
            refreshWhisper()
        }
    }

    /// Asks the keyboard to try loading Whisper the next time it shows.
    func askWhisperKeyboardTrial() {
        OnDevice.askKeyboardTrial()
        Signal.post(Bridge.signal(Bridge.changedSignal))
        refreshWhisper()
    }

    func deleteEverything() {
        cancelCheck()
        dictation.cancel()
        dictation.shutdownMic()
        store.wipeAll()
        Keychain.saveKey("")
        FolderSaver.clearFolder()
        Bridge.clearResult()
        Kit.clear()
        Kit.clearLimits()
        Bridge.clearLast()
        Bridge.clearTyping()
        Bridge.clearOutcomes()
        _ = Kit.drainLearned()
        _ = Kit.drain()
        OnDevice.delete()
        whisperTest = ""
        whisperProblem = ""
        refreshWhisper()
        hasKey = false
        settings = store.settings
        history = store.history
        corrections = store.corrections
        samples = store.samples
        checkSummary = nil
        checkNote = ""
        keyProblem = ""
        modelsProblem = ""
        models = []
        // The keyboard keeps a few small lists of its own; this tells it to empty them when it next loads.
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "wipedAt")
        syncKeyboardConfig()
    }
}
