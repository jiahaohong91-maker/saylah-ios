import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// A stand-in Gemini that takes its time over the recording but not over words,
/// as the real one can: hearing sound is the slow part.
/// Counts the requests that carried a recording.
final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var all = 0
    var sound: Int { lock.lock(); defer { lock.unlock() }; return count }
    /// Every request, with or without a recording.
    var requests: Int { lock.lock(); defer { lock.unlock() }; return all }
    func heardSound() { lock.lock(); count += 1; lock.unlock() }
    func asked() { lock.lock(); all += 1; lock.unlock() }
}

struct UnevenGemini: HTTPTransport {
    static let quickText = "Lunch at one."
    var tally: Tally?
    /// Seconds before the request that carries the recording is answered.
    var soundSeconds = 0.3
    /// The recording is never written up: every model times out.
    var soundFails = false
    /// Seconds before a request that carries only words is answered.
    var wordsSeconds = 0.2

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
        tally?.asked()
        if body.contains("inline_data") {
            tally?.heardSound()
            try? await Task.sleep(nanoseconds: UInt64(soundSeconds * 1_000_000_000))
            if soundFails { throw URLError(.timedOut) }
            return try await FakeGeminiTransport().send(request)
        }
        try? await Task.sleep(nanoseconds: UInt64(wordsSeconds * 1_000_000_000))
        let reply: [String: Any] = ["transcript": "lunch at one lah", "final": UnevenGemini.quickText]
        let text = String(data: try JSONSerialization.data(withJSONObject: reply, options: []), encoding: .utf8) ?? "{}"
        let answer: [String: Any] = ["candidates": [["content": ["parts": [["text": text]]], "finishReason": "STOP"]]]
        return (try JSONSerialization.data(withJSONObject: answer, options: []), 200)
    }
}

/// No signal until `online` is set, as in a lift or on a plane.
final class PatchyGemini: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var up = false
    var online: Bool {
        get { lock.lock(); defer { lock.unlock() }; return up }
        set { lock.lock(); up = newValue; lock.unlock() }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        try? await Task.sleep(nanoseconds: 150_000_000)
        if !online { throw URLError(.notConnectedToInternet) }
        return try await FakeGeminiTransport().send(request)
    }
}

/// The keyboard does not sit on "Writing…" while a slow model thinks.
@MainActor
final class SlowGeminiTests: XCTestCase {
    private func waitUntil(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    /// `quick`: how long the best model is waited for before the quick tidy is typed.
    /// `rehear` and `atOnce` are the two switches under Settings. Most tests here are about the
    /// second hearing, which is off as shipped; the last section is about what is shipped.
    private func makeRig(_ gemini: HTTPTransport, quick: Double = 0.9, live: Bool = true, rehear: Bool = true, atOnce: Bool = false,
                         tidyBy: TidyBy = .gemini) -> KeyboardRig {
        let rig = KeyboardRig { keyboard in
            keyboard.localMicAllowed = true
            keyboard.audioSourceOverride = FakeMicrophone()
            keyboard.geminiOverride = GeminiClient(transport: gemini, base: "")
            if live { keyboard.liveSocketOverride = { FakeLiveSocket() as LiveSocket } }
        }
        LocalDictation.quickSeconds = quick
        LocalDictation.slowSeconds = 2.0
        SayLah.Bridge.overrideDirectory = rig.folder
        let app = AppModel.shared
        app.finishSetupForTests()
        app.update {
            $0.keyboardMic = true
            $0.liveText = live
            $0.typeLiveFirst = atOnce
            $0.rehear = rehear
            $0.tidyBy = tidyBy
            $0.onDevice = .off
        }
        app.dictation.clearError()
        rig.keyboard.loadConfig()
        return rig
    }

    private func close(_ rig: KeyboardRig) {
        LocalDictation.quickSeconds = 0
        LocalDictation.slowSeconds = 8.0
        KeyboardViewController.swapWithinSeconds = 8.0
        LocalTidy.testOverride = nil
        let app = AppModel.shared
        app.update {
            $0.liveText = true
            $0.typeLiveFirst = true
            $0.rehear = false
            $0.tidyBy = .gemini
            $0.onDevice = AppSettings().onDevice
        }
        app.importKeyboardDictations()
        while let entry = app.history.first, entry.source == "keyboard" { app.deleteHistory(entry.id) }
        SayLah.Bridge.overrideDirectory = nil
        rig.close()
    }

    private var ready: Bool {
        XCTAssertTrue(TestSupport.fake, "these tests need the stand-in Gemini reply (SAYLAH_FAKE=1 in the test settings)")
        return TestSupport.fake
    }

    private let better = FakeGeminiTransport.finalText + " "
    private let quick = UnevenGemini.quickText + " "
    private let heard = "Lunch at one lah. "
    private var outcomes: [String] { Bridge.readOutcomes().map { $0.what } }

    private func speak(_ rig: KeyboardRig) async {
        rig.tapMic()
        await waitUntil("words appear while listening") { (rig.keyboard.liveLabel.text ?? "").hasPrefix("Lunch at") }
        rig.tapMic()
    }

    func testAQuickAnswerIsTypedAndThatIsAll() async throws {
        guard ready else { return }
        let rig = makeRig(UnevenGemini(soundSeconds: 0.3))
        defer { close(rig) }

        await speak(rig)
        await waitUntil("the words are typed") { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, better, "the best model answered in time, so its text is the first and only thing typed")
        XCTAssertTrue(outcomes.last?.hasPrefix("Tidied text typed after") ?? false, outcomes.last ?? "nothing noted")
        // The quick tidy, ready a moment later, is not typed on top.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(rig.field.text, better)
        XCTAssertFalse(outcomes.contains { $0.contains("quick tidy") }, "\(outcomes)")
    }

    func testWhenTheBestModelIsSlowAQuickTidyIsTypedThenTheBetterTextTakesItsPlace() async throws {
        guard ready else { return }
        let rig = makeRig(UnevenGemini(soundSeconds: 3.0))
        defer { close(rig) }

        await speak(rig)
        XCTAssertEqual(rig.status, "Writing…")
        await waitUntil("something is typed", timeout: 2.5) { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, quick, "tidied words, not the live text as heard")
        XCTAssertEqual(rig.status, "Typed. Checking the recording…")
        XCTAssertTrue(rig.keyboard.cancelButton.isHidden, "there is no wait left to cancel")
        await waitUntil("the better text takes its place") { rig.field.text == self.better }
        XCTAssertEqual(outcomes.last, "The quick tidy was swapped for the better text.")
        XCTAssertEqual(Bridge.readLast()?.text, better)
    }

    func testAQuickTidyThatWasSentOrEditedIsLeftAloneWithoutAWord() async throws {
        guard ready else { return }
        let rig = makeRig(UnevenGemini(soundSeconds: 3.0))
        defer { close(rig) }

        // Sent: the message box is empty again when the better text arrives.
        await speak(rig)
        await waitUntil("the quick tidy is typed", timeout: 2.5) { rig.field.text == self.quick }
        rig.field.text = ""
        await waitUntil("the better text arrives") { self.outcomes.last?.hasPrefix("The quick tidy stays") ?? false }
        XCTAssertEqual(rig.field.text, "", "nothing is typed into the next message")
        XCTAssertFalse(rig.status.contains("not put in"), rig.status)
        XCTAssertFalse(rig.status.contains("Kept your edit"), rig.status)
        XCTAssertEqual(Bridge.readLast()?.text, better, "the better text is still there under Last")

        // Edited: a key was pressed after it went in.
        await speak(rig)
        await waitUntil("the quick tidy is typed", timeout: 2.5) { rig.field.text == self.quick }
        rig.tap(.char("x"))
        let edited = rig.field.text
        let noted = outcomes.count
        await waitUntil("the better text arrives") { self.outcomes.count > noted && (self.outcomes.last?.hasPrefix("The quick tidy stays") ?? false) }
        XCTAssertEqual(rig.field.text, edited, "the edit is kept")
    }

    func testWhenTheRecordingCannotBeWrittenUpTheQuickTidyStays() async throws {
        guard ready else { return }
        let rig = makeRig(UnevenGemini(soundSeconds: 0.5, soundFails: true))
        defer { close(rig) }

        await speak(rig)
        await waitUntil("the quick tidy is typed", timeout: 2.5) { rig.field.text == self.quick }
        await waitUntil("the write-up gives up") { self.outcomes.last?.hasPrefix("Kept the quick tidy") ?? false }
        XCTAssertEqual(rig.field.text, quick)
        XCTAssertFalse(rig.status.contains("Kept the live text"), "it is proper text: no warning is called for. \(rig.status)")
        XCTAssertEqual(Bridge.readLast()?.text.trimmingCharacters(in: .whitespaces), UnevenGemini.quickText)
    }

    func testWhenGeminiDoesNotAnswerAtAllTheLiveTextIsTypedRatherThanWait() async throws {
        guard ready else { return }
        let rig = makeRig(UnevenGemini(soundSeconds: 4.5, wordsSeconds: 6))
        defer { close(rig) }

        await speak(rig)
        XCTAssertEqual(rig.status, "Writing…")
        try? await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(rig.field.text, "", "still within the wait")
        await waitUntil("the live text is typed", timeout: 2.5) { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, heard)
        XCTAssertEqual(rig.status, "Typed. Tidying…")
        XCTAssertTrue(outcomes.last?.hasPrefix("Gemini had not answered after") ?? false, outcomes.last ?? "")
        await waitUntil("the tidied text takes its place") { rig.field.text == self.better }
    }

    // MARK: the second hearing, with no wait for it

    func testWithTheSecondHearingOnTheTidiedWordsAreStillTypedWithoutWaitingForIt() async throws {
        guard ready else { return }
        let rig = makeRig(UnevenGemini(soundSeconds: 2.5), quick: 0)
        defer { close(rig) }

        await speak(rig)
        let stopped = Date()
        await waitUntil("the tidied words are typed", timeout: 2) { !rig.field.text.isEmpty }
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 1.5, "typed long before the recording is written up")
        XCTAssertEqual(rig.field.text, quick)
        await waitUntil("the second hearing takes its place") { rig.field.text == self.better }
        XCTAssertEqual(outcomes.last, "The quick tidy was swapped for the better text.")
    }

    func testABetterTextThatComesLateDoesNotChangeWhatIsBeingRead() async throws {
        guard ready else { return }
        let rig = makeRig(UnevenGemini(soundSeconds: 2.5), quick: 0)
        defer { close(rig) }
        KeyboardViewController.swapWithinSeconds = 1.0

        await speak(rig)
        await waitUntil("the tidied words are typed", timeout: 2) { rig.field.text == self.quick }
        await waitUntil("the better text arrives") { self.outcomes.last?.hasPrefix("The quick tidy stays: the better text came more than") ?? false }
        XCTAssertEqual(rig.field.text, quick, "untouched, but too long after: it is left as it is")
        XCTAssertEqual(Bridge.readLast()?.text, better, "and the better text is under Last")
    }

    // MARK: no signal at all

    func testWithNoSignalTheRecordingIsKeptAndOneTapSendsItAgain() async throws {
        guard ready else { return }
        let gemini = PatchyGemini()
        let rig = makeRig(gemini, live: false)
        defer { close(rig) }
        let last = rig.keyboard.lastButton

        // 1. No signal: nothing can be typed, and the keyboard says the recording is kept.
        rig.tapMic()
        try? await Task.sleep(nanoseconds: 800_000_000)
        rig.tapMic()
        await waitUntil("the keyboard says it is kept") { rig.status.contains("Your recording is kept: tap Retry") }
        XCTAssertEqual(rig.field.text, "")
        XCTAssertTrue(KeyboardViewController.hasUnsent)
        XCTAssertEqual(outcomes.last, "Nothing typed: Could not reach Gemini. Check your internet connection. Your recording is kept: tap Retry when you have signal.")
        await waitUntil("Retry is offered where Last would be", timeout: 9) { !last.isHidden && last.title(for: .normal) == "Retry" }

        // 2. Still no signal: Retry keeps it again.
        last.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.status, "Writing…")
        await waitUntil("it is kept again") { rig.status.contains("Your recording is kept") && KeyboardViewController.hasUnsent }
        XCTAssertEqual(rig.field.text, "")

        // 3. Signal is back: one tap and it is typed, and the button is Last again.
        gemini.online = true
        await waitUntil("Retry is offered", timeout: 9) { !last.isHidden && last.title(for: .normal) == "Retry" }
        last.sendActions(for: .touchUpInside)
        await waitUntil("the words are typed") { rig.field.text == self.better }
        XCTAssertFalse(KeyboardViewController.hasUnsent)
        XCTAssertEqual(last.title(for: .normal), "Last")
    }

    // MARK: as shipped: typed at the stop, tidied after, the recording not sent

    func testAsShippedTheWordsAreTypedTheInstantSpeechStopsAndTidiedAfter() async throws {
        guard ready else { return }
        XCTAssertTrue(AppSettings().typeLiveFirst)
        XCTAssertFalse(AppSettings().rehear)
        let tally = Tally()
        let rig = makeRig(UnevenGemini(tally: tally, soundSeconds: 0.3, wordsSeconds: 1.5), rehear: false, atOnce: true)
        defer { close(rig) }

        await speak(rig)
        // No request has been answered yet, and none is waited for.
        await waitUntil("the words on show are typed at once", timeout: 0.4) { rig.field.text.hasPrefix("Lunch at") }
        XCTAssertTrue(rig.keyboard.livePanel.isHidden, "the keys are back")
        XCTAssertTrue(rig.keyboard.cancelButton.isHidden, "there is nothing to wait for or cancel")
        // A moment later Google has settled the last words, and they are put right where they stand.
        await waitUntil("the settled words", timeout: 1) { rig.field.text == self.heard }
        XCTAssertEqual(rig.status, "Typed. Tidying…")
        // Then the tidied version takes their place.
        await waitUntil("the tidied version takes their place", timeout: 4) { rig.field.text == self.quick }
        XCTAssertEqual(outcomes.last, "Live text was typed, then swapped for the tidied text.")
        XCTAssertEqual(Bridge.readLast()?.text, quick)
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(tally.sound, 0, "the recording is not sent to be heard again")
        XCTAssertEqual(rig.field.text, quick, "and nothing changes the text afterwards")
    }

    func testAsShippedWithGeminiOutOfReachTheWordsAreTypedAllTheSame() async throws {
        guard ready else { return }
        let rig = makeRig(PatchyGemini(), rehear: false, atOnce: true)
        defer { close(rig) }

        await speak(rig)
        await waitUntil("the words on show are typed at once", timeout: 0.4) { rig.field.text.hasPrefix("Lunch at") }
        await waitUntil("the keyboard says they were not tidied") { rig.status.hasPrefix("Kept the live text.") }
        XCTAssertEqual(rig.field.text, heard)
        XCTAssertFalse(KeyboardViewController.hasUnsent, "the words are in the message: there is nothing to send again")
    }

    func testWithTypeAtOnceOffTheTidiedWordsAreTypedOnceAndTheRecordingIsNotSent() async throws {
        guard ready else { return }
        let tally = Tally()
        let rig = makeRig(UnevenGemini(tally: tally, soundSeconds: 5, wordsSeconds: 0.3), rehear: false, atOnce: false)
        defer { close(rig) }

        await speak(rig)
        XCTAssertEqual(rig.status, "Writing…")
        XCTAssertEqual(rig.field.text, "")
        await waitUntil("the tidied words are typed", timeout: 2.5) { !rig.field.text.isEmpty }
        XCTAssertEqual(rig.field.text, quick, "typed once, already tidied")
        XCTAssertTrue(outcomes.last?.hasPrefix("Tidied text typed after") ?? false, outcomes.last ?? "")
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(tally.sound, 0)
    }

    // MARK: tidying on this iPhone (Apple's model is stood in for: the simulator has none)

    func testSetToThisIPhoneOnlyTheWordsAreTidiedWithoutARequestToGemini() async throws {
        guard ready else { return }
        let tally = Tally()
        LocalTidy.testOverride = { instructions, prompt in
            XCTAssertTrue(instructions.contains("Reply with the tidied text only"))
            XCTAssertTrue(prompt.contains("Lunch at one lah"), prompt)
            try? await Task.sleep(nanoseconds: 300_000_000)
            return UnevenGemini.quickText
        }
        let rig = makeRig(UnevenGemini(tally: tally), rehear: false, atOnce: true, tidyBy: .phone)
        defer { close(rig) }

        await speak(rig)
        await waitUntil("the words on show are typed at once", timeout: 0.4) { rig.field.text.hasPrefix("Lunch at") }
        await waitUntil("the tidied version takes their place", timeout: 4) { rig.field.text == self.quick }
        XCTAssertTrue(outcomes.contains { $0.hasPrefix("The tidied text came") && $0.hasSuffix(WriteUp.onPhoneName) }, "\(outcomes)")
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(tally.requests, 0, "nothing was sent to Gemini to be tidied")
    }

    func testWhenTheIPhonesModelAnswersTheMessageInsteadOfTidyingItGeminiDoes() async throws {
        guard ready else { return }
        let tally = Tally()
        LocalTidy.testOverride = { _, _ in "Sure! I would be happy to join you for lunch at one o'clock, and I will bring everyone along." }
        let rig = makeRig(UnevenGemini(tally: tally, wordsSeconds: 0.3), rehear: false, atOnce: true, tidyBy: .phoneThenGemini)
        defer { close(rig) }

        await speak(rig)
        await waitUntil("Gemini's tidied version is typed", timeout: 5) { rig.field.text == self.quick }
        XCTAssertFalse(rig.field.text.contains("Sure"), "an answer to the message is never typed")
        XCTAssertGreaterThanOrEqual(tally.requests, 1)
        XCTAssertEqual(tally.sound, 0)
        XCTAssertTrue(outcomes.contains { $0.contains("The first choice did not do it: The model on this iPhone returned something other than the message tidied.") }, "\(outcomes)")
    }

    func testWithGeminiOutOfReachAndThisIPhoneSecondTheWordsAreStillTidied() async throws {
        guard ready else { return }
        LocalTidy.testOverride = { _, _ in UnevenGemini.quickText }
        let rig = makeRig(PatchyGemini(), rehear: false, atOnce: true, tidyBy: .geminiThenPhone)
        defer { close(rig) }

        await speak(rig)
        await waitUntil("the tidied version is typed", timeout: 5) { rig.field.text == self.quick }
        XCTAssertFalse(rig.status.hasPrefix("Kept the live text."), rig.status)
    }
}
