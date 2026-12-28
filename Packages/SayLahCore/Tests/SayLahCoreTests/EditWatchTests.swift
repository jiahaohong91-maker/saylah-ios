import XCTest
@testable import SayLahCore

/// Noticing the words a user corrects in the text field after a dictation.
final class EditWatchTests: XCTestCase {
    private let everyday: Set<String> = [
        "please", "meet", "at", "the", "lobby", "see", "you", "tomorrow", "can", "i", "am", "so", "sorry", "for",
        "being", "late", "tree", "three", "big", "huge", "pie", "say", "wall", "ow", "a", "to", "form", "from",
        "walk", "walked", "is", "it", "ma", "fun", "thanks", "ok", "okay", "we", "have", "lunch", "one", "there",
        "their", "hi", "and", "get", "my", "in", "on", "going", "now", "no", "yes", "with", "of", "will", "call",
        "hello", "boss", "bass", "here", "that", "very", "bring", "send", "sent", "car", "cars", "this", "week"
    ]

    private func verdict(_ heard: String, _ meant: String) -> EditWatch.Verdict {
        EditWatch.verdict(EditWatch.Fix(heard: heard, meant: meant)) { self.everyday.contains($0) }
    }

    private func fix(_ heard: String, _ meant: String) -> EditWatch.Fix { EditWatch.Fix(heard: heard, meant: meant) }

    // MARK: finding what was changed

    func testANameFixedInTheMiddle() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "Please meet Davy at the lobby. See you tomorrow. "))
        XCTAssertTrue(watch.fixes().isEmpty)
        XCTAssertTrue(watch.see("Please meet Davy at the lobby. See you tomorrow. "))
        XCTAssertFalse(watch.changed, "looking at unchanged text changes nothing")
        XCTAssertTrue(watch.see("Please meet Devi at the lobby. See you tomorrow."))
        XCTAssertTrue(watch.changed)
        XCTAssertEqual(watch.fixes(), [fix("Davy", "Devi")])
    }

    func testAWordRetypedLetterByLetter() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "Please meet Davy at the lobby. See you tomorrow."))
        // Backspace over the word, then type the right one, with a look after every key.
        for word in ["Dav", "Da", "D", "", "D", "De", "Dev", "Devi"] {
            XCTAssertTrue(watch.see("Please meet \(word) at the lobby. See you tomorrow."), word)
        }
        XCTAssertEqual(watch.fixes(), [fix("Davy", "Devi")])
        // Changed back again: nothing was corrected after all.
        watch.see("Please meet Davy at the lobby. See you tomorrow.")
        XCTAssertTrue(watch.fixes().isEmpty)
    }

    func testOnlyTheSentenceAroundTheCursorIsShown() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "I am going now. See you there, Yeti. Thanks for lunch."))
        // A keyboard often sees one sentence at a time.
        XCTAssertTrue(watch.see("See you there, Yati."))
        XCTAssertEqual(watch.fixes(), [fix("Yeti", "Yati")])
        XCTAssertTrue(watch.see("I am going now."))
        XCTAssertTrue(watch.see("Thanks for lunch."))
        XCTAssertEqual(watch.fixes(), [fix("Yeti", "Yati")], "the other sentences are as they were")
    }

    func testTheFirstAndLastWordOfASentence() throws {
        var first = try XCTUnwrap(EditWatch(typed: "Hi. Davy is here. Call me."))
        XCTAssertTrue(first.see("Devi is here."))
        XCTAssertEqual(first.fixes(), [fix("Davy", "Devi")])

        var last = try XCTUnwrap(EditWatch(typed: "see you Davy"))
        // The word at the very end, still being typed over.
        for word in ["Dav", "D", "De", "Devi"] { last.see("see you \(word)") }
        XCTAssertEqual(last.fixes(), [fix("Davy", "Devi")])

        var whole = try XCTUnwrap(EditWatch(typed: "Davy "))
        XCTAssertTrue(whole.see("Devi"))
        XCTAssertEqual(whole.fixes(), [fix("Davy", "Devi")], "a one-word dictation, retyped")
    }

    func testAWindowCutOffMidWordIsNotACorrection() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "Davy is at the lobby now."))
        XCTAssertTrue(watch.see("vy is at the lobby now."))
        XCTAssertTrue(watch.see("Davy is at the lob"))
        XCTAssertTrue(watch.fixes().isEmpty)
        XCTAssertFalse(watch.changed)
    }

    func testWordsAddedOrDeletedAreNotCorrections() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "I am sorry for being late"))
        XCTAssertTrue(watch.see("I am so sorry for being very late"))
        XCTAssertTrue(watch.fixes().isEmpty)
        XCTAssertTrue(watch.see("I am so sorry for late"))
        XCTAssertTrue(watch.fixes().isEmpty)
        // More text typed after the dictation, then a word of the dictation corrected.
        var more = try XCTUnwrap(EditWatch(typed: "Meet Davy at one. "))
        XCTAssertTrue(more.see("Meet Davy at one. I will bring lunch"))
        XCTAssertTrue(more.fixes().isEmpty)
        XCTAssertTrue(more.see("Meet Devi at one. I will bring lunch"))
        XCTAssertEqual(more.fixes(), [fix("Davy", "Devi")])
    }

    func testCapitalsAndPunctuationAloneAreNotCorrections() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "ok see you tomorrow"))
        XCTAssertTrue(watch.see("OK, see you tomorrow!"))
        XCTAssertTrue(watch.fixes().isEmpty)
    }

    func testTwoWordsThatWereOne() throws {
        var once = try XCTUnwrap(EditWatch(typed: "Pie say, I am late."))
        XCTAssertTrue(once.see("Paiseh, I am late."))
        XCTAssertEqual(once.fixes(), [fix("Pie say", "Paiseh")])

        // Corrected one word at a time, it is still one correction.
        var twice = try XCTUnwrap(EditWatch(typed: "Wall ow, I am late."))
        XCTAssertTrue(twice.see("Wa ow, I am late."))
        XCTAssertTrue(twice.see("Wa lao, I am late."))
        XCTAssertEqual(twice.fixes(), [fix("Wall ow", "Wa lao")])
    }

    func testChinese() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "我明天再来。"))
        XCTAssertTrue(watch.see("我明天在来。"))
        XCTAssertEqual(watch.fixes(), [fix("再", "在")])

        var mixed = try XCTUnwrap(EditWatch(typed: "That is so mar fan lah."))
        XCTAssertTrue(mixed.see("That is so 麻烦 lah."))
        XCTAssertEqual(mixed.fixes(), [fix("mar fan", "麻烦")])
    }

    func testTheTextBeforeTheDictationIsNotOurs() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "Davy will call you.", before: "Hello boss. "))
        XCTAssertTrue(watch.see("Hello bass. Davy will call you."))
        XCTAssertTrue(watch.fixes().isEmpty, "a change to what was typed by hand earlier is not a correction of the dictation")
        XCTAssertFalse(watch.changed)
        XCTAssertTrue(watch.see("Hello bass. Devi will call you."))
        XCTAssertEqual(watch.fixes(), [fix("Davy", "Devi")])
    }

    func testAnotherTextIsNotFollowed() throws {
        var watch = try XCTUnwrap(EditWatch(typed: "Please meet Davy at the lobby."))
        XCTAssertFalse(watch.see("Something else entirely, typed in another chat"))
        XCTAssertFalse(watch.see("the"))
        XCTAssertFalse(watch.see(""))
        XCTAssertTrue(watch.fixes().isEmpty)
        XCTAssertNil(EditWatch(typed: "   "))
        XCTAssertNil(EditWatch(typed: Array(repeating: "word", count: EditWatch.longestWords + 1).joined(separator: " ")))
    }

    // MARK: misheard, or reworded?

    func testNamesAndSinglishAreLearnedAtOnce() {
        XCTAssertEqual(verdict("Davy", "Devi"), .learn)
        XCTAssertEqual(verdict("Yeti", "Yati"), .learn)
        XCTAssertEqual(verdict("Pie say", "Paiseh"), .learn)
        XCTAssertEqual(verdict("Wall ow", "Wa lao"), .learn)
        XCTAssertEqual(verdict("a la mark", "Alamak"), .learn)
        XCTAssertEqual(verdict("Kokkoh", "Kor Kor"), .learn)
        XCTAssertEqual(verdict("mar fan", "麻烦"), .learn)
    }

    func testEverydayWordsAreLearnedOnlyIfItKeepsHappening() {
        XCTAssertEqual(verdict("tree", "three"), .ifRepeated)
        XCTAssertEqual(verdict("form", "from"), .ifRepeated)
        XCTAssertEqual(verdict("ma fun", "麻烦"), .ifRepeated)
        XCTAssertEqual(verdict("再", "在"), .ifRepeated)
    }

    func testRewordingIsNotLearned() {
        XCTAssertEqual(verdict("big", "huge"), .no)
        XCTAssertEqual(verdict("meet", "see"), .no)
        XCTAssertEqual(verdict("tomorrow", "this week"), .no)
        XCTAssertEqual(verdict("expensive", "exorbitant"), .no)
        // Grammar, figures, capitals.
        XCTAssertEqual(verdict("walk", "walked"), .no)
        XCTAssertEqual(verdict("cars", "car"), .no)
        XCTAssertEqual(verdict("15", "50"), .no)
        XCTAssertEqual(verdict("ok", "OK"), .no)
    }

    func testSoundingAlike() {
        XCTAssertEqual(EditWatch.skeleton("Pie say"), EditWatch.skeleton("paiseh"))
        XCTAssertTrue(EditWatch.soundAlike("Davy", "Devi"))
        XCTAssertFalse(EditWatch.soundAlike("big", "huge"))
        XCTAssertEqual(EditWatch.distance("kitten", "sitting"), 3)
    }
}
