import UIKit
import XCTest

/// Presses the real keyboard's keys and checks what lands in the text field.
@MainActor
final class KeyboardTypingTests: XCTestCase {
    func testEnglishTyping() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.type("hi")
        XCTAssertEqual(rig.field.text, "Hi", "a new message starts with a capital letter")
        rig.tap(.space)
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Hi. ", "two spaces type a full stop")
        rig.type("ok")
        XCTAssertEqual(rig.field.text, "Hi. Ok", "a new sentence starts with a capital letter")
        rig.tap(.backspace)
        XCTAssertEqual(rig.field.text, "Hi. O")
        rig.tap(.enter)
        rig.type("a")
        XCTAssertEqual(rig.field.text, "Hi. O\nA", "a new line starts with a capital letter")
    }

    func testCapsLockNumbersAndSymbols() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.type("a")
        rig.tap(.shift)
        rig.tap(.shift)
        rig.type("bc")
        XCTAssertEqual(rig.field.text, "ABC", "two quick taps on shift lock capitals")
        rig.tap(.shift)
        rig.type("d")
        XCTAssertEqual(rig.field.text, "ABCd", "one more tap turns capitals off")
        rig.tap(.numbers)
        rig.type("12")
        rig.tap(.symbols)
        rig.type("#")
        rig.tap(.numbers)
        rig.type("?")
        XCTAssertEqual(rig.field.text, "ABCd12#?")
        rig.tap(.space)
        XCTAssertTrue(rig.has(.char("q")), "space goes back to the letters")
    }

    func testNoCapitalsWhereTheFieldSaysSo() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.field.autocapitalizationType = .none
        rig.keyboard.textDidChange(nil)
        rig.type("hi")
        XCTAssertEqual(rig.field.text, "hi")
    }

    func testChineseTyping() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.tap(.language)
        rig.type("nihao")
        XCTAssertEqual(rig.field.marked, "nihao", "the letters show inside the text, marked as unfinished, as on the Apple keyboard")
        XCTAssertEqual(rig.field.text, "nihao")
        XCTAssertEqual(rig.candidates.first, "你好", "the choices start at the left edge of the bar, with no pinyin in front")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "你好", "space takes the first choice, which replaces the letters")
        XCTAssertEqual(rig.field.marked, "")

        rig.type("womenxiawu")
        XCTAssertEqual(rig.candidates.first, "我们下午", "the first choice writes out the whole run of letters")
        rig.tapCandidate("我们")
        XCTAssertEqual(rig.field.marked, "xiawu", "after picking one word, the rest waits for the next choice")
        XCTAssertEqual(rig.field.text, "你好我们xiawu")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "你好我们下午")

        rig.type("jintiantianqihenhao")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "你好我们下午今天天气很好", "space takes a whole sentence in one go")
        for _ in 0..<6 { rig.tap(.backspace) }
        XCTAssertEqual(rig.field.text, "你好我们下午")

        rig.type("baobei")
        rig.tapCandidate("宝贝")
        rig.type("ok")
        rig.tap(.enter)
        XCTAssertEqual(rig.field.text, "你好我们下午宝贝ok", "return keeps the letters as typed")

        rig.type("ni")
        rig.tap(.backspace)
        XCTAssertEqual(rig.field.marked, "n", "delete removes a waiting letter first")
        rig.tap(.backspace)
        XCTAssertEqual(rig.field.text, "你好我们下午宝贝ok", "deleting the last waiting letter leaves nothing behind")
        XCTAssertEqual(rig.field.marked, "")
        rig.tap(.backspace)
        XCTAssertEqual(rig.field.text, "你好我们下午宝贝o")

        rig.tap(.numbers)
        rig.type("。")
        XCTAssertEqual(rig.field.text, "你好我们下午宝贝o。")

        rig.tap(.language)
        XCTAssertTrue(rig.has(.char("q")))
        rig.type("x")
        XCTAssertEqual(rig.field.text, "你好我们下午宝贝o。x", "back in English, letters type straight away")
    }

    func testChineseLettersWhenTheAppEndsTheWord() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.tap(.language)
        rig.type("ni")
        XCTAssertFalse(rig.candidates.isEmpty)
        // The user taps elsewhere in the text: the app keeps "ni" as plain letters.
        rig.field.endCompositionAsTheAppWould(thenAdd: " and more")
        rig.keyboard.textDidChange(nil)
        XCTAssertTrue(rig.candidates.isEmpty, "no words are offered for letters the app has already kept")
        rig.type("hao")
        XCTAssertEqual(rig.field.text, "ni and morehao", "the next word starts afresh at the cursor")
        XCTAssertEqual(rig.field.marked, "hao")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "ni and more好")

        // Switching to English, or the keyboard going away, keeps half-typed letters as typed.
        rig.type("wo")
        rig.tap(.language)
        XCTAssertEqual(rig.field.text, "ni and more好wo")
        XCTAssertEqual(rig.field.marked, "")
    }

    func testChineseDictionary() throws {
        let engine = try XCTUnwrap(PinyinEngine(), "the dictionary is bundled with the keyboard")
        func first(_ letters: String) -> String? { engine.candidates(for: letters).first?.word }
        XCTAssertEqual(first("nihao"), "你好")
        XCTAssertEqual(first("zhongguo"), "中国")
        XCTAssertEqual(first("xiexie"), "谢谢")
        XCTAssertEqual(first("mingtian"), "明天")
        XCTAssertEqual(first("laoban"), "老板")
        XCTAssertEqual(first("baobei"), "宝贝")
        XCTAssertEqual(engine.candidates(for: "womenxiawu").first, PinyinEngine.Candidate(word: "我们下午", consumed: 10))
        XCTAssertTrue(engine.candidates(for: "womenxiawu").contains(PinyinEngine.Candidate(word: "我们", consumed: 5)), "single words can still be picked")
        XCTAssertEqual(engine.sentence(for: "jintiantianqihenhao")?.candidate.word, "今天天气很好")
        XCTAssertEqual(engine.sentence(for: "zhegekehuhenzhongyao")?.candidate.word, "这个客户很重要")
        XCTAssertEqual(engine.sentence(for: "meiwenti")?.candidate.word, "没问题")
        XCTAssertEqual(engine.sentence(for: "womenxiaw")?.candidate.consumed, 8, "letters that are not yet a syllable are left for later")
        XCTAssertNil(engine.sentence(for: "zh"))
        engine.learn("nihao", "拟好")
        XCTAssertEqual(first("nihao"), "拟好", "a word the user picked is offered first next time")
        XCTAssertTrue(engine.candidates(for: "").isEmpty)
        XCTAssertTrue(engine.candidates(for: "qqqqzzzzvvvv").count <= 60, "nonsense letters are handled")
        let started = Date()
        for _ in 0..<50 { _ = engine.candidates(for: "zhonghuarenmingongheguo") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.0, "50 lookups of a long word take well under a keystroke each")
    }

    func testEnglishAutocorrectAndSuggestions() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.type("recieve")
        XCTAssertEqual(rig.field.text, "Recieve")
        XCTAssertEqual(rig.candidates.first, "\u{201C}Recieve\u{201D}", "the bar offers to keep the word as typed, got \(rig.candidates)")
        XCTAssertTrue(rig.candidates.contains("Receive"), "and shows the correction, got \(rig.candidates)")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Receive ", "a misspelt word is fixed on space")
        rig.tap(.backspace)
        XCTAssertEqual(rig.field.text, "Recieve", "delete straight afterwards puts back what was typed")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Recieve ", "and the word is left alone this time")

        rig.type("dont")
        rig.tap(.space)
        rig.type("i")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Recieve don't I ")

        rig.type("can")
        rig.tap(.space)
        rig.type("lah")
        rig.tap(.numbers)
        rig.type(",")
        XCTAssertEqual(rig.field.text, "Recieve don't I can lah,", "Singlish words are never corrected")
        rig.tap(.letters)

        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        rig.type("definately")
        rig.tapCandidate("\u{201C}Definately\u{201D}")
        rig.type("definately")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Definately definately ", "choosing the quoted word teaches the keyboard to keep it")
    }

    func testOwnWordsAndSwitches() {
        let rig = KeyboardRig()
        defer { rig.close() }
        var config = Bridge.Config()
        config.words = ["Devi", "Pai Seh"]
        Bridge.writeConfig(config)
        rig.keyboard.loadConfig()
        rig.field.text = "Ask "
        rig.keyboard.textDidChange(nil)
        rig.type("de")
        XCTAssertEqual(rig.candidates.first, "Devi", "the user's own words are offered first")
        rig.tapCandidate("Devi")
        XCTAssertEqual(rig.field.text, "Ask Devi ")
        rig.type("devi")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Ask Devi devi ", "and never corrected to a dictionary word")

        config.autocorrect = false
        Bridge.writeConfig(config)
        rig.keyboard.loadConfig()
        rig.type("recieve")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Ask Devi devi recieve ", "auto-correction can be switched off")

        // A field that asks not to be corrected (a user name, a code) is respected.
        config.autocorrect = true
        Bridge.writeConfig(config)
        rig.keyboard.loadConfig()
        rig.field.autocorrectionType = .no
        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        rig.type("recieve")
        XCTAssertTrue(rig.candidates.contains("Receive"), "the fix is still offered above the keys, got \(rig.candidates)")
        XCTAssertFalse(rig.candidates.contains("\u{201C}Recieve\u{201D}"), "but not as something that will happen by itself")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Recieve ", "nothing is changed automatically there")
        rig.type("recieve")
        rig.tapCandidate("receive")
        XCTAssertEqual(rig.field.text, "Recieve receive ", "tapping the suggestion makes the fix")

        // Fields for numbers and email addresses get no suggestions at all.
        rig.field.keyboardType = .emailAddress
        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        rig.type("recieve")
        XCTAssertTrue(rig.candidates.isEmpty)
    }

    /// Corrections are judged by the slips fingers really make, and short forms are left alone.
    func testCorrectionsFitRealSlips() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.field.autocapitalizationType = .none
        rig.keyboard.textDidChange(nil)

        // Swapped letters in short words.
        for slip in ["adn", "taht", "jsut", "thier"] {
            rig.type(slip)
            rig.tap(.space)
        }
        XCTAssertEqual(rig.field.text, "and that just their ")

        // Short forms typed on purpose, and Singlish, stay as typed.
        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        for word in ["tmr", "pls", "thx", "kpi", "omw", "teh", "lah"] {
            rig.type(word)
            rig.tap(.space)
        }
        XCTAssertEqual(rig.field.text, "tmr pls thx kpi omw teh lah ")

        // A correction undone twice is learned: the word is kept from then on.
        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        for _ in 0..<2 {
            rig.type("recieve")
            rig.tap(.space)
            rig.tap(.backspace)
            rig.tap(.space)
        }
        rig.type("recieve")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "recieve recieve recieve ")

        // How likely a slip is: neighbouring keys, swapped letters and doubled letters cost less than a wrong letter.
        XCTAssertTrue(EnglishHelper.areNeighbours("e", "r"))
        XCTAssertTrue(EnglishHelper.areNeighbours("g", "b"))
        XCTAssertFalse(EnglishHelper.areNeighbours("a", "p"))
        XCTAssertEqual(EnglishHelper.slipCost("the", "the"), 0, accuracy: 0.001)
        XCTAssertEqual(EnglishHelper.slipCost("teh", "the"), 0.7, accuracy: 0.001)
        XCTAssertEqual(EnglishHelper.slipCost("yhe", "the"), 0.6, accuracy: 0.001)
        XCTAssertEqual(EnglishHelper.slipCost("phe", "the"), 1.0, accuracy: 0.001)
        XCTAssertEqual(EnglishHelper.slipCost("helo", "hello"), 0.6, accuracy: 0.001)
        XCTAssertEqual(EnglishHelper.slipCost("helllo", "hello"), 0.6, accuracy: 0.001)
        XCTAssertEqual(EnglishHelper.slipCost("istigator", "instigator"), 1.0, accuracy: 0.001)

        // A vowel missed for the key beside it, in a short word that would otherwise pass as a short form.
        XCTAssertEqual(EnglishHelper.vowelSlip("nkw"), "now")
        XCTAssertEqual(EnglishHelper.vowelSlip("thr"), "the")
        XCTAssertEqual(EnglishHelper.vowelSlip("thst"), "that")
        XCTAssertEqual(EnglishHelper.vowelSlip("wjth"), "with")
        XCTAssertNil(EnglishHelper.vowelSlip("bjt"), "but or bit: not guessed")
        XCTAssertNil(EnglishHelper.vowelSlip("pls"))
        XCTAssertNil(EnglishHelper.vowelSlip("tmr"))
        XCTAssertEqual(EnglishHelper.slipCost("sungkish", "singlish"), 1.2, accuracy: 0.001)
        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        for word in ["nkw", "thr", "wjth", "thks", "tgt", "cfm"] {
            rig.type(word)
            rig.tap(.space)
        }
        XCTAssertEqual(rig.field.text, "now the with thks tgt cfm ")

        // The list of everyday words, and the slips it is searched with.
        XCTAssertGreaterThan(EnglishHelper.everyday.count, 9_000, "the word list is in the keyboard")
        XCTAssertEqual(EnglishHelper.everyday["the"], 1)
        XCTAssertNil(EnglishHelper.everyday["tsje"])
        XCTAssertEqual(EnglishHelper.slipCandidates("tsje")["take"] ?? 0, 1.2, accuracy: 0.001, "two neighbouring keys hit")
        XCTAssertEqual(EnglishHelper.slipCandidates("recieve")["receive"] ?? 0, 0.7, accuracy: 0.001, "two letters swapped")
        XCTAssertEqual(EnglishHelper.slipCandidates("wil")["will"] ?? 0, 0.6, accuracy: 0.001, "a double letter typed once")
        XCTAssertEqual(EnglishHelper.vowelSlip("jt"), "it")
        XCTAssertNil(EnglishHelper.vowelSlip("hk"))
        XCTAssertNil(EnglishHelper.vowelSlip("kn"), "in or on: not guessed")

        // A whole sentence typed fast, with three slips in it.
        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        for word in "how long does jt tsje to retain car plate ans get issued another one".split(separator: " ") {
            rig.type(String(word))
            rig.tap(.space)
        }
        XCTAssertEqual(rig.field.text, "how long does it take to retain car plate and get issued another one ")
        rig.field.text = ""
        rig.keyboard.textDidChange(nil)
        for word in ["dk", "jk", "hk", "sg", "mr", "hr", "wil", "noe"] {
            rig.type(word)
            rig.tap(.space)
        }
        XCTAssertEqual(rig.field.text, "dk jk hk sg mr hr will now ", "two-letter short forms stay; small slips for very common words are fixed")

        let helper = EnglishHelper(kept: [])
        XCTAssertEqual(helper.correction(for: "sungkish", startsSentence: false), "Singlish", "a local name the dictionary does not offer")
        XCTAssertEqual(helper.correction(for: "singlish", startsSentence: false), "Singlish")
        XCTAssertEqual(helper.correction(for: "tampines", startsSentence: false), "Tampines")
        XCTAssertNil(helper.correction(for: "Singlish", startsSentence: false))
        XCTAssertNil(helper.correction(for: "SINGLISH", startsSentence: false), "capitals typed on purpose are left")
        XCTAssertEqual(helper.correction(for: "i'm", startsSentence: false), "I'm")
        XCTAssertEqual(helper.correction(for: "istigator", startsSentence: false), "instigator", "a missing letter in a long word")
        XCTAssertEqual(helper.correction(for: "Taht", startsSentence: true), "That")
        XCTAssertNil(helper.correction(for: "Taht", startsSentence: false), "a capital typed on purpose is a name")
        XCTAssertNil(helper.correction(for: "the", startsSentence: false))
        XCTAssertEqual(helper.suggestions(for: "istigator", startsSentence: false, correct: true, automatic: false).first?.text,
                       "instigator", "where nothing is changed automatically, the fix is offered first")
    }

    /// Typing with two thumbs: the second key is already down when the first is released.
    private func waitUntil(_ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    /// Fast typing with two thumbs: the next key is touched before the last one is let go.
    func testFastTypingComesOutInTheOrderTouched() {
        let rig = KeyboardRig()
        defer { rig.close() }
        // A field that wants no capitals and no corrections, so only the order is tested.
        rig.field.autocapitalizationType = .none
        rig.field.autocorrectionType = .no
        rig.keyboard.textDidChange(nil)

        rig.press(.char("h"))
        XCTAssertEqual(rig.field.text, "", "a single key types when it is let go")
        rig.press(.char("i"))
        XCTAssertEqual(rig.field.text, "h", "touching the next key types the one still held")
        rig.lift(.char("i"))
        XCTAssertEqual(rig.field.text, "hi")
        rig.lift(.char("h"))
        XCTAssertEqual(rig.field.text, "hi", "letting go of the first key afterwards types nothing more")
        rig.keyboard.saveTypingTimes()
        XCTAssertEqual(Bridge.readTyping()?.rolledOver, 1, "overlapping key presses are counted for the speed screen")

        // Three keys down at once, let go in a jumble.
        rig.press(.char("y"))
        rig.press(.char("o"))
        rig.press(.char("u"))
        rig.lift(.char("o"))
        rig.lift(.char("u"))
        rig.lift(.char("y"))
        XCTAssertEqual(rig.field.text, "hiyou")

        // Space, delete and the other keys also type a held letter first.
        rig.press(.char("a"))
        rig.press(.space)
        rig.lift(.space)
        rig.lift(.char("a"))
        XCTAssertEqual(rig.field.text, "hiyoua ")

        // The same key twice in a row still types twice.
        rig.type("ll")
        XCTAssertEqual(rig.field.text, "hiyoua ll")

        // And in Chinese, the letters reach the word in the order touched.
        rig.tap(.space)
        rig.tap(.language)
        rig.press(.char("n"))
        rig.press(.char("i"))
        rig.lift(.char("n"))
        rig.lift(.char("i"))
        XCTAssertEqual(rig.field.marked, "ni")
    }

    /// A tap between two keys, or at the very edge of the screen, types the nearest key.
    func testNoDeadSpotsBetweenKeys() {
        for width in [CGFloat(375), 393, 440] {
            let rig = KeyboardRig(width: width)
            defer { rig.close() }
            rig.layout()
            let area = rig.keyboard.rowsStack
            // Letters are handled by the area itself; the other keys by their own buttons.
            func key(at point: CGPoint) -> Key? {
                let hit = area.hitTest(point, with: nil)
                if hit === area { return area.nearestKey(to: point)?.key }
                return (hit as? KeyButton)?.key
            }
            func frame(_ letter: String) -> CGRect {
                guard let button = rig.keys.first(where: { $0.key == .char(letter) }) else { return .zero }
                return button.convert(button.bounds, to: area)
            }
            let p = frame("p"), o = frame("o"), a = frame("a"), l = frame("l"), q = frame("q")
            XCTAssertEqual(key(at: CGPoint(x: p.midX, y: p.midY)), .char("p"), "on the key, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: p.minX - 1, y: p.midY)), .char("p"), "in the gap, nearer p, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: o.maxX + 1, y: o.midY)), .char("o"), "in the gap, nearer o, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: area.bounds.maxX + 2, y: p.midY)), .char("p"), "at the right edge of the screen, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: -2, y: q.midY)), .char("q"), "at the left edge of the screen, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: p.midX, y: p.maxY + 2)), .char("p"), "just below p, between the rows, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: l.midX, y: l.minY - 2)), .char("l"), "just above l, between the rows, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: 1, y: a.midY)), .char("a"), "the space beside a belongs to a, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: area.bounds.maxX - 1, y: l.midY)), .char("l"), "the space beside l belongs to l, width \(width)")
            XCTAssertEqual(key(at: CGPoint(x: area.bounds.midX, y: area.bounds.maxY + 3)), .space, "below the space bar, width \(width)")
            var dead = 0
            for x in stride(from: CGFloat(0), through: area.bounds.width, by: 3) {
                for y in stride(from: CGFloat(0), through: area.bounds.height, by: 3) where key(at: CGPoint(x: x, y: y)) == nil {
                    dead += 1
                }
            }
            XCTAssertEqual(dead, 0, "every spot in the key area types something, width \(width)")
            XCTAssertNil(area.hitTest(CGPoint(x: area.bounds.midX, y: -20), with: nil), "the bar above the keys keeps its own touches")
        }

        // While live text covers the keys, they take no touches.
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.keyboard.rowsStack.isUserInteractionEnabled = false
        XCTAssertNil(rig.keyboard.rowsStack.hitTest(CGPoint(x: 100, y: 30), with: nil))
    }

    /// iOS only passes a keyboard the touches that land on something it has drawn.
    func testTheWholeKeyboardCanBeTouched() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.layout()
        let root = rig.keyboard.view!
        let backing = rig.keyboard.touchBacking
        XCTAssertTrue(backing.superview === root)
        XCTAssertEqual(backing.frame, root.bounds, "it covers every spot, gaps and edges included")
        XCTAssertTrue(root.subviews.first === backing, "and sits behind everything else")
        XCTAssertFalse(backing.isUserInteractionEnabled, "touches go to the keys in front of it")
        var alpha: CGFloat = 0
        backing.backgroundColor?.getWhite(nil, alpha: &alpha)
        XCTAssertGreaterThan(alpha, 0, "it has contents of its own")
        XCTAssertLessThan(alpha, 0.05, "too faint to see")
        // Typing and changing page leave it where it is.
        rig.type("hello")
        rig.tap(.numbers)
        rig.tap(.letters)
        rig.layout()
        XCTAssertTrue(root.subviews.first === backing)
        XCTAssertEqual(backing.frame, root.bounds)
    }

    /// What fingers do on the letters: land between keys, slide, wobble, and get taken away by iOS.
    func testLetterTouches() throws {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.field.autocapitalizationType = .none
        rig.field.autocorrectionType = .no
        rig.keyboard.textDidChange(nil)
        rig.layout()
        let area = rig.keyboard.rowsStack
        func frame(_ letter: String) -> CGRect {
            guard let button = rig.keys.first(where: { $0.key == .char(letter) }) else { return .zero }
            return button.convert(button.bounds, to: area)
        }
        let o = frame("o"), p = frame("p"), l = frame("l")
        let onP = CGPoint(x: p.midX, y: p.midY), onO = CGPoint(x: o.midX, y: o.midY), onL = CGPoint(x: l.midX, y: l.midY)

        XCTAssertTrue(area.hitTest(onP, with: nil) === area, "touches on letters come to the key area itself")
        XCTAssertEqual((area.hitTest(rig.middle(.space), with: nil) as? KeyButton)?.key, .space, "other keys get their own touches")
        XCTAssertTrue(area.isMultipleTouchEnabled, "two thumbs at once")

        // At the very edge of the screen beside p.
        let edge = CGPoint(x: p.maxX + 2, y: p.midY)
        area.began(1, at: edge, time: 0)
        XCTAssertEqual(rig.field.text, "", "nothing is typed until the finger lifts")
        area.ended(1, at: edge)
        XCTAssertEqual(rig.field.text, "p")

        // Sliding clearly onto another key types the key the finger ends on.
        area.began(2, at: onO, time: 1)
        area.moved(2, to: onP)
        area.ended(2, at: onP)
        XCTAssertEqual(rig.field.text, "pp")

        // A small wobble across the border keeps the key first touched.
        area.began(3, at: CGPoint(x: o.maxX - 2, y: o.midY), time: 2)
        area.ended(3, at: CGPoint(x: o.maxX + 4, y: o.midY))
        XCTAssertEqual(rig.field.text, "ppo")

        // A quick tap that iOS takes away is typed all the same.
        area.began(4, at: onL, time: 10)
        area.cancelled(4, at: onL, time: 10.1)
        XCTAssertEqual(rig.field.text, "ppol")

        // A long press or a drag that iOS takes away is not.
        area.began(5, at: onL, time: 20)
        area.cancelled(5, at: onL, time: 21)
        area.began(6, at: onL, time: 30)
        area.cancelled(6, at: CGPoint(x: l.midX + 40, y: l.midY), time: 30.1)
        XCTAssertEqual(rig.field.text, "ppol")

        // A finger lifting that the area never saw land does nothing.
        area.ended(99, at: onP)
        XCTAssertEqual(rig.field.text, "ppol")

        // Touching another kind of key types the letter still held, once.
        area.began(7, at: onP, time: 40)
        rig.press(.numbers)
        XCTAssertEqual(rig.field.text, "ppolp")
        rig.lift(.numbers)
        area.ended(7, at: onP)
        XCTAssertEqual(rig.field.text, "ppolp", "lifting the first finger afterwards types nothing more")
        XCTAssertTrue(rig.has(.char("1")), "and the other key still did its job")

        rig.keyboard.saveTypingTimes()
        let counted = try XCTUnwrap(Bridge.readTyping())
        XCTAssertEqual(counted.betweenKeys, 1)
        XCTAssertEqual(counted.slid, 1)
        XCTAssertEqual(counted.takenAway, 3)
        XCTAssertEqual(counted.rescued, 1)
        XCTAssertEqual(counted.rolledOver, 0)
    }

    /// The keyboard counts and times its key presses for the app's Keyboard speed screen.
    func testKeyTimingsAreSavedForTheApp() throws {
        let rig = KeyboardRig()
        defer { rig.close() }
        XCTAssertNil(Bridge.readTyping(), "nothing is saved before any typing")
        rig.type("hello")
        rig.tap(.space)
        rig.type("you")
        rig.keyboard.saveTypingTimes()
        let saved = try XCTUnwrap(Bridge.readTyping())
        XCTAssertEqual(saved.keys, 8, "letters are counted; space and the other keys are not")
        XCTAssertGreaterThan(saved.typeTotal, 0)
        XCTAssertGreaterThanOrEqual(saved.typeWorst, saved.typeAverage)
        XCTAssertFalse(saved.build.isEmpty)
        let file = try String(contentsOf: rig.folder.appendingPathComponent("typing.json"), encoding: .utf8)
        XCTAssertFalse(file.lowercased().contains("hello"), "what was typed is never saved")

        // The count carries on when the keyboard comes back, and starts afresh after the app's "Start again".
        rig.keyboard.loadTypingTimes()
        rig.type("ok")
        rig.keyboard.saveTypingTimes()
        XCTAssertEqual(Bridge.readTyping()?.keys, 10)
        Bridge.clearTyping()
        rig.keyboard.loadTypingTimes()
        rig.type("a")
        rig.keyboard.saveTypingTimes()
        XCTAssertEqual(Bridge.readTyping()?.keys, 1)
    }

    /// As on a real iPhone: suggestions and word choices are worked out a
    /// moment after the key, never during it.
    func testTypingDoesNotWaitForSuggestions() async {
        let rig = KeyboardRig { $0.deferTypingHelp = true }
        defer { rig.close() }
        rig.type("recieve")
        XCTAssertEqual(rig.field.text, "Recieve", "the letters are typed at once")
        XCTAssertTrue(rig.candidates.isEmpty, "nothing has been looked up during the key presses")
        await waitUntil("the suggestions to arrive") { rig.candidates.contains("Receive") }
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Receive ", "the word is still fixed on space")

        // Space straight after the letters, before any suggestion has arrived.
        rig.type("recieve")
        rig.tap(.space)
        XCTAssertEqual(rig.field.text, "Receive receive ", "a word is fixed even when space comes before the suggestions")
        await waitUntil("the bar to clear") { rig.candidates.isEmpty }

        // A suggestion tapped just after the word has moved on does nothing.
        rig.type("recieve")
        await waitUntil("suggestions for the new word") { rig.candidates.contains("receive") }
        rig.tap(.space)
        XCTAssertTrue(rig.candidates.contains("receive"), "the bar is a moment behind the typing")
        rig.tapCandidate("receive")
        XCTAssertEqual(rig.field.text, "Receive receive receive ", "a suggestion for the last word does not land after it")

        // Chinese: space straight after the letters takes the right first choice.
        rig.tap(.language)
        rig.type("nihao")
        XCTAssertEqual(rig.field.marked, "nihao")
        rig.tap(.space)
        XCTAssertTrue(rig.field.text.hasSuffix("你好"), "got \(rig.field.text)")
        rig.type("women")
        await waitUntil("the word choices to arrive") { rig.candidates.first == "我们" }
        await waitUntil("the rest of the choices to follow") { rig.candidates.count > 10 }
        rig.tapCandidate("我们")
        XCTAssertTrue(rig.field.text.hasSuffix("你好我们"), "got \(rig.field.text)")
    }

    func testKeysSurviveWhileShiftChanges() {
        let rig = KeyboardRig()
        defer { rig.close() }
        let secondKey = rig.keys.first { $0.key == .char("i") }
        rig.type("h")
        secondKey?.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "Hi", "the key under the second thumb still types after shift turns itself off")
        XCTAssertNotNil(secondKey?.superview, "keys are not thrown away when shift changes")
    }

    func testWritingStyleButton() {
        let rig = KeyboardRig()
        defer { rig.close() }
        XCTAssertEqual(rig.keyboard.styleButton.title(for: .normal), "As said")
        rig.keyboard.styleButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.keyboard.styleButton.title(for: .normal), "Chat")
        rig.keyboard.styleButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.keyboard.styleButton.title(for: .normal), "Work")
        XCTAssertEqual(rig.keyboard.defaults.string(forKey: "style"), "work", "the choice is remembered")
    }

    /// The keyboard's side of a dictation, with the app's messages written by hand.
    func testDictationStatusTypingAndUndo() {
        let rig = KeyboardRig()
        defer { rig.close() }
        rig.field.text = "Hi "
        let now = Date().timeIntervalSince1970

        rig.keyboard.fullAccessOverride = false
        rig.tapMic()
        XCTAssertTrue(rig.status.contains("Allow Full Access"), "without Full Access it says what to turn on, got: \(rig.status)")
        rig.keyboard.fullAccessOverride = true

        var config = Bridge.Config()
        config.ready = true
        config.hasKey = false
        Bridge.writeConfig(config)
        rig.tapMic()
        XCTAssertTrue(rig.status.contains("Gemini key"), "without a key it says so, got: \(rig.status)")

        config.hasKey = true
        config.defaultStyle = "work"
        Bridge.writeConfig(config)
        var state = Bridge.State()
        state.micReady = true
        state.heartbeat = now + 60
        Bridge.writeState(state)
        rig.tapMic()
        XCTAssertEqual(rig.status, "Starting…")
        XCTAssertEqual(rig.keyboard.styleButton.title(for: .normal), "Work", "the app's default style is used until one is picked")

        state.phase = .listening
        Bridge.writeState(state)
        rig.keyboard.poll()
        XCTAssertTrue(rig.status.hasPrefix("Listening 0:0"), "the keyboard shows it is listening, with a timer: \(rig.status)")
        XCTAssertEqual(rig.keyboard.micButton.accessibilityLabel, "Stop dictation")

        state.phase = .transcribing
        Bridge.writeState(state)
        rig.keyboard.poll()
        XCTAssertEqual(rig.status, "Writing…")

        Bridge.writeResult(Bridge.Result(id: "first", text: "see you at 3. ", at: now))
        state.phase = .idle
        Bridge.writeState(state)
        rig.keyboard.poll()
        XCTAssertEqual(rig.field.text, "Hi see you at 3. ", "the finished text is typed")
        XCTAssertEqual(rig.status, "Typed")
        XCTAssertFalse(rig.keyboard.undoButton.isHidden)
        rig.keyboard.poll()
        rig.keyboard.poll()
        XCTAssertEqual(rig.field.text, "Hi see you at 3. ", "and typed only once")

        rig.keyboard.undoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.field.text, "Hi ", "Undo removes exactly what was typed")
        XCTAssertEqual(rig.status, "Mic ready")

        Bridge.writeResult(Bridge.Result(id: "stale", text: "old text", at: now - 600))
        rig.keyboard.poll()
        XCTAssertEqual(rig.field.text, "Hi ", "an old result is never typed")

        state.phase = .error
        state.message = "Too short. Speak, then tap stop."
        Bridge.writeState(state)
        rig.keyboard.poll()
        XCTAssertEqual(rig.status, "Too short. Speak, then tap stop.")

        Bridge.writeState(Bridge.State())
        rig.keyboard.poll()
        XCTAssertEqual(rig.status, "Tap the mic to dictate", "when the app is not running the keyboard says how to start")
    }

    /// Every key is on screen and big enough to hit, on small and large iPhones.
    func testKeysFitOnEveryScreenWidth() {
        for width in [CGFloat(320), 375, 393, 440] {
            let rig = KeyboardRig(width: width)
            defer { rig.close() }
            for page in ["letters", "numbers", "symbols", "chinese"] {
                switch page {
                case "numbers": rig.tap(.numbers)
                case "symbols": rig.tap(.symbols)
                case "chinese":
                    rig.tap(.letters)
                    rig.tap(.language)
                default: break
                }
                rig.layout()
                let bounds = rig.keyboard.view.bounds.insetBy(dx: -0.5, dy: -0.5)
                let keys = rig.keys
                XCTAssertGreaterThanOrEqual(keys.count, 30, "\(page) page at \(width)")
                for key in keys {
                    let frame = key.convert(key.bounds, to: rig.keyboard.view)
                    XCTAssertTrue(bounds.contains(frame), "\(key.key) is off screen on the \(page) page at width \(width): \(frame)")
                    XCTAssertGreaterThanOrEqual(frame.width, 22, "\(key.key) is too narrow on the \(page) page at width \(width)")
                    XCTAssertGreaterThanOrEqual(frame.height, 36, "\(key.key) is too short on the \(page) page at width \(width)")
                }
            }
        }
    }

    func testPictures() {
        let light = KeyboardRig()
        keep(light.picture(), named: "keyboard-1-letters")
        var state = Bridge.State()
        state.micReady = true
        state.heartbeat = Date().timeIntervalSince1970 + 60
        state.phase = .listening
        Bridge.writeState(state)
        light.keyboard.poll()
        keep(light.picture(), named: "keyboard-2-listening")
        Bridge.writeState(Bridge.State())
        light.keyboard.poll()
        light.tap(.numbers)
        keep(light.picture(), named: "keyboard-3-numbers")
        light.tap(.symbols)
        keep(light.picture(), named: "keyboard-4-symbols")
        light.tap(.letters)
        light.tap(.language)
        light.type("nihao")
        keep(light.picture(), named: "keyboard-5-chinese")
        light.close()

        let typing = KeyboardRig()
        typing.field.text = "I will "
        typing.keyboard.textDidChange(nil)
        typing.type("recieve")
        keep(typing.picture(), named: "keyboard-8-suggestions")
        typing.close()

        let dark = KeyboardRig(dark: true)
        keep(dark.picture(), named: "keyboard-6-dark")
        dark.close()

        let small = KeyboardRig(width: 320)
        keep(small.picture(), named: "keyboard-7-small-phone")
        small.close()
    }
}
