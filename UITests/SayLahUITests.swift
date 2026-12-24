import XCTest

/// Shared steps for the simulator walk-throughs. Every run starts from a
/// clean install with its own empty data folder.
class SayLahUITestCase: XCTestCase {
    var app: XCUIApplication!

    /// Subclasses turn this on to use the stand-in microphone and Gemini reply.
    var usesStandIns: Bool { false }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["SAYLAH_UITEST"] = "1"
        if usesStandIns { app.launchEnvironment["SAYLAH_FAKE"] = "1" }
        app.launch()
    }

    /// Keeps a picture of the screen with the test results.
    func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// True when anything on screen has a label containing `text`.
    func shows(_ text: String, timeout: TimeInterval = 10) -> Bool {
        let match = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        return match.waitForExistence(timeout: timeout)
    }

    /// Like `shows`, but also looks further down and back up the page.
    func finds(_ text: String) -> Bool {
        if shows(text, timeout: 6) { return true }
        app.swipeUp()
        if shows(text, timeout: 3) { return true }
        app.swipeDown()
        app.swipeDown()
        return shows(text, timeout: 3)
    }

    /// Scrolls down until the element can be tapped.
    func reach(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<5 {
            if target.waitForExistence(timeout: 3) && target.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(target.exists && target.isHittable, "could not reach \(target)", file: file, line: line)
    }

    func waitForLabel(_ target: XCUIElement, _ label: String, timeout: TimeInterval = 10) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: target)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    func tapSwitch(_ id: String) {
        let s = app.switches[id]
        reach(s)
        // Tap the control itself at the trailing edge; tapping the label does not
        // toggle it. A tap can land while the page is still settling, so check.
        for _ in 0..<3 {
            if (s.value as? String) == "1" { return }
            s.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            usleep(500_000)
        }
        XCTAssertEqual(s.value as? String, "1", "the \(id) switch turns on")
    }

    func openTab(_ name: String) {
        let tab = app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the \(name) tab exists")
        tab.tap()
    }

    func finishOnboarding(pictures: Bool = false) {
        let start = app.buttons["onboarding-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 30))
        if pictures { snap("01-welcome") }
        start.tap()

        let go = app.buttons["consent-continue"]
        XCTAssertTrue(go.waitForExistence(timeout: 10))
        XCTAssertFalse(go.isEnabled, "cannot continue before agreeing")
        tapSwitch("consent-adult")
        XCTAssertFalse(go.isEnabled, "both switches are needed")
        tapSwitch("consent-share")
        if pictures { snap("02-consent") }
        reach(go)
        XCTAssertTrue(go.isEnabled)
        go.tap()

        let skip = app.buttons["onboarding-skip-key"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10))
        if pictures { snap("03-key") }
        skip.tap()

        let done = app.buttons["onboarding-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        if pictures { snap("04-keyboard-steps") }
        reach(done)
        done.tap()
        XCTAssertTrue(app.buttons["home-mic"].waitForExistence(timeout: 10), "setup ends on the Home tab")
    }
}

/// A clean install with no Gemini key: setup, every tab, and the messages a
/// new user sees. Never records audio or calls Gemini.
final class SayLahUITests: SayLahUITestCase {
    func testFirstRunAndEveryTab() {
        finishOnboarding(pictures: true)
        XCTAssertTrue(shows("Add your Gemini API key"), "Home lists the missing key as a setup step")
        snap("05-home-new-user")

        openTab("Voice")
        XCTAssertTrue(app.navigationBars["Voice training"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["train-record"].exists)
        XCTAssertTrue(shows("Sentence 1 of"))

        openTab("History")
        XCTAssertTrue(shows("Nothing dictated yet."))
        XCTAssertTrue(app.buttons["history-start"].exists, "an empty History offers the next step")
        snap("06-history-empty")

        openTab("My words")
        let meant = app.textFields["words-meant"]
        XCTAssertTrue(meant.waitForExistence(timeout: 10))
        meant.tap()
        meant.typeText("Devi")
        app.buttons["words-add"].tap()
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
        XCTAssertTrue(shows("My words (1)"), "the new word is counted")
        XCTAssertTrue(app.staticTexts["Devi"].waitForExistence(timeout: 10), "the new word is listed")
        snap("07-my-words")

        openTab("Settings")
        XCTAssertTrue(element("settings-key").waitForExistence(timeout: 10), "Settings shows the key field")
        XCTAssertTrue(shows("Each person uses their own free key."))
    }

    func testDictatingWithoutAKeyExplainsWhy() {
        finishOnboarding()
        app.buttons["home-mic"].tap()
        XCTAssertTrue(shows("Add your Gemini API key in SayLah"))
        snap("08-no-key-message")
    }
}

/// Whole dictations from start to finish, using a stand-in microphone and a
/// canned Gemini reply (the simulator has neither).
final class SayLahDictationUITests: SayLahUITestCase {
    override var usesStandIns: Bool { true }

    private func dictateOnHome(seconds: UInt32 = 2, picture: String? = nil) {
        let mic = app.buttons["home-mic"]
        reach(mic)
        mic.tap()
        XCTAssertTrue(waitForLabel(mic, "Stop"), "the button turns into Stop while listening")
        sleep(seconds)
        if let picture = picture { snap(picture) }
        mic.tap()
    }

    func testDictateFixAWordTrainAndCheck() {
        finishOnboarding()
        XCTAssertFalse(shows("Add your Gemini API key", timeout: 2))
        snap("10-home")

        // Dictate on the Home tab.
        dictateOnHome(picture: "11-home-listening")
        XCTAssertTrue(finds("Davy will bring"), "the dictated text appears on Home")
        snap("12-home-result")

        // Fix a misheard name from History.
        openTab("History")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Davy will bring")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "History lists the dictation")
        snap("20-history")
        row.tap()
        let heard = app.textFields["fix-heard"]
        reach(heard)
        heard.tap()
        heard.typeText("Davy")
        let meant = app.textFields["fix-meant"]
        meant.tap()
        meant.typeText("Devi\n")
        tapSwitch("fix-always")
        snap("21-fix-a-word")
        let save = app.buttons["fix-save"]
        reach(save)
        save.tap()
        XCTAssertTrue(shows("Saved. SayLah also learned from the recording.", timeout: 5), "saving the fix is confirmed, and the recording is learned from")
        app.navigationBars["Dictation"].buttons["Done"].tap()
        XCTAssertTrue(shows("Devi will bring"), "the entry in History is corrected straight away")
        XCTAssertFalse(shows("Davy will bring", timeout: 1))
        snap("22-history-fixed")

        openTab("My words")
        XCTAssertTrue(shows("My words (1)"))
        XCTAssertTrue(app.staticTexts["Devi"].waitForExistence(timeout: 10))

        // The fix is applied to the next dictation by itself.
        openTab("Home")
        dictateOnHome(seconds: 1)
        XCTAssertTrue(finds("Devi will bring"), "the next dictation uses the corrected name")
        XCTAssertFalse(shows("Davy will bring", timeout: 1))

        // Record two practice sentences.
        openTab("Voice")
        let record = app.buttons["train-record"]
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        XCTAssertTrue(shows("1 recorded"), "the corrected dictation is already there as a voice sample")
        snap("30-voice")
        for n in 1...2 {
            record.tap()
            sleep(2)
            if n == 1 { snap("31-voice-recording") }
            record.tap()
            XCTAssertTrue(shows("\(n + 1) recorded"), "practice sentence \(n) is saved")
        }
        snap("32-voice-recorded")

        // Run the accuracy check on them.
        let check = app.buttons["Accuracy check"]
        reach(check)
        check.tap()
        let run = app.buttons["Run check"]
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        run.tap()
        XCTAssertTrue(shows("With your training", timeout: 40), "the check finishes with a result")
        XCTAssertTrue(finds("Sentence by sentence"))
        snap("33-accuracy-check")
        app.navigationBars.buttons.firstMatch.tap()

        openTab("Settings")
        XCTAssertTrue(element("settings-key").waitForExistence(timeout: 10))
        XCTAssertTrue(shows("Your key is stored in this iPhone's Keychain."))
        snap("40-settings")
        app.swipeUp()
        snap("41-settings-more")
        app.swipeUp()
        snap("42-settings-end")
    }

    /// What happens when the keyboard's microphone opens the app.
    func testOpenedByTheKeyboardLink() throws {
        finishOnboarding()
        let link = try XCTUnwrap(URL(string: "saylah://dictate?style=work"))
        XCUIDevice.shared.system.open(link)
        let done = app.buttons["listening-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 20), "the app opens straight into listening")
        XCTAssertTrue(shows("Listening"))
        sleep(2)
        snap("50-listening")
        done.tap()
        XCTAssertTrue(shows("Ready"), "it says the text is ready to be typed")
        XCTAssertTrue(shows("Davy will bring"))
        snap("51-ready")
        app.buttons["listening-close"].tap()
        XCTAssertTrue(app.buttons["home-mic"].waitForExistence(timeout: 10))
    }
}
