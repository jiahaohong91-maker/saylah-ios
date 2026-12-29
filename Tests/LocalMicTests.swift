import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// Stands in for the microphone inside the keyboard: a steady tone.
@MainActor
final class FakeMicrophone: KeyboardAudioSource {
    var onReady: (() -> Void)?
    var onStarted: (() -> Void)?
    var onAudio: ((Data, Float) -> Void)?
    var onEnded: ((String) -> Void)?
    private(set) var isReady = true
    private(set) var isCapturing = false
    /// Set to make the recorder refuse to start, the way iOS might.
    var refuse = ""
    private(set) var attached = false
    private var timer: Timer?
    private var phase = 0.0

    func attach(to view: UIView) { attached = true }

    func start() {
        guard !isCapturing else { return }
        if !refuse.isEmpty {
            onEnded?(refuse)
            return
        }
        isCapturing = true
        onStarted?()
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.feed() }
        }
    }

    private func feed() {
        guard isCapturing else { return }
        var data = Data(capacity: 640)
        for _ in 0..<320 {
            phase += 2 * Double.pi * 220 / 16_000
            var sample = Int16(sin(phase) * 6000).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        onAudio?(data, 0.2)
    }

    func stop() {
        guard isCapturing else { return }
        isCapturing = false
        timer?.invalidate()
        timer = nil
        onEnded?("stopped")
    }

    /// The recording ends by itself, as when another app takes the microphone.
    func interrupt() {
        guard isCapturing else { return }
        isCapturing = false
        timer?.invalidate()
        timer = nil
        onEnded?("interrupted: audio-session-interrupted")
    }
}

/// The mic button recording inside the keyboard, with no trip to the app.
@MainActor
final class LocalMicTests: XCTestCase {
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    func testMicRecordsInsideTheKeyboard() async throws {
        XCTAssertTrue(TestSupport.fake, "these tests need the stand-in Gemini reply (SAYLAH_FAKE=1 in the test settings)")
        guard TestSupport.fake else { return }

        let app = AppModel.shared
        let mic = FakeMicrophone()
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
            keyboard.geminiOverride = GeminiClient(transport: FakeGeminiTransport(), base: "")
        }
        SayLah.Bridge.overrideDirectory = rig.folder
        defer {
            SayLah.Bridge.overrideDirectory = nil
            rig.close()
        }
        // The app shares what the keyboard needs: the switch, the key, the settings.
        app.finishSetupForTests()
        XCTAssertTrue(Bridge.readConfig().localMic, "recording inside the keyboard is on by default")
        XCTAssertEqual(Kit.read()?.key, "test-key", "the keyboard can read the key the app shared")
        app.importKeyboardDictations()
        let before = app.history.count
        // An earlier test may have left the app showing a message; start clean.
        app.dictation.clearError()

        // 1. One tap starts listening right in the keyboard. The app's microphone is never used.
        rig.tapMic()
        XCTAssertTrue(mic.attached)
        XCTAssertTrue(rig.status.hasPrefix("Listening 0:0"), "the keyboard shows it is listening, with a timer: \(rig.status)")
        XCTAssertFalse(Bridge.readState().isAlive, "the app was not needed")
        XCTAssertFalse(app.dictation.isBusy, "the app did not start recording")
        XCTAssertFalse(rig.keyboard.cancelButton.isHidden, "Cancel is offered while it listens")
        XCTAssertTrue(rig.keyboard.lastButton.isHidden)

        // 2. A second tap stops, the keyboard asks Gemini itself, and the text is typed.
        try await Task.sleep(nanoseconds: 1_100_000_000)
        rig.keyboard.poll()
        XCTAssertTrue(rig.status.hasPrefix("Listening 0:0") && rig.status != "Listening 0:00", "the timer counts up: \(rig.status)")
        XCTAssertFalse(rig.keyboard.meter.isHidden)
        XCTAssertGreaterThan(rig.keyboard.meter.litBars, 0, "the meter shows the microphone is hearing sound")
        rig.tapMic()
        XCTAssertEqual(rig.status, "Writing…")
        XCTAssertFalse(rig.keyboard.cancelButton.isHidden, "Cancel stays, to stop waiting if Gemini is slow")
        XCTAssertFalse(mic.isCapturing, "the microphone is off as soon as stop is tapped")
        await waitUntil("the text is typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text.trimmingCharacters(in: .whitespaces), FakeGeminiTransport.finalText)
        XCTAssertEqual(rig.status, "Typed")

        // 3. Undo takes it back, and Last types it again.
        XCTAssertTrue(rig.keyboard.lastButton.isHidden, "Undo comes first")
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "")
        XCTAssertFalse(rig.keyboard.lastButton.isHidden, "the last dictation can be typed again")
        XCTAssertEqual(Bridge.readLast()?.exact, FakeGeminiTransport.transcript)
        rig.keyboard.lastButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text.trimmingCharacters(in: .whitespaces), FakeGeminiTransport.finalText)

        // 4. The dictation reaches the app's History the next time the app looks.
        app.importKeyboardDictations()
        XCTAssertEqual(app.history.count, before + 1)
        XCTAssertEqual(app.history.first?.finalText, FakeGeminiTransport.finalText)
        XCTAssertEqual(app.history.first?.source, "keyboard")
        app.importKeyboardDictations()
        XCTAssertEqual(app.history.count, before + 1, "nothing is added twice")
        XCTAssertEqual(app.history.first?.model, "gemini-3.8-flash", "smart model order starts on the most accurate model")

        // 5. Correcting what was heard teaches SayLah from the recording itself.
        let id = try XCTUnwrap(app.history.first?.id)
        XCTAssertTrue(app.canLearn(from: id), "the sound of a short dictation is kept for a while")
        XCTAssertFalse(app.teach(entryID: id, exactWords: FakeGeminiTransport.transcript), "unchanged words teach nothing")
        let corrected = FakeGeminiTransport.transcript.replacingOccurrences(of: "Davy", with: "Devi")
        XCTAssertTrue(app.teach(entryID: id, exactWords: corrected))
        let sample = app.samples.first { $0.id == "fix-" + id }
        XCTAssertEqual(sample?.text, corrected)
        XCTAssertEqual(sample?.learned, true)
        XCTAssertTrue(Kit.readSamples().contains { $0.text == corrected }, "the keyboard gets the new sample for its next dictation")
        app.deleteSample("fix-" + id)
        app.deleteHistory(id)
    }

    func testCancelThrowsTheRecordingAway() async throws {
        let mic = FakeMicrophone()
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
        }
        defer { rig.close() }
        var config = Bridge.Config()
        config.ready = true
        config.hasKey = true
        config.localMic = true
        Bridge.writeConfig(config)

        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
        try await Task.sleep(nanoseconds: 600_000_000)
        rig.keyboard.cancelButton.sendActions(for: .touchUpInside)
        XCTAssertFalse(mic.isCapturing, "the microphone stops at once")
        XCTAssertEqual(rig.status, "Cancelled")
        XCTAssertTrue(rig.keyboard.cancelButton.isHidden)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(rig.field.text, "", "nothing is typed")
        XCTAssertTrue(Kit.drain().isEmpty, "and nothing was sent or kept")
    }

    func testDismissingTheKeyboardStopsTheMicrophone() async throws {
        let mic = FakeMicrophone()
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
        }
        defer { rig.close() }
        var config = Bridge.Config()
        config.ready = true
        config.hasKey = true
        config.localMic = true
        Bridge.writeConfig(config)

        rig.tapMic()
        XCTAssertTrue(mic.isCapturing)
        rig.hide()
        XCTAssertFalse(mic.isCapturing, "nothing is recorded once the keyboard is out of sight")
        XCTAssertNil(KeyboardViewController.paused, "a recording too short to hold any words is dropped")
        XCTAssertNil(KeyboardViewController.held)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(rig.field.text, "", "and nothing is sent or typed")
        XCTAssertTrue(Kit.drain().isEmpty)
    }

    func testMicFallsBackToTheAppWhenRecordingIsRefused() {
        let mic = FakeMicrophone()
        mic.refuse = "failed: NotAllowedError: The request is not allowed"
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
        }
        defer { rig.close() }
        var config = Bridge.Config()
        config.ready = true
        config.hasKey = true
        config.localMic = true
        Bridge.writeConfig(config)

        rig.tapMic()
        XCTAssertTrue(rig.keyboard.localMicBroken, "the next tap opens the app instead")
        XCTAssertTrue(rig.status.contains("Open the SayLah app once to allow it"), "the keyboard says what to do: \(rig.status)")
        XCTAssertFalse(mic.isCapturing)
    }

    func testSwitchedOffMeansTheKeyboardNeverRecords() {
        let mic = FakeMicrophone()
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
        }
        defer { rig.close() }
        var config = Bridge.Config()
        config.ready = true
        config.hasKey = true
        config.localMic = false
        Bridge.writeConfig(config)
        rig.keyboard.viewWillAppear(false)
        XCTAssertFalse(mic.attached, "with the setting off, the recorder is never even created")

        // Switched on, the same moment gets the recorder ready for the first tap.
        config.localMic = true
        Bridge.writeConfig(config)
        rig.keyboard.viewWillAppear(false)
        XCTAssertTrue(mic.attached)
        XCTAssertFalse(mic.isCapturing, "getting ready does not start the microphone")
    }
}
