import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// Stands in for Whisper inside the keyboard: always hears the same words.
final class StandInWhisper: SpeechModel {
    var heard = "there are three parts number one cost number two time number three risk"
    private(set) var loads = 0
    private(set) var heardCount = 0

    func load() async throws -> Double {
        loads += 1
        return loads == 1 ? 0.5 : 0
    }

    func transcribe(pcm16: Data) async throws -> String {
        heardCount += 1
        return heard
    }

    func unload() async {}
}

/// The same, for the app (the app and the keyboard each have their own copy of the shared code).
final class AppStandInWhisper: SayLah.SpeechModel {
    var heard = "meet at the kopitiam at three"
    private(set) var heardCount = 0

    func load() async throws -> Double { heardCount == 0 ? 0.4 : 0 }

    func transcribe(pcm16: Data) async throws -> String {
        heardCount += 1
        return heard
    }

    func unload() async {}
}

/// The stand-in Gemini, which also keeps what it was sent; or no signal at all.
final class SpyGemini: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [URLRequest] = []
    let offline: Bool

    init(offline: Bool = false) {
        self.offline = offline
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return kept
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.lock()
        kept.append(request)
        lock.unlock()
        if offline { throw URLError(.notConnectedToInternet) }
        return try await FakeGeminiTransport().send(request)
    }

    /// The model each request went to, and whether it carried sound.
    var sent: [(model: String, sound: Bool, body: String)] {
        requests.map { request in
            let path = request.url?.path ?? ""
            let model = path.components(separatedBy: "/models/").last?.components(separatedBy: ":").first ?? ""
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            return (model, body.contains("inline_data"), body)
        }
    }
}

/// Whisper on this iPhone as the listener, in the keyboard and in the app.
@MainActor
final class WhisperTests: XCTestCase {
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private var ready: Bool {
        XCTAssertTrue(TestSupport.fake, "these tests need the stand-in Gemini reply (SAYLAH_FAKE=1 in the test settings)")
        return TestSupport.fake
    }

    /// A keyboard that records by itself, with a stand-in microphone and Gemini, and live text off.
    private func makeRig(_ gemini: SpyGemini) -> KeyboardRig {
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = FakeMicrophone()
            keyboard.geminiOverride = GeminiClient(transport: gemini, base: "")
        }
        SayLah.Bridge.overrideDirectory = rig.folder
        let app = AppModel.shared
        app.finishSetupForTests()
        app.update {
            $0.keyboardMic = true
            $0.onDevice = .fallback
        }
        app.dictation.clearError()
        rig.keyboard.loadConfig()
        return rig
    }

    /// Makes the keyboard's shared folder look as if the model had been downloaded.
    private func pretendDownloaded(_ model: StandInWhisper) throws {
        let base = try XCTUnwrap(OnDevice.base)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("models/whisper"), withIntermediateDirectories: true)
        var state = OnDevice.State()
        state.folder = "models/whisper"
        OnDevice.write(state)
        OnDevice.reset()
        OnDevice.makeModel = { model }
    }

    /// "Try it in the keyboard", asked for in the app and run by the keyboard.
    private func passTrial() async {
        OnDevice.askKeyboardTrial()
        await OnDevice.keyboardTrialIfAsked()
    }

    private func close(_ rig: KeyboardRig) {
        OnDevice.makeModel = nil
        OnDevice.reset()
        let app = AppModel.shared
        app.importKeyboardDictations()
        for entry in app.history.prefix(4) where entry.source == "keyboard" { app.deleteHistory(entry.id) }
        app.update { $0.onDevice = .fallback }
        SayLah.Bridge.overrideDirectory = nil
        rig.close()
    }

    private func dictate(_ rig: KeyboardRig) async {
        rig.tapMic()
        await pause(0.7)
        rig.tapMic()
        await waitUntil("the text is typed") { !rig.field.text.isEmpty }
    }

    func testWhisperListensInTheKeyboardOnceTheBestModelsAreUsedUp() async throws {
        guard ready else { return }
        let gemini = SpyGemini()
        let whisper = StandInWhisper()
        let rig = makeRig(gemini)
        defer { close(rig) }
        XCTAssertFalse(OnDevice.usableInKeyboard, "nothing happens until the model is downloaded")
        try pretendDownloaded(whisper)
        XCTAssertTrue(OnDevice.isDownloaded)
        XCTAssertEqual(OnDevice.read().keyboardUse, .untried)
        XCTAssertFalse(OnDevice.usableInKeyboard, "nor until it has been shown to run in the keyboard: a dictation is not the place to find out")
        await passTrial()
        XCTAssertEqual(OnDevice.read().keyboardUse, .works)
        XCTAssertTrue(OnDevice.usableInKeyboard)

        // 1. An ordinary day: Gemini's best model hears the recording, and Whisper is left alone.
        await dictate(rig)
        XCTAssertEqual(whisper.heardCount, 0)
        XCTAssertEqual(gemini.sent.count, 1)
        XCTAssertEqual(gemini.sent.first?.model, "gemini-3.8-flash")
        XCTAssertEqual(gemini.sent.first?.sound, true)
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)

        // 2. Both of the best models are used up for the day: Whisper listens here, and Flash-Lite only tidies the words.
        Kit.noteDailyLimits(["gemini-3.8-flash", "gemini-3.6-flash"])
        await dictate(rig)
        XCTAssertEqual(whisper.heardCount, 1, "Whisper heard the recording, inside the keyboard")
        XCTAssertEqual(gemini.sent.count, 2)
        let tidy = try XCTUnwrap(gemini.sent.last)
        XCTAssertEqual(tidy.model, "gemini-3.5-flash-lite")
        XCTAssertFalse(tidy.sound, "only the words went to Gemini, not the recording")
        XCTAssertTrue(tidy.body.contains("number one cost"), "they were Whisper's words")
        XCTAssertEqual(rig.field.text, FakeGeminiTransport.finalText + " ", "what Gemini made of them is typed")
        XCTAssertEqual(rig.status, "Typed")

        // 3. It is recorded as working in the keyboard, with how long it took.
        let state = OnDevice.read()
        XCTAssertEqual(state.keyboardUse, .works)
        XCTAssertFalse(state.keyboardBusy, "the in-use mark is cleared")
        XCTAssertEqual(state.keyboard.loadSeconds, 0.5)
        XCTAssertGreaterThan(state.keyboard.audioSeconds, 0.3)
        XCTAssertGreaterThan(state.keyboard.at, 0)

        // 4. History says who did what.
        let app = AppModel.shared
        app.importKeyboardDictations()
        XCTAssertEqual(app.history.first?.model, "whisper-large-v3-turbo + gemini-3.5-flash-lite")
    }

    func testWithNoSignalTheKeyboardTypesWhatWhisperHeard() async throws {
        guard ready else { return }
        let gemini = SpyGemini(offline: true)
        let whisper = StandInWhisper()
        whisper.heard = "Meet at the kopitiam at three."
        let rig = makeRig(gemini)
        defer { close(rig) }
        try pretendDownloaded(whisper)
        await passTrial()

        await dictate(rig)
        XCTAssertEqual(whisper.heardCount, 1)
        XCTAssertEqual(rig.field.text, "Meet at the kopitiam at three. ", "the words as heard, since nothing could tidy them")
        XCTAssertTrue(rig.status.hasPrefix("Typed as heard on this iPhone, not tidied."), rig.status)
        XCTAssertTrue(rig.status.contains("Could not reach Gemini"), rig.status)

        // Switched to Never, Whisper is not used even then, and the keyboard says what is wrong.
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        AppModel.shared.update { $0.onDevice = .off }
        rig.tapMic()
        await pause(0.7)
        rig.tapMic()
        await waitUntil("the keyboard reports the problem") { rig.status.contains("Could not reach Gemini") }
        XCTAssertEqual(whisper.heardCount, 1)
        XCTAssertEqual(rig.field.text, "")
    }

    func testAKeyboardThatIOSClosesTwiceStopsTryingAndCanBeAskedAgain() async throws {
        guard ready else { return }
        let gemini = SpyGemini()
        let whisper = StandInWhisper()
        let rig = makeRig(gemini)
        defer { close(rig) }
        try pretendDownloaded(whisper)
        await passTrial()
        Kit.noteDailyLimits(["gemini-3.8-flash", "gemini-3.6-flash"])

        // The mark of a use that never finished is found at the next start: iOS closed the keyboard.
        var state = OnDevice.read()
        state.keyboardBusy = true
        OnDevice.write(state)
        OnDevice.keyboardStarted()
        XCTAssertEqual(OnDevice.read().keyboardStops, 1)
        XCTAssertFalse(OnDevice.read().keyboardBusy)
        XCTAssertTrue(OnDevice.usableInKeyboard, "once could be bad luck, so it will try again")

        state = OnDevice.read()
        state.keyboardBusy = true
        OnDevice.write(state)
        OnDevice.keyboardStarted()
        XCTAssertEqual(OnDevice.read().keyboardUse, .failed)
        XCTAssertEqual(OnDevice.read().keyboardProblem, OnDevice.closedMessage)
        XCTAssertFalse(OnDevice.usableInKeyboard, "twice, and the keyboard no longer tries")

        // Dictation still works: Gemini hears the recording with the model that is left.
        await dictate(rig)
        XCTAssertEqual(whisper.heardCount, 0)
        XCTAssertEqual(gemini.sent.last?.model, "gemini-3.5-flash-lite")
        XCTAssertEqual(gemini.sent.last?.sound, true)

        // The app can ask for a fresh trial; the keyboard runs it the next time it shows.
        await OnDevice.keyboardTrialIfAsked()
        XCTAssertEqual(whisper.loads, 1, "nothing more is tried unless asked")
        OnDevice.askKeyboardTrial()
        XCTAssertTrue(OnDevice.read().keyboardTrialAsked)
        XCTAssertFalse(OnDevice.usableInKeyboard, "asking again starts from a clean slate")
        await OnDevice.keyboardTrialIfAsked()
        XCTAssertEqual(whisper.loads, 2)
        XCTAssertTrue(OnDevice.usableInKeyboard)
        XCTAssertEqual(OnDevice.read().keyboardUse, .works)
        XCTAssertFalse(OnDevice.read().keyboardTrialAsked)
        XCTAssertEqual(OnDevice.read().keyboard.loadSeconds, 0.5)
    }

    func testWhisperInTheAppFromDownloadedToDeleted() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("saylah-whisper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("whisper/models/whisper"), withIntermediateDirectories: true)
        SayLah.Bridge.overrideDirectory = folder
        let whisper = AppStandInWhisper()
        defer {
            app.dictation.cancel()
            app.dictation.shutdownMic()
            SayLah.OnDevice.makeModel = nil
            SayLah.OnDevice.reset()
            app.update { $0.onDevice = .fallback }
            SayLah.Bridge.overrideDirectory = nil
            try? FileManager.default.removeItem(at: folder)
            app.refreshWhisper()
        }
        app.finishSetupForTests()
        app.dictation.clearError()
        app.refreshWhisper()
        XCTAssertFalse(app.whisperDownloaded)

        var state = SayLah.OnDevice.State()
        state.folder = "models/whisper"
        SayLah.OnDevice.write(state)
        SayLah.OnDevice.reset()
        SayLah.OnDevice.makeModel = { whisper }
        app.refreshWhisper()
        XCTAssertTrue(app.whisperDownloaded)

        // Set to every dictation: Whisper hears it in the app and Gemini tidies the words.
        app.update { $0.onDevice = .always }
        let before = app.history.count
        await app.dictation.start(style: nil, source: .app)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        app.dictation.stop()
        await waitUntil("the dictation is written up") { !app.dictation.isBusy }
        XCTAssertEqual(app.history.count, before + 1)
        let entry = try XCTUnwrap(app.history.first)
        XCTAssertEqual(whisper.heardCount, 1)
        XCTAssertEqual(entry.model, "whisper-large-v3-turbo + gemini-3.5-flash-lite")
        XCTAssertEqual(entry.finalText, FakeGeminiTransport.finalText)
        XCTAssertTrue(app.dictation.lastNote.contains("Heard by Whisper on this iPhone"), app.dictation.lastNote)
        XCTAssertGreaterThan(SayLah.OnDevice.read().app.audioSeconds, 0.5)

        // The test button runs it again on the recording that was kept.
        app.testWhisper()
        await waitUntil("the test finishes") { !app.whisperBusy }
        XCTAssertTrue(app.whisperTest.contains("Whisper heard: meet at the kopitiam at three"), app.whisperTest)
        XCTAssertEqual(whisper.heardCount, 2)

        // Deleting removes the model and what was recorded about it.
        app.deleteWhisper()
        await waitUntil("the model is deleted") { !app.whisperDownloaded }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("whisper").path))
        XCTAssertEqual(SayLah.OnDevice.read().folder, "")
        app.deleteHistory(entry.id)
    }
}
