import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// Text and recordings never end up in the wrong place, and are never lost
/// without a word: the cases an outside review of the code found.
@MainActor
final class SafetyTests: XCTestCase {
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

    private func makeRig(_ mic: FakeMicrophone, gemini: HTTPTransport) -> KeyboardRig {
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
            keyboard.geminiOverride = GeminiClient(transport: gemini, base: "")
        }
        SayLah.Bridge.overrideDirectory = rig.folder
        let app = AppModel.shared
        app.finishSetupForTests()
        app.update {
            $0.keyboardMic = true
            $0.liveText = false
            $0.typeLiveFirst = false
            $0.rehear = true
            $0.onDevice = .off
        }
        app.dictation.clearError()
        rig.keyboard.loadConfig()
        return rig
    }

    private func close(_ rig: KeyboardRig) {
        let app = AppModel.shared
        app.update {
            $0.liveText = true
            $0.typeLiveFirst = true
            $0.rehear = false
            $0.onDevice = AppSettings().onDevice
        }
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
    private var pausedFileExists: Bool { FileManager.default.fileExists(atPath: KeyboardViewController.pausedFile.path) }

    // MARK: 1. Two empty text fields are not taken for the same place

    func testAnotherEmptyTextFieldDoesNotGetTheMicOrTheWords() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.3))
        defer { close(rig) }

        // 1. Dictating into an empty message box, the keyboard closes, and comes back in another empty one.
        rig.tapMic()
        await pause(0.8)
        rig.hide()
        let firstPart = KeyboardViewController.paused?.carried.seconds ?? 0
        let other = FakeTextField()
        rig.keyboard.proxyOverride = other
        rig.show()
        await waitUntil("the keyboard says it is paused") { rig.status == "Paused. Tap the mic to carry on." }
        await pause(0.6)
        XCTAssertFalse(mic.isCapturing, "the microphone does not come on by itself where it may be another chat")
        XCTAssertEqual(other.text, "")
        XCTAssertNotNil(KeyboardViewController.paused, "the recording waits")

        // 2. A tap on the mic says this is the place: it carries on, and both parts are typed here.
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
        await pause(0.8)
        rig.tapMic()
        await waitUntil("the words are typed") { !other.text.isEmpty }
        XCTAssertEqual(other.text, typed)
        app.importKeyboardDictations()
        XCTAssertGreaterThan(app.history.first?.durationSec ?? 0, firstPart + 0.3, "what was said before the keyboard closed is in it")

        // 3. With no tap, after a minute it is written up and waits under Last. Nothing is typed.
        other.text = ""
        rig.tapMic()
        await pause(0.8)
        rig.hide()
        let third = FakeTextField()
        rig.keyboard.proxyOverride = third
        rig.show()
        await waitUntil("the keyboard says it is paused") { rig.status == "Paused. Tap the mic to carry on." }
        KeyboardViewController.paused?.at = Date().addingTimeInterval(-70)
        await waitUntil("the keyboard says where the words are") { rig.status.hasSuffix("is under Last.") }
        XCTAssertEqual(third.text, "")
        XCTAssertFalse(mic.isCapturing)

        // 4. Stop was tapped, the keyboard closed while it wrote, and it is back in another empty field: the same.
        rig.keyboard.proxyOverride = rig.field
        rig.hide()
        rig.show()
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        rig.hide()
        let fourth = FakeTextField()
        rig.keyboard.proxyOverride = fourth
        rig.show()
        await waitUntil("the keyboard says where the words are") { rig.status.hasSuffix("is under Last.") }
        XCTAssertEqual(fourth.text, "", "nothing is typed into a text field that may be another chat")
        rig.keyboard.lastButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(fourth.text, typed, "one tap on Last types it")
    }

    // MARK: 2. Undo takes out the dictation and nothing else

    func testUndoLeavesTextAloneOnceItHasChanged() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.2))
        defer { close(rig) }
        rig.field.text = "Hi. "

        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        await waitUntil("the words are typed") { rig.field.text != "Hi. " }
        // Something is typed after the dictation, while Undo is still on offer.
        rig.type("ok")
        let now = rig.field.text
        XCTAssertTrue(now.hasPrefix("Hi. " + typed))
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, now, "Undo does not delete what it did not type")
        XCTAssertEqual(rig.status, "The text has changed since, so Undo left it alone.")

        // Untouched, Undo takes out exactly the dictation.
        rig.field.text = "Hi. "
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        await waitUntil("the words are typed") { rig.field.text != "Hi. " }
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "Hi. ")
    }

    // MARK: 3. A dictation made in the app is not typed into whatever opens next

    func testAnAppDictationIsTypedOnlyWhereItWasAskedFor() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.2))
        defer { close(rig) }
        rig.field.text = "Hi "
        let now = Date().timeIntervalSince1970

        // 1. Made in the app (a Shortcut, the Action button); the first text field opened afterwards is not where it goes.
        Bridge.writeLast(text: "see you at 3. ", exact: "see you at three")
        Bridge.writeResult(Bridge.Result(id: "from-the-app", text: "see you at 3. ", at: now))
        await waitUntil("the keyboard says a dictation is ready") { rig.status == "Your dictation is ready. Tap Last to type it here." }
        XCTAssertEqual(rig.field.text, "Hi ", "it is not typed unasked")
        XCTAssertFalse(rig.keyboard.lastButton.isHidden)
        rig.keyboard.lastButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "Hi see you at 3. ", "one tap types it")

        // 2. The keyboard was here, the app was opened to dictate, and the keyboard is back in the same text field: typed.
        rig.field.text = "Hi "
        await waitUntil("the keyboard knows where it is") { KeyboardViewController.placeNow?.before == "Hi " }
        rig.hide()
        Bridge.writeResult(Bridge.Result(id: "came-back", text: "on my way. ", at: Date().timeIntervalSince1970))
        rig.show()
        await waitUntil("the words are typed") { rig.field.text != "Hi " }
        XCTAssertEqual(rig.field.text, "Hi on my way. ")

        // 3. The same, but it comes back in a different text field: not typed.
        await waitUntil("the keyboard knows where it is") { KeyboardViewController.placeNow?.before == "Hi on my way. " }
        rig.hide()
        Bridge.writeResult(Bridge.Result(id: "elsewhere", text: "not for here. ", at: Date().timeIntervalSince1970))
        let other = FakeTextField()
        other.text = "Dear Sir, "
        rig.keyboard.proxyOverride = other
        rig.show()
        // Long enough for the keyboard to have decided (an earlier note may still be showing).
        await pause(1.2)
        XCTAssertEqual(other.text, "Dear Sir, ", "it is not typed into a different text field")
        XCTAssertEqual(rig.status, "Your dictation is ready. Tap Last to type it here.")
        XCTAssertEqual(rig.field.text, "Hi on my way. ")
    }

    // MARK: 4. A recording that is carried on survives a microphone that will not restart

    func testIfTheMicWillNotRestartWhatWasSaidIsStillTyped() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.3))
        defer { close(rig) }
        rig.field.text = "Hi. "

        rig.tapMic()
        await pause(0.8)
        rig.hide()
        XCTAssertNotNil(KeyboardViewController.paused)
        // Back in the same place, but this time the recorder refuses to start.
        mic.refuse = "failed: the recorder is busy"
        rig.show()
        await waitUntil("the words are typed") { rig.field.text != "Hi. " }
        XCTAssertEqual(rig.field.text, "Hi. " + typed, "the part already recorded is written up, not thrown away")
        XCTAssertEqual(rig.status, LocalDictation.cutShortNote)
        XCTAssertFalse(pausedFileExists)
        XCTAssertNil(KeyboardViewController.paused)

        // The keyboard closes again before the microphone is back: the recording goes back to waiting, whole.
        mic.refuse = ""
        rig.field.text = "Hi. "
        rig.tapMic()
        await pause(0.8)
        rig.hide()
        let kept = KeyboardViewController.paused?.carried.seconds ?? 0
        XCTAssertGreaterThan(kept, 0.4)
        rig.show()
        await waitUntil("listening carries on") { mic.isCapturing }
        rig.hide()
        XCTAssertGreaterThanOrEqual(KeyboardViewController.paused?.carried.seconds ?? 0, kept, "nothing of it is lost on the way")
        XCTAssertTrue(pausedFileExists)
    }

    // MARK: 5 and 6. A write-up is protected while it runs, and can be given up on

    func testAWriteUpKeepsACopyAndCanBeGivenUpOn() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 2.5))
        defer { close(rig) }

        // 1. While Gemini is asked, the recording is on disk, in case iOS ends the keyboard.
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        XCTAssertEqual(rig.status, "Writing…")
        XCTAssertTrue(pausedFileExists, "a copy is kept while it is written up")
        XCTAssertFalse(rig.keyboard.cancelButton.isHidden, "Cancel is there while it writes")

        // 2. Gemini is slow. Cancel stops the wait and frees the mic at once.
        rig.keyboard.cancelButton.sendActions(for: .touchUpInside)
        XCTAssertTrue(rig.status.hasPrefix("Stopped waiting."), rig.status)
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing, "the keyboard can be dictated into again straight away")
        rig.keyboard.cancelButton.sendActions(for: .touchUpInside)
        XCTAssertFalse(mic.isCapturing)

        // 3. The first one finishes after all: it is kept under Last and in History, and not typed.
        await waitUntil("the abandoned write-up finished") { Bridge.readLast() != nil }
        await pause(0.4)
        XCTAssertEqual(rig.field.text, "")
        XCTAssertEqual(Bridge.readLast()?.text, typed)
        XCTAssertFalse(pausedFileExists, "and the copy is gone once it is written up")

        // 4. Left to finish, the copy goes too.
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        XCTAssertTrue(pausedFileExists)
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertFalse(pausedFileExists)
    }

    // MARK: 7 and 8. Whisper

    func testSetToEveryDictationTheKeyboardHandsOverRatherThanUpload() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.2))
        defer { close(rig) }

        // Whisper is to hear everything, and it has not been shown to run in the keyboard.
        var asked: [String] = []
        rig.keyboard.openAppOverride = { path in
            asked.append(path)
            return true
        }
        var config = SayLah.Bridge.readConfig()
        config.soundStaysHere = true
        SayLah.Bridge.writeConfig(config)
        rig.keyboard.loadConfig()
        XCTAssertFalse(OnDevice.usableInKeyboard)
        rig.tapMic()
        XCTAssertFalse(mic.isCapturing, "the keyboard does not record what it could only send to Gemini")
        XCTAssertEqual(asked.count, 1, "it asks the app, where Whisper can run, to record instead")
        XCTAssertTrue(asked.first?.hasPrefix("dictate") ?? false, asked.first ?? "")
        await pause(0.5)
        XCTAssertEqual(rig.field.text, "")

        // With live text on, the words are heard as they are spoken, so there is something
        // to go on without the recording: the keyboard records where it is, and nobody is
        // sent into the app.
        AppModel.shared.update { $0.liveText = true }
        config = SayLah.Bridge.readConfig()
        config.soundStaysHere = true
        SayLah.Bridge.writeConfig(config)
        rig.keyboard.loadConfig()
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing, "with live text on, the mic key does not leave the app being typed in")
        XCTAssertEqual(asked.count, 1, "the app is not asked again")
        rig.keyboard.cancelButton.sendActions(for: .touchUpInside)
        XCTAssertFalse(mic.isCapturing)
        AppModel.shared.update { $0.liveText = false }
        config = SayLah.Bridge.readConfig()

        // Without that setting, the keyboard records as usual.
        config.soundStaysHere = false
        SayLah.Bridge.writeConfig(config)
        rig.keyboard.loadConfig()
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
    }

    // MARK: 11. Delete all my data reaches the keyboard

    func testDeleteAllMyDataEmptiesTheKeyboardsOwnLists() async throws {
        let rig = KeyboardRig()
        defer { rig.close() }
        let defaults = rig.keyboard.defaults
        defaults.set(["teh": 1], forKey: "undoneCorrections")
        defaults.set(["recieve"], forKey: "keptWords")
        defaults.set(["ni": "你"], forKey: "pinyinLearned")
        defaults.set(["tree\u{2192}three": 1], forKey: "correctionsSeen")

        // An ordinary load changes nothing.
        rig.keyboard.loadConfig()
        XCTAssertNotNil(defaults.object(forKey: "keptWords"))

        // The app was wiped: the keyboard forgets too, the next time it loads.
        var config = Bridge.readConfig()
        config.wipedAt = Date().timeIntervalSince1970
        Bridge.writeConfig(config)
        rig.keyboard.loadConfig()
        for key in ["undoneCorrections", "keptWords", "pinyinLearned", "correctionsSeen"] {
            XCTAssertNil(defaults.object(forKey: key), key)
        }
        // And only once: what is learned afterwards stays.
        defaults.set(["again"], forKey: "keptWords")
        rig.keyboard.loadConfig()
        XCTAssertNotNil(defaults.object(forKey: "keptWords"))
    }

    // MARK: the smaller ones

    func testATouchThatSlidesOffTheMicLeavesNothingRecording() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, gemini: SlowGemini(seconds: 0.2))
        defer { close(rig) }

        rig.keyboard.micButton.sendActions(for: .touchDown)
        XCTAssertTrue(mic.isCapturing, "hold to talk starts on the press")
        rig.keyboard.micButton.sendActions(for: .touchUpOutside)
        XCTAssertFalse(mic.isCapturing, "a finger that slid off did not tap: nothing is left recording")
        XCTAssertEqual(rig.status, "Cancelled")
        await pause(0.5)
        XCTAssertEqual(rig.field.text, "")

        // An ordinary tap still starts and stops.
        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
        await pause(0.8)
        rig.tapMic()
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
    }

    func testDeleteUndoesACorrectionMadeByAComma() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.type("recieve")
        rig.tap(.numbers)
        rig.tap(.char(","))
        XCTAssertEqual(rig.field.text, "Receive,", "a comma ends the word, so it is corrected")
        rig.tap(.backspace)
        XCTAssertEqual(rig.field.text, "Recieve", "delete straight afterwards puts back what was typed, as it does after a space")
    }

    func testTheKeyboardIsLowerOnItsSide() {
        XCTAssertEqual(KeyboardViewController.height(forScreen: CGSize(width: 440, height: 956)), 266)
        XCTAssertLessThan(KeyboardViewController.height(forScreen: CGSize(width: 956, height: 440)), 200)
    }

    func testTheKeyboardInboxHoldsNoMoreSoundsThanTheAppKeeps() throws {
        let rig = KeyboardRig()
        defer { rig.close() }
        for i in 0..<(Kit.soundsKept + 5) {
            Kit.post(HistoryEntry(style: .neutral, level: .clean, transcript: "t\(i)", finalText: "f\(i)", durationSec: 1,
                                  model: "m", samplesUsed: 0, truncated: false, source: "keyboard"),
                     wav: Data(count: 64))
        }
        let waiting = Kit.drain()
        XCTAssertEqual(waiting.count, Kit.soundsKept + 5, "every text is kept")
        XCTAssertEqual(waiting.filter { $0.wav != nil }.count, Kit.soundsKept, "but only the newest sounds")
    }
}
