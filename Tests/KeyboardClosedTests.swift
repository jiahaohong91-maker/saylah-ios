import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// Counts what is sent to Gemini.
final class CountingGemini: HTTPTransport, @unchecked Sendable {
    private let inner: HTTPTransport
    private let lock = NSLock()
    private var count = 0
    init(_ inner: HTTPTransport) { self.inner = inner }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.lock()
        count += 1
        lock.unlock()
        return try await inner.send(request)
    }
}

/// A dictation the keyboard closes on, as when a chat is scrolled while
/// speaking. The microphone stops. Back in the same text field within a
/// minute, listening carries on by itself and everything is typed as one
/// piece; later or elsewhere, what was said is written up and kept.
@MainActor
final class KeyboardClosedTests: XCTestCase {
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    private var connections = 0

    private var pausedFileExists: Bool { FileManager.default.fileExists(atPath: KeyboardViewController.pausedFile.path) }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// `live`: live text is on, with a fresh stand-in connection for each stretch of listening.
    private func makeRig(_ mic: FakeMicrophone, gemini: HTTPTransport, live: Bool = false,
                         settings change: (inout AppSettings) -> Void = { _ in }) -> KeyboardRig {
        connections = 0
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
            keyboard.geminiOverride = GeminiClient(transport: gemini, base: "")
            if live {
                keyboard.liveSocketOverride = { [weak self] in
                    self?.connections += 1
                    return FakeLiveSocket() as LiveSocket
                }
            }
        }
        SayLah.Bridge.overrideDirectory = rig.folder
        let app = AppModel.shared
        app.finishSetupForTests()
        app.update {
            $0.keyboardMic = true
            $0.liveText = live
            $0.typeLiveFirst = live
            $0.rehear = true
            // Gemini alone here, whatever an earlier test left Whisper as.
            $0.onDevice = .off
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
            $0.onDevice = AppSettings().onDevice
        }
        let app = AppModel.shared
        app.importKeyboardDictations()
        while let entry = app.history.first, entry.source == "keyboard", entry.finalText == FakeGeminiTransport.finalText {
            app.deleteHistory(entry.id)
        }
        SayLah.Bridge.overrideDirectory = nil
        rig.close()
    }

    private var ready: Bool {
        XCTAssertTrue(TestSupport.fake, "these tests need the stand-in Gemini reply (SAYLAH_FAKE=1 in the test settings)")
        return TestSupport.fake
    }

    private let typed = FakeGeminiTransport.finalText + " "

    func testScrollingAwayAndBackCarriesOnListening() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let gemini = CountingGemini(SlowGemini(seconds: 0.3))
        let rig = makeRig(mic, gemini: gemini)
        defer { close(rig) }
        app.importKeyboardDictations()
        let before = app.history.count
        rig.field.text = "Hi. "

        // 1. Speaking, then the chat is scrolled and the keyboard goes away.
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
        await pause(0.8)
        rig.hide()
        XCTAssertFalse(mic.isCapturing, "the microphone is off the moment the keyboard is out of sight")
        let firstPart = KeyboardViewController.paused?.carried.seconds ?? 0
        XCTAssertGreaterThan(firstPart, 0.4, "what was said so far is kept")
        XCTAssertTrue(pausedFileExists, "and its sound is on disk in case iOS ends the keyboard")
        await pause(0.6)
        XCTAssertEqual(gemini.calls, 0, "nothing is sent while it waits")
        XCTAssertEqual(rig.field.text, "Hi. ")

        // 2. The message box is tapped again: listening carries on by itself.
        rig.show()
        await waitUntil("listening carries on") { mic.isCapturing }
        XCTAssertTrue(rig.status.hasPrefix("Listening"), rig.status)
        XCTAssertNil(KeyboardViewController.paused)
        XCTAssertTrue(pausedFileExists, "the copy on disk stays until the whole recording is written up")
        await pause(0.8)

        // 3. Stop: both parts are sent as one recording and typed as one piece.
        rig.tapMic()
        XCTAssertFalse(mic.isCapturing)
        await waitUntil("the words are typed") { rig.field.text != "Hi. " }
        XCTAssertEqual(rig.field.text, "Hi. " + typed)
        XCTAssertEqual(rig.status, "Typed")
        XCTAssertFalse(pausedFileExists, "written up, so the copy is gone")
        await pause(0.8)
        XCTAssertEqual(rig.field.text, "Hi. " + typed, "typed once only")
        app.importKeyboardDictations()
        XCTAssertEqual(app.history.count, before + 1, "one write-up for the whole dictation")
        XCTAssertGreaterThan(app.history.first?.durationSec ?? 0, firstPart + 0.3, "the recording holds what was said before and after")

        // 4. Closing the keyboard with nothing going on changes nothing.
        rig.hide()
        XCTAssertNil(KeyboardViewController.paused)
        rig.show()
        await pause(0.7)
        XCTAssertFalse(mic.isCapturing, "the microphone never comes on without a dictation to carry on")
        XCTAssertEqual(rig.field.text, "Hi. " + typed)
    }

    func testCancelAfterCarryingOnThrowsEverythingAway() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let gemini = CountingGemini(SlowGemini(seconds: 0.3))
        let rig = makeRig(mic, gemini: gemini)
        defer { close(rig) }

        rig.tapMic()
        await pause(0.8)
        rig.hide()
        rig.show()
        await waitUntil("listening carries on") { mic.isCapturing }
        rig.keyboard.cancelButton.sendActions(for: .touchUpInside)
        XCTAssertFalse(mic.isCapturing)
        await pause(0.7)
        XCTAssertEqual(rig.field.text, "")
        XCTAssertEqual(gemini.calls, 0, "nothing is sent, the earlier part included")
        XCTAssertNil(Bridge.readLast())
        XCTAssertFalse(pausedFileExists)

        // A tap on the mic in the moment before the keyboard carries on by itself carries on too.
        rig.tapMic()
        await pause(0.8)
        rig.hide()
        let firstPart = KeyboardViewController.paused?.carried.seconds ?? 0
        rig.show()
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
        XCTAssertNil(KeyboardViewController.paused)
        await pause(0.8)
        XCTAssertTrue(mic.isCapturing, "and the keyboard does not start a second time or stop it")
        rig.tapMic()
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed)
        AppModel.shared.importKeyboardDictations()
        XCTAssertGreaterThan(AppModel.shared.history.first?.durationSec ?? 0, firstPart + 0.3)
    }

    func testBackTooLateToCarryOnTheWordsAreTyped() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.4))
        defer { close(rig) }
        rig.field.text = "Hi. "

        rig.tapMic()
        await pause(0.8)
        rig.hide()
        // As if the keyboard had closed a minute and a half ago.
        KeyboardViewController.paused?.at = Date().addingTimeInterval(-90)
        rig.show()
        await waitUntil("what was said is being written up") { rig.status == "Writing…" }
        XCTAssertFalse(mic.isCapturing, "after a minute, the microphone does not come back on by itself")
        await waitUntil("the words are typed") { rig.field.text != "Hi. " }
        XCTAssertFalse(pausedFileExists)
        XCTAssertEqual(rig.field.text, "Hi. " + typed)
        XCTAssertEqual(rig.status, "Typed what you said before the keyboard closed.")
        XCTAssertFalse(rig.keyboard.undoButton.isHidden, "Undo is offered, as after any dictation")
        XCTAssertNil(KeyboardViewController.held)
        await pause(0.8)
        XCTAssertEqual(rig.field.text, "Hi. " + typed, "typed once only")
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "Hi. ")
    }

    func testStopWasTappedBeforeTheKeyboardClosed() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 1.5))
        defer { close(rig) }

        // 1. Written up while the keyboard is away, typed when it is back.
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        XCTAssertEqual(rig.status, "Writing…")
        rig.hide()
        XCTAssertNil(KeyboardViewController.paused, "there is nothing to carry on: stop was tapped")
        XCTAssertNotNil(KeyboardViewController.held)
        await waitUntil("the words are written up") { Bridge.readLast() != nil }
        await pause(0.3)
        XCTAssertEqual(rig.field.text, "", "nothing is typed while the keyboard is closed")
        rig.show()
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed)
        XCTAssertEqual(rig.status, "Typed what you said before the keyboard closed.")
        XCTAssertFalse(mic.isCapturing)

        // 2. Back before it is written: typed once, when it is ready.
        rig.field.text = ""
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        rig.hide()
        rig.show()
        XCTAssertEqual(rig.status, "Writing…", "back at once, the keyboard shows it is still writing")
        XCTAssertEqual(rig.field.text, "")
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed)
        await pause(0.8)
        XCTAssertEqual(rig.field.text, typed, "typed once only")
    }

    func testSomewhereElseTheWordsWaitUnderLast() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.3))
        defer { close(rig) }

        // 1. The keyboard comes back in a different text field with other text in it.
        rig.tapMic()
        await pause(0.8)
        rig.hide()
        let other = FakeTextField()
        other.text = "A message to someone else"
        rig.keyboard.proxyOverride = other
        rig.show()
        await waitUntil("the keyboard says where the words are") { rig.status.hasSuffix("is under Last.") }
        XCTAssertFalse(mic.isCapturing, "the microphone does not come on in a different place")
        XCTAssertEqual(other.text, "A message to someone else", "nothing is typed where it was not meant to go")
        XCTAssertEqual(rig.field.text, "")
        XCTAssertFalse(rig.keyboard.statusLabel.isHidden, "the note shows in place of word suggestions for the draft")
        XCTAssertFalse(rig.keyboard.lastButton.isHidden, "one tap on Last types it")
        rig.keyboard.lastButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(other.text, "A message to someone else" + typed)

        // 2. Back in the same field, but only after several minutes: the same.
        rig.keyboard.proxyOverride = rig.field
        rig.hide()
        rig.show()
        rig.tapMic()
        await pause(0.8)
        rig.hide()
        KeyboardViewController.paused?.at = Date().addingTimeInterval(-240)
        rig.show()
        await waitUntil("the keyboard says where the words are") { rig.status.hasSuffix("is under Last.") }
        XCTAssertFalse(mic.isCapturing)
        XCTAssertEqual(rig.field.text, "", "long after, the words are not typed without being asked for")
    }

    func testIfIOSEndedTheKeyboardTheSoundIsStillThere() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let gemini = CountingGemini(SlowGemini(seconds: 0.3))
        let rig = makeRig(mic, gemini: gemini)
        defer { close(rig) }

        // 1. The keyboard closes mid-dictation, and iOS ends it: only the file is left.
        rig.tapMic()
        await pause(0.8)
        rig.hide()
        XCTAssertTrue(pausedFileExists)
        // No write-up from an earlier test is still running in this process.
        await waitUntil("nothing else is being written up") { LocalDictation.writeUpsUnderWay == 0 }
        KeyboardViewController.paused = nil
        rig.show()
        await waitUntil("the keyboard says where the words are") { rig.status.hasSuffix("is under Last.") }
        XCTAssertFalse(mic.isCapturing)
        XCTAssertEqual(rig.field.text, "", "with no memory of where it was dictated, it is not typed without being asked for")
        XCTAssertEqual(Bridge.readLast()?.text, typed)
        XCTAssertFalse(pausedFileExists)
        rig.keyboard.lastButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, typed)
        let sent = gemini.calls
        XCTAssertGreaterThan(sent, 0)

        // 2. A recording left on disk for hours is thrown away unheard.
        rig.field.text = ""
        rig.hide()
        let old = Data(count: Int(WebAudioCapture.sampleRate) * 2)
        try old.write(to: KeyboardViewController.pausedFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)],
                                              ofItemAtPath: KeyboardViewController.pausedFile.path)
        rig.show()
        await pause(0.9)
        XCTAssertFalse(pausedFileExists)
        XCTAssertEqual(gemini.calls, sent, "nothing more is sent")
        XCTAssertEqual(rig.field.text, "")
    }

    func testLiveTextCarriesOnToo() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.6), live: true)
        defer { close(rig) }

        rig.tapMic()
        await waitUntil("words appear while listening") { (rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch at") }
        rig.hide()
        XCTAssertFalse(mic.isCapturing)
        await pause(0.5)
        XCTAssertEqual(rig.field.text, "", "the live text is not typed while the keyboard is closed")

        // Back: the earlier words are on show again at once, and new ones join them.
        rig.show()
        await waitUntil("listening carries on") { mic.isCapturing }
        XCTAssertFalse(rig.keyboard.livePanel.isHidden)
        XCTAssertTrue((rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch at"), rig.keyboard.liveLabel.text ?? "")
        XCTAssertEqual(connections, 2, "live text listens again from here on")
        let shownBefore = rig.keyboard.liveLabel.text ?? ""
        await waitUntil("new words join the earlier ones") { (rig.keyboard.liveLabel.text ?? "").count > shownBefore.count }
        XCTAssertTrue((rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch at"))

        rig.tapMic()
        await waitUntil("the tidied text is in") { rig.field.text == self.typed }
        XCTAssertTrue(rig.keyboard.livePanel.isHidden)
        XCTAssertEqual(rig.keyboard.rowsStack.alpha, 1, "and the keys are back")
    }

    func testAnInterruptedRecordingKeepsWhatWasSaid() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.4))
        defer { close(rig) }

        // Another app takes the microphone mid-sentence. The keyboard itself stays open.
        rig.tapMic()
        await pause(0.8)
        mic.interrupt()
        XCTAssertEqual(rig.status, "Writing…", "what was heard is written up, not thrown away")
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed)
        XCTAssertEqual(rig.status, LocalDictation.cutShortNote, "and the keyboard says why it stopped")
        XCTAssertNil(KeyboardViewController.held)

        // Interrupted before a word could be said: nothing to keep.
        rig.field.text = ""
        rig.tapMic()
        mic.interrupt()
        XCTAssertEqual(rig.status, "The recording was interrupted.")
        await pause(0.6)
        XCTAssertEqual(rig.field.text, "")

        // The next dictation says nothing about an interruption.
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.status, "Typed")
    }

    func testAWriteUpThatFailsIsReportedWhenTheKeyboardIsBack() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(overLimit: true))
        defer { close(rig) }

        rig.tapMic()
        await pause(0.8)
        rig.hide()
        KeyboardViewController.paused?.at = Date().addingTimeInterval(-90)
        rig.show()
        await waitUntil("the keyboard says it could not be written up") {
            rig.status.hasPrefix("What you said before the keyboard closed could not be written up.")
        }
        XCTAssertNil(Bridge.readLast())
        XCTAssertEqual(rig.field.text, "")
        XCTAssertNil(KeyboardViewController.held)
        // The keyboard is ready for the next dictation.
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
    }
}
