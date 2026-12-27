import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// A dictation the keyboard closes on, as when a chat is scrolled while
/// speaking: the microphone stops, but the words are kept and typed when the
/// keyboard is back.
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

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func makeRig(_ mic: FakeMicrophone, gemini: HTTPTransport, socket: FakeLiveSocket? = nil,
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
            $0.liveText = socket != nil
            $0.typeLiveFirst = socket != nil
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

    func testWhatWasSaidIsTypedWhenTheKeyboardComesBack() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.4))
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
        XCTAssertNotNil(KeyboardViewController.held, "what was said is being kept")

        // 2. It is written up while the keyboard is away, and nothing is typed into a keyboard nobody can see.
        await waitUntil("the words are written up") { Bridge.readLast() != nil }
        await pause(0.3)
        XCTAssertEqual(rig.field.text, "Hi. ", "nothing is typed while the keyboard is closed")
        XCTAssertEqual(Bridge.readLast()?.text, typed)

        // 3. Back in the same text field, the words are typed, with Undo.
        rig.show()
        await waitUntil("the words are typed") { rig.field.text != "Hi. " }
        XCTAssertEqual(rig.field.text, "Hi. " + typed)
        XCTAssertEqual(rig.status, "Typed what you said before the keyboard closed.")
        XCTAssertFalse(rig.keyboard.undoButton.isHidden, "Undo is offered, as after any dictation")
        XCTAssertNil(KeyboardViewController.held)
        await pause(0.8)
        XCTAssertEqual(rig.field.text, "Hi. " + typed, "typed once only")
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "Hi. ")

        // 4. It is in History like any other dictation.
        app.importKeyboardDictations()
        XCTAssertEqual(app.history.count, before + 1)
        XCTAssertEqual(app.history.first?.finalText, FakeGeminiTransport.finalText)

        // 5. The mic works as before: closing the keyboard again with nothing going on keeps nothing.
        rig.hide()
        XCTAssertNil(KeyboardViewController.held)
        rig.show()
        await pause(0.6)
        XCTAssertEqual(rig.field.text, "Hi. ")
    }

    func testComingBackBeforeItIsWrittenTypesItOnce() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 1.5))
        defer { close(rig) }

        rig.tapMic()
        await pause(0.8)
        rig.hide()
        rig.show()
        XCTAssertEqual(rig.status, "Writing…", "back at once, the keyboard shows it is still writing")
        XCTAssertFalse(mic.isCapturing, "and the microphone does not come back on by itself")
        XCTAssertEqual(rig.field.text, "")
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed)
        await pause(0.8)
        XCTAssertEqual(rig.field.text, typed, "typed once only")

        // Stop was already tapped when the keyboard closed: the same holds.
        rig.field.text = ""
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        XCTAssertEqual(rig.status, "Writing…")
        rig.hide()
        await waitUntil("the words are written up") { (Bridge.readLast()?.at ?? 0) > (KeyboardViewController.held?.at.timeIntervalSince1970 ?? .infinity) }
        XCTAssertEqual(rig.field.text, "")
        rig.show()
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed)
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
        await waitUntil("the words are written up") { Bridge.readLast() != nil }
        let other = FakeTextField()
        other.text = "A message to someone else"
        rig.keyboard.proxyOverride = other
        rig.show()
        await waitUntil("the keyboard says where the words are") { rig.status.hasSuffix("is under Last.") }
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
        let stamp = KeyboardViewController.held?.at ?? Date()
        await waitUntil("the words are written up") { (Bridge.readLast()?.at ?? 0) >= stamp.timeIntervalSince1970 }
        // As if the keyboard had closed four minutes ago, and the write-up had finished soon after.
        KeyboardViewController.held?.at = Date().addingTimeInterval(-240)
        rig.show()
        await waitUntil("the keyboard says where the words are") { rig.status.hasSuffix("is under Last.") }
        XCTAssertEqual(rig.field.text, "", "long after, the words are not typed without being asked for")
    }

    func testLiveTextIsNotTypedIntoAClosedKeyboard() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 2.4), socket: FakeLiveSocket())
        defer { close(rig) }

        // "Type the live text at once" is on, but there is no keyboard to type into.
        rig.tapMic()
        await waitUntil("words appear while listening") { (rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch at") }
        rig.hide()
        XCTAssertFalse(mic.isCapturing)
        // Long enough for the live text to settle, not for Gemini to answer.
        await pause(2.0)
        XCTAssertEqual(rig.field.text, "", "the live text is not typed while the keyboard is closed")
        rig.show()
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed, "the tidied text, once, with no live text before it")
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
        await waitUntil("Gemini has refused") { KeyboardViewController.held?.problem != nil }
        XCTAssertNil(Bridge.readLast())
        rig.show()
        XCTAssertTrue(rig.status.hasPrefix("What you said before the keyboard closed could not be written up."), rig.status)
        XCTAssertEqual(rig.field.text, "")
        XCTAssertNil(KeyboardViewController.held)
        // The keyboard is ready for the next dictation.
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
    }
}
