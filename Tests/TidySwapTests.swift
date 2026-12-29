import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// What gets typed is the tidied text. When the live text is typed first, it
/// either gives way to the tidied text or the keyboard says that it has not.
@MainActor
final class TidySwapTests: XCTestCase {
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    private func makeRig(_ mic: FakeMicrophone, typeAtOnce: Bool) -> KeyboardRig {
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = mic
            keyboard.geminiOverride = GeminiClient(transport: SlowGemini(seconds: 1.2), base: "")
            keyboard.liveSocketOverride = { FakeLiveSocket() as LiveSocket }
        }
        SayLah.Bridge.overrideDirectory = rig.folder
        let app = AppModel.shared
        app.finishSetupForTests()
        app.update {
            $0.keyboardMic = true
            $0.liveText = true
            $0.typeLiveFirst = typeAtOnce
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
    private var outcomes: [String] { Bridge.readOutcomes().map { $0.what } }

    /// Speaks until the live words show, then stops.
    private func speak(_ rig: KeyboardRig) async {
        rig.tapMic()
        await waitUntil("words appear while listening") { (rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch at") }
        rig.tapMic()
    }

    func testByDefaultTheTidiedTextIsWhatGetsTyped() async throws {
        guard ready else { return }
        XCTAssertFalse(AppSettings().typeLiveFirst, "a new install types the tidied text, not the live text first")
        let rig = makeRig(FakeMicrophone(), typeAtOnce: false)
        defer { close(rig) }

        await speak(rig)
        XCTAssertEqual(rig.status, "Writing…")
        XCTAssertEqual(rig.field.text, "", "the live text is shown on the keyboard, not typed")
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, typed, "the first thing typed is the tidied text")
        XCTAssertTrue(outcomes.last?.hasPrefix("Tidied text typed after") ?? false, outcomes.last ?? "nothing noted")
    }

    func testTheSwapIsNeverSkippedInSilence() async throws {
        guard ready else { return }
        let rig = makeRig(FakeMicrophone(), typeAtOnce: true)
        defer { close(rig) }

        // 1. The usual case: the live text goes in, then gives way to the tidied text.
        await speak(rig)
        await waitUntil("the live text is typed") { !rig.field.text.isEmpty }
        XCTAssertNotEqual(rig.field.text, typed)
        await waitUntil("the tidied text takes its place") { rig.field.text == self.typed }
        XCTAssertEqual(outcomes.last, "Live text was typed, then swapped for the tidied text.")

        // 2. The text was changed before the tidied text arrived: it is left alone, and the keyboard says so.
        rig.field.text = ""
        await speak(rig)
        await waitUntil("the live text is typed") { !rig.field.text.isEmpty }
        rig.field.text = "Something else was put here"
        await waitUntil("the keyboard says the tidied text was not put in") { rig.status.hasPrefix("The text changed, so the tidied text was not put in.") }
        XCTAssertEqual(rig.field.text, "Something else was put here")
        XCTAssertTrue(outcomes.last?.hasSuffix("the text before the cursor no longer matched.") ?? false, outcomes.last ?? "")
        XCTAssertFalse(rig.keyboard.statusLabel.isHidden, "the note is in view, not behind word suggestions")

        // 3. An app that shows the keyboard nothing of its text: the keyboard does not guess. One tap on Last swaps it in.
        rig.field.text = ""
        await speak(rig)
        await waitUntil("the live text is typed") { !rig.field.text.isEmpty }
        let live = rig.field.text
        rig.field.hidesText = true
        await waitUntil("the keyboard offers the swap") { rig.status == "Tap Last to swap in the tidied text." }
        XCTAssertEqual(rig.field.text, live, "nothing is deleted on a guess")
        XCTAssertTrue(outcomes.last?.hasSuffix("the app showed no text before the cursor.") ?? false, outcomes.last ?? "")
        rig.keyboard.lastButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, typed, "the live text gives way to the tidied text, once")
        XCTAssertEqual(outcomes.last, "The tidied text was swapped in by a tap on Last.")
    }

    func testFindingTheLiveTextBeforeTheCursor() {
        let early = "See how many shops need a courier, then how many can take one delivery. "
        XCTAssertEqual(early.count, 72)
        func length(_ before: String) -> Int? { KeyboardViewController.lengthOfEarlyText(early, in: before) }

        XCTAssertEqual(length(early), 72)
        XCTAssertEqual(length("Hi. " + early), 72, "text typed before it is not touched")
        XCTAssertEqual(length(String(early.suffix(30))), 72, "an app that shows only the end of a long text")
        // The app changed something inside it without changing its length, or by a character or two.
        XCTAssertEqual(length("Hi. " + early.replacingOccurrences(of: "courier,", with: "courier;")), 72)
        XCTAssertEqual(length("Hi. " + early.replacingOccurrences(of: "courier,", with: "courier ,")), 73)

        XCTAssertNil(length("Something else entirely was typed in here instead."), "another text")
        XCTAssertNil(length(early + "ok"), "something was typed after it")
        XCTAssertNil(length(String(early.dropLast(3))), "the end was deleted")
        XCTAssertNil(length(""))
        XCTAssertNil(length("Hi. " + early.replacingOccurrences(of: "See how many", with: "We will check which")), "rewritten from the start")
    }
}
