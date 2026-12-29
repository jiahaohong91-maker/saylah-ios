import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// Stands in for Google's streaming speech model: guesses one more word for
/// every few pieces of sound, and settles the text when told speech has ended.
@MainActor
final class FakeLiveSocket: LiveSocket {
    var onMessage: ((Data) -> Void)?
    var onClosed: (() -> Void)?
    var words = ["Lunch", "at", "one", "lah"]
    var settledText = "Lunch at one lah."
    /// Set to make the connection fail, as with no signal.
    var refuses = false
    private(set) var opened: URL?
    private(set) var sent: [String] = []
    private(set) var closed = false
    private var pieces = 0

    func open(_ url: URL) {
        opened = url
        if refuses {
            Task { @MainActor [weak self] in self?.onClosed?() }
        }
    }

    func send(_ text: String) {
        guard !closed, !refuses else { return }
        sent.append(text)
        if text.contains("\"setup\"") {
            reply(["setupComplete": [String: String]()])
        } else if text.contains("\"audio\"") {
            pieces += 1
            let shown = min(words.count, pieces / 3)
            if pieces % 3 == 0, shown > 0 {
                reply(["serverContent": ["interimInputTranscription": ["text": words.prefix(shown).joined(separator: " ")]]])
            }
        } else if text.contains("activityEnd") {
            reply(["serverContent": ["inputTranscription": ["text": settledText]]])
            reply(["serverContent": ["generationComplete": true]])
        }
    }

    func close() {
        closed = true
    }

    /// Answers a moment later, as a network would.
    private func reply(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        Task { @MainActor [weak self] in
            guard let self = self, !self.closed else { return }
            self.onMessage?(data)
        }
    }
}

/// The stand-in Gemini, slowed down so the moment between "typed at once" and
/// "tidied" can be seen; or refusing, as on a day when the free limit is used up.
struct SlowGemini: HTTPTransport {
    var seconds = 1.0
    var overLimit = false

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if overLimit {
            try? await Task.sleep(nanoseconds: 150_000_000)
            let body: [String: Any] = ["error": ["code": 429, "status": "RESOURCE_EXHAUSTED",
                                                 "message": "Quota exceeded for metric: generate_requests_per_model_per_day"]]
            return (try JSONSerialization.data(withJSONObject: body), 429)
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return try await FakeGeminiTransport().send(request)
    }
}

/// Live text while speaking, typing it at once, and hold to talk.
@MainActor
final class LiveKeyboardTests: XCTestCase {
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

    /// A keyboard that records by itself, with stand-ins for the microphone, Gemini and the live connection.
    private func makeRig(_ mic: FakeMicrophone, gemini: HTTPTransport, socket: FakeLiveSocket?,
                         settings change: (inout AppSettings) -> Void = { _ in }) -> KeyboardRig {
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
            keyboard.geminiOverride = GeminiClient(transport: gemini, base: "")
            if let socket = socket { keyboard.liveSocketOverride = { socket as LiveSocket } }
        }
        SayLah.Bridge.overrideDirectory = rig.folder
        let app = AppModel.shared
        app.finishSetupForTests()
        app.update {
            $0.keyboardMic = true
            $0.liveText = true
            $0.typeLiveFirst = true
            $0.rehear = true
            $0.holdToTalk = true
            change(&$0)
        }
        app.dictation.clearError()
        rig.keyboard.loadConfig()
        return rig
    }

    private func close(_ rig: KeyboardRig) {
        AppModel.shared.update {
            $0.liveText = true
            $0.typeLiveFirst = true
            $0.rehear = false
            $0.holdToTalk = true
        }
        SayLah.Bridge.overrideDirectory = nil
        rig.close()
    }

    private var ready: Bool {
        XCTAssertTrue(TestSupport.fake, "these tests need the stand-in Gemini reply (SAYLAH_FAKE=1 in the test settings)")
        return TestSupport.fake
    }

    func testWordsShowWhileSpeakingAndAreTypedTheMomentSpeechEnds() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let socket = FakeLiveSocket()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 1.2), socket: socket)
        defer { close(rig) }
        app.importKeyboardDictations()
        let before = app.history.count

        // 1. While listening, the words take the place of the keys.
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
        XCTAssertFalse(rig.keyboard.livePanel.isHidden, "the live text takes the place of the keys")
        XCTAssertEqual(rig.keyboard.rowsStack.alpha, 0)
        XCTAssertTrue((rig.keyboard.liveLabel.text ?? "").hasPrefix("Speak now"), "a hint shows until the first words arrive")
        await waitUntil("the first word appears") { (rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch") }
        XCTAssertTrue(rig.status.hasPrefix("Listening"), "still listening: \(rig.status)")
        await waitUntil("the words grow as more is said") { rig.keyboard.liveLabel.text == "Lunch at one lah" }
        XCTAssertEqual(rig.field.text, "", "nothing is typed while still speaking")
        rig.layout()
        keep(rig.picture(), named: "keyboard-9-live-text")

        XCTAssertEqual(socket.opened?.scheme, "wss")
        XCTAssertEqual(socket.opened?.host, "generativelanguage.googleapis.com")
        XCTAssertEqual(socket.opened?.query, "key=test-key")
        XCTAssertTrue(socket.sent.first?.contains("gemini-3.5-transcribe-live") == true, "the first message names the streaming model")
        XCTAssertTrue(socket.sent.first?.contains("Kor Kor") == true, "and the words to expect")
        XCTAssertEqual(socket.sent.dropFirst().first, LiveText.speechStarts)

        // 2. On stop, the settled live text is typed at once, while Gemini is still tidying.
        rig.tapMic()
        XCTAssertFalse(mic.isCapturing)
        await waitUntil("the live text is typed at once", timeout: 1) { rig.field.text == "Lunch at one lah. " }
        XCTAssertEqual(rig.status, "Typed. Tidying…")
        XCTAssertTrue(rig.keyboard.livePanel.isHidden, "the keys are back")
        XCTAssertEqual(rig.keyboard.rowsStack.alpha, 1)
        XCTAssertTrue(socket.sent.contains(LiveText.speechEnds))
        XCTAssertTrue(socket.closed, "the connection is closed as soon as the words are settled")

        // 3. The tidied version then takes its place.
        await waitUntil("the tidied version replaces it") { rig.field.text == FakeGeminiTransport.finalText + " " }
        XCTAssertEqual(rig.status, "Typed")
        XCTAssertEqual(Bridge.readLast()?.text, FakeGeminiTransport.finalText + " ")

        // 4. Undo takes back the whole of it, and History has one entry, from the best model.
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "")
        app.importKeyboardDictations()
        XCTAssertEqual(app.history.count, before + 1)
        XCTAssertEqual(app.history.first?.finalText, FakeGeminiTransport.finalText)
        XCTAssertEqual(app.history.first?.model, "gemini-3.8-flash")
        if let id = app.history.first?.id { app.deleteHistory(id) }
    }

    func testTheTidiedVersionNeverOverwritesWhatThePersonChanged() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 1.0), socket: FakeLiveSocket())
        defer { close(rig) }
        rig.field.text = "Hi. "

        rig.tapMic()
        await pause(0.7)
        rig.tapMic()
        await waitUntil("the live text is typed after what was already there", timeout: 1) { rig.field.text == "Hi. Lunch at one lah. " }
        // The person carries on typing before the tidied version arrives.
        rig.tap(.char("x"))
        let changed = rig.field.text
        XCTAssertTrue(changed.lowercased().hasSuffix("lah. x"), changed)
        await waitUntil("Gemini has answered") { rig.status != "Typed. Tidying…" && Bridge.readLast() != nil }
        await pause(0.3)
        XCTAssertEqual(rig.field.text, changed, "their text is left exactly as it is")
        XCTAssertEqual(Bridge.readLast()?.text, FakeGeminiTransport.finalText + " ", "the tidied version is still there under Last")
        app.importKeyboardDictations()
        if let id = app.history.first?.id { app.deleteHistory(id) }
    }

    func testWithTypeAtOnceOffTheKeyboardWaitsForTheTidiedText() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let socket = FakeLiveSocket()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 1.0), socket: socket) { $0.typeLiveFirst = false }
        defer { close(rig) }

        rig.tapMic()
        await waitUntil("words appear while listening") { (rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch at") }
        rig.tapMic()
        XCTAssertEqual(rig.status, "Writing…")
        await waitUntil("the settled words stay on show while Gemini writes") { rig.keyboard.liveLabel.text == "Lunch at one lah." }
        XCTAssertFalse(rig.keyboard.livePanel.isHidden)
        XCTAssertEqual(rig.field.text, "", "nothing is typed until the tidied text is ready")
        await waitUntil("the tidied text is typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, FakeGeminiTransport.finalText + " ", "typed once, with no live text before it")
        XCTAssertTrue(rig.keyboard.livePanel.isHidden)
        XCTAssertEqual(rig.keyboard.rowsStack.alpha, 1)
        app.importKeyboardDictations()
        if let id = app.history.first?.id { app.deleteHistory(id) }
    }

    func testTheLiveTextIsKeptWhenGeminiCannotWriteItUp() async throws {
        guard ready else { return }
        let app = AppModel.shared

        // Typed at once, then Gemini is over its daily limit: the words stay.
        let first = makeRig(FakeMicrophone(), gemini: SlowGemini(overLimit: true), socket: FakeLiveSocket())
        app.importKeyboardDictations()
        let before = app.history.count
        first.tapMic()
        await pause(0.7)
        first.tapMic()
        await waitUntil("the live text is typed", timeout: 1) { first.field.text == "Lunch at one lah. " }
        await waitUntil("the keyboard says it was not tidied") { first.status.hasPrefix("Kept the live text.") }
        XCTAssertTrue(first.status.contains("daily quota"), first.status)
        XCTAssertEqual(first.field.text, "Lunch at one lah. ")
        XCTAssertEqual(Bridge.readLast()?.text, "Lunch at one lah. ")
        app.importKeyboardDictations()
        XCTAssertEqual(app.history.count, before + 1, "it is in History like any dictation")
        XCTAssertEqual(app.history.first?.finalText, "Lunch at one lah.")
        XCTAssertEqual(app.history.first?.model, LiveText.model)
        if let id = app.history.first?.id { app.deleteHistory(id) }
        close(first)

        // With "type at once" off, the live text is typed when Gemini fails, instead of nothing.
        let second = makeRig(FakeMicrophone(), gemini: SlowGemini(overLimit: true), socket: FakeLiveSocket()) { $0.typeLiveFirst = false }
        defer { close(second) }
        second.tapMic()
        await pause(0.7)
        second.tapMic()
        await waitUntil("the live text is typed instead of an error") { second.field.text == "Lunch at one lah. " }
        XCTAssertTrue(second.status.hasPrefix("Typed the live text."), second.status)
        app.importKeyboardDictations()
        if let id = app.history.first?.id { app.deleteHistory(id) }
    }

    func testDictationCarriesOnWhenLiveTextCannotConnect() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let socket = FakeLiveSocket()
        socket.refuses = true
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.2), socket: socket)
        defer { close(rig) }

        rig.tapMic()
        await waitUntil("the keys come back when live text fails") { rig.keyboard.livePanel.isHidden }
        XCTAssertEqual(rig.keyboard.rowsStack.alpha, 1)
        XCTAssertTrue(mic.isCapturing, "the recording itself is unaffected")
        XCTAssertTrue(rig.status.hasPrefix("Listening"))
        await pause(0.5)
        rig.tapMic()
        XCTAssertEqual(rig.status, "Writing…")
        await waitUntil("the text is typed as before") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, FakeGeminiTransport.finalText + " ")
        app.importKeyboardDictations()
        if let id = app.history.first?.id { app.deleteHistory(id) }
    }

    func testWithLiveTextOffNothingIsSentWhileSpeaking() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let socket = FakeLiveSocket()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.2), socket: socket) { $0.liveText = false }
        defer { close(rig) }

        rig.tapMic()
        await pause(0.6)
        XCTAssertNil(socket.opened, "no connection is made")
        XCTAssertTrue(socket.sent.isEmpty)
        XCTAssertTrue(rig.keyboard.livePanel.isHidden)
        rig.tapMic()
        await waitUntil("the text is typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, FakeGeminiTransport.finalText + " ")
        app.importKeyboardDictations()
        if let id = app.history.first?.id { app.deleteHistory(id) }
    }

    func testHoldTheMicToTalk() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.1), socket: nil)
        defer { close(rig) }
        let button = rig.keyboard.micButton
        XCTAssertTrue(Bridge.readConfig().holdToTalk)

        // 1. Hold: recording starts as the finger lands and ends when it lifts.
        button.sendActions(for: .touchDown)
        XCTAssertTrue(mic.isCapturing, "recording starts as the finger lands")
        XCTAssertTrue(rig.status.hasPrefix("Listening"))
        await pause(KeyboardViewController.holdSeconds + 0.3)
        button.sendActions(for: .touchUpInside)
        XCTAssertFalse(mic.isCapturing, "letting go ends it")
        XCTAssertEqual(rig.status, "Writing…")
        await waitUntil("the text is typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, FakeGeminiTransport.finalText + " ")
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)

        // 2. A finger that slides off the key while holding still ends it.
        button.sendActions(for: .touchDown)
        await pause(KeyboardViewController.holdSeconds + 0.3)
        button.sendActions(for: .touchUpOutside)
        XCTAssertFalse(mic.isCapturing)
        await waitUntil("the text is typed again") { !rig.field.text.isEmpty }
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)

        // 3. A quick tap keeps listening until the next tap, as before.
        button.sendActions(for: .touchDown)
        button.sendActions(for: .touchUpInside)
        XCTAssertTrue(mic.isCapturing, "a quick tap does not stop it")
        await pause(0.6)
        button.sendActions(for: .touchDown)
        XCTAssertTrue(mic.isCapturing, "touching the key again does nothing until the finger lifts")
        button.sendActions(for: .touchUpInside)
        XCTAssertFalse(mic.isCapturing, "the second tap stops it")
        await waitUntil("the text is typed a third time") { !rig.field.text.isEmpty }
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)

        // 4. Switched off, the recording starts when the finger lifts, and holding means nothing.
        app.update { $0.holdToTalk = false }
        XCTAssertFalse(Bridge.readConfig().holdToTalk)
        button.sendActions(for: .touchDown)
        XCTAssertFalse(mic.isCapturing)
        await pause(KeyboardViewController.holdSeconds + 0.2)
        button.sendActions(for: .touchUpInside)
        XCTAssertTrue(mic.isCapturing, "it now starts on the tap")
        rig.keyboard.cancelButton.sendActions(for: .touchUpInside)
        XCTAssertFalse(mic.isCapturing)

        app.importKeyboardDictations()
        for entry in app.history.prefix(3) where entry.source == "keyboard" { app.deleteHistory(entry.id) }
    }
}
