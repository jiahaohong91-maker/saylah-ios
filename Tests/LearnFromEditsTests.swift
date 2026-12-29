import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// A misheard word corrected in the text field, straight after a dictation,
/// is remembered for the dictations to come.
@MainActor
final class LearnFromEditsTests: XCTestCase {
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

    private func makeRig(_ mic: FakeMicrophone, learn: Bool = true) -> KeyboardRig {
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
            keyboard.geminiOverride = GeminiClient(transport: SlowGemini(seconds: 0.2), base: "")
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
            $0.learnFromFixes = learn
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
            $0.learnFromFixes = true
        }
        for c in app.corrections where c.meant == "Devi" || c.meant == "meat" { app.deleteCorrection(c.id) }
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

    /// "Tomorrow can meet at 3 or not? Davy will bring 宝贝 along. "
    private let typed = FakeGeminiTransport.finalText + " "

    private func dictate(_ rig: KeyboardRig, _ mic: FakeMicrophone) async {
        rig.field.text = ""
        rig.tapMic()
        await pause(0.8)
        rig.tapMic()
        await waitUntil("the words are typed") { rig.field.text == self.typed }
    }

    /// The user changes the text field by hand, and the app tells the keyboard.
    private func edit(_ rig: KeyboardRig, to text: String) async {
        rig.field.text = text
        rig.keyboard.textDidChange(nil)
        await pause(0.5)
    }

    func testAWordCorrectedInTheTextFieldIsRemembered() async throws {
        guard ready else { return }
        let app = AppModel.shared
        let mic = FakeMicrophone()
        let rig = makeRig(mic)
        defer { close(rig) }
        XCTAssertTrue(typed.contains("Davy"))

        // 1. Dictate, then correct the misheard name letter by letter, as a person would.
        await dictate(rig, mic)
        for name in ["Dav", "D", "De", "Devi"] {
            await edit(rig, to: typed.replacingOccurrences(of: "Davy", with: name))
        }
        XCTAssertTrue(Kit.learned().isEmpty, "nothing is settled while the message is still being edited")

        // 2. The message is sent: the text field empties, and the correction is remembered.
        await edit(rig, to: "")
        await waitUntil("the correction is remembered") { !Kit.learned().isEmpty }
        XCTAssertEqual(Kit.learned().map { $0.heard }, ["Davy"])
        XCTAssertEqual(Kit.learned().map { $0.meant }, ["Devi"])
        XCTAssertEqual(Kit.learned().first?.always, false, "a hint for Gemini, not a blind replacement")
        XCTAssertEqual(rig.status, "Learned “Devi” for “Davy”.")
        XCTAssertFalse(rig.keyboard.statusLabel.isHidden, "and the keyboard says so")

        // 3. The same correction again adds nothing.
        await dictate(rig, mic)
        await edit(rig, to: typed.replacingOccurrences(of: "Davy", with: "Devi"))
        await edit(rig, to: "")
        await pause(0.5)
        XCTAssertEqual(Kit.learned().count, 1)

        // 4. The app takes it into My words, and hands it back to the keyboard with the rest.
        app.importLearnedWords()
        XCTAssertTrue(Kit.learned().isEmpty)
        XCTAssertTrue(app.corrections.contains { $0.heard == "Davy" && $0.meant == "Devi" && !$0.always })
        XCTAssertTrue(Kit.read()?.corrections.contains { $0.meant == "Devi" } ?? false)
        XCTAssertTrue(SayLah.Bridge.readConfig().words.contains("Devi"), "the keyboard's typing help knows the word too")
    }

    func testRewordingTeachesNothing() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic)
        defer { close(rig) }

        // A different word altogether, words added, a word deleted, capitals changed.
        await dictate(rig, mic)
        await edit(rig, to: "tomorrow we can meet at 3 or not? Davy will carry 宝贝.")
        await edit(rig, to: "")
        await pause(0.5)
        XCTAssertTrue(Kit.learned().isEmpty)

        // Undo takes the dictation away: what is typed afterwards is not a correction of it.
        await dictate(rig, mic)
        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "")
        await edit(rig, to: typed.replacingOccurrences(of: "Davy", with: "Devi"))
        await edit(rig, to: "")
        await pause(0.5)
        XCTAssertTrue(Kit.learned().isEmpty)

        // Another message typed in the same place is not a correction either.
        await dictate(rig, mic)
        await edit(rig, to: "Devi says the lobby is closed today")
        await edit(rig, to: "")
        await pause(0.5)
        XCTAssertTrue(Kit.learned().isEmpty)
    }

    func testAnEverydayWordIsRememberedTheSecondTime() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic)
        defer { close(rig) }

        // "meet" and "meat" are both everyday words: once is a slip of the ear.
        await dictate(rig, mic)
        await edit(rig, to: typed.replacingOccurrences(of: "meet", with: "meat"))
        await edit(rig, to: "")
        await pause(0.5)
        XCTAssertTrue(Kit.learned().isEmpty)

        // The same correction a second time is a pattern.
        await dictate(rig, mic)
        await edit(rig, to: typed.replacingOccurrences(of: "meet", with: "meat"))
        await edit(rig, to: "")
        await waitUntil("the correction is remembered") { !Kit.learned().isEmpty }
        XCTAssertEqual(Kit.learned().first?.meant, "meat")
        XCTAssertEqual(Kit.learned().first?.heard, "meet")
    }

    func testSwitchedOffNothingIsFollowed() async throws {
        guard ready else { return }
        let mic = FakeMicrophone()
        let rig = makeRig(mic, learn: false)
        defer { close(rig) }

        await dictate(rig, mic)
        await edit(rig, to: typed.replacingOccurrences(of: "Davy", with: "Devi"))
        await edit(rig, to: "")
        await pause(0.5)
        XCTAssertTrue(Kit.learned().isEmpty, "with “Learn from my corrections” off, the keyboard does not look at the text field")
    }
}
