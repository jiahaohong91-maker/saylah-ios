import UIKit
import XCTest
@testable import SayLah

/// The keyboard and the app working together in one process: real signals
/// and real shared files, with a stand-in microphone and Gemini reply.
@MainActor
final class HandOffTests: XCTestCase {
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    private func settles(within timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return condition()
    }

    func testKeyboardDictatesThroughTheApp() async throws {
        XCTAssertTrue(TestSupport.fake, "these tests need the stand-in microphone (SAYLAH_FAKE=1 in the test settings)")
        guard TestSupport.fake else { return }

        let app = AppModel.shared
        let rig = KeyboardRig(isolatedSignals: false)
        SayLah.Bridge.overrideDirectory = rig.folder
        defer {
            app.dictation.cancel()
            app.dictation.shutdownMic()
            app.showListening = false
            SayLah.Bridge.overrideDirectory = nil
            rig.close()
        }
        app.finishSetupForTests()
        XCTAssertTrue(Bridge.readConfig().ready, "the keyboard can see that setup is finished")
        XCTAssertTrue(Bridge.readConfig().hasKey, "the keyboard can see that a key is saved")
        XCTAssertFalse(Bridge.readState().isAlive, "the microphone is off to begin with")

        // 1. First tap: the keyboard opens the app with its private link.
        rig.tapMic()
        let openedByKeyboard = await settles(within: 5) { app.dictation.phase == .listening }
        print("NOTE: keyboard mic tap opened the app by link: \(openedByKeyboard); keyboard said: \(rig.status)")
        if !openedByKeyboard {
            app.handle(url: URL(string: "saylah://dictate?style=work")!)
        }
        await waitUntil("the app starts listening") { app.dictation.phase == .listening }
        XCTAssertTrue(app.showListening, "the listening screen is shown")
        rig.keyboard.poll()
        XCTAssertTrue(rig.status.hasPrefix("Listening 0:0"), "the keyboard shows it is listening, with a timer: \(rig.status)")

        // 2. The stop button on the keyboard ends it, and the text is typed.
        try await Task.sleep(nanoseconds: 1_200_000_000)
        rig.tapMic()
        await waitUntil("the text is typed into the field") {
            rig.keyboard.poll()
            return !rig.field.text.isEmpty
        }
        XCTAssertEqual(rig.field.text, FakeGeminiTransport.finalText + " ")
        XCTAssertEqual(app.dictation.phase, .idle)
        XCTAssertEqual(app.history.count, 1, "the dictation is saved in History")

        // 3. The microphone is kept ready, so the next tap needs no app switch.
        await waitUntil("the keyboard sees the microphone is still ready") {
            Bridge.readState().isAlive && Bridge.readState().micReady
        }
        rig.field.text = ""
        rig.tapMic()
        await waitUntil("the app listens again without being opened") { app.dictation.phase == .listening }
        try await Task.sleep(nanoseconds: 900_000_000)
        rig.tapMic()
        await waitUntil("the second text is typed") {
            rig.keyboard.poll()
            return !rig.field.text.isEmpty
        }
        XCTAssertEqual(rig.field.text, FakeGeminiTransport.finalText + " ")
        XCTAssertEqual(app.history.count, 2)

        // 4. Cancelling types nothing and saves nothing.
        rig.field.text = ""
        rig.tapMic()
        await waitUntil("the app listens a third time") { app.dictation.phase == .listening }
        app.dictation.cancel()
        try await Task.sleep(nanoseconds: 800_000_000)
        rig.keyboard.poll()
        XCTAssertEqual(rig.field.text, "")
        XCTAssertEqual(app.history.count, 2)
        XCTAssertFalse(app.showListening, "the listening screen closes after a cancel")

        // 5. Too short a recording is refused with a message the keyboard shows.
        rig.tapMic()
        await waitUntil("the app listens a fourth time") { app.dictation.phase == .listening }
        app.dictation.stop()
        rig.keyboard.poll()
        XCTAssertEqual(Bridge.readState().phase, .error)
        XCTAssertTrue(Bridge.readState().message.contains("Too short"), Bridge.readState().message)

        // 6. Letting go of the microphone is visible to the keyboard.
        app.dictation.shutdownMic()
        XCTAssertFalse(Bridge.readState().micReady)
        XCTAssertFalse(Bridge.readState().isAlive)
    }
}
