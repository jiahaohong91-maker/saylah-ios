import XCTest
@testable import SayLahCore

/// Stands in for the connection to Google: records what is sent, and says what the test tells it to.
@MainActor
private final class ScriptedSocket: LiveSocket {
    var onMessage: ((Data) -> Void)?
    var onClosed: (() -> Void)?
    var sent: [String] = []
    var opened: URL?
    var closed = false

    func open(_ url: URL) { opened = url }
    func send(_ text: String) { sent.append(text) }
    func close() { closed = true }

    func say(_ json: String) { onMessage?(Data(json.utf8)) }
    func sayReady() { say(#"{"setupComplete": {}}"#) }
    func sayGuess(_ text: String) { say(#"{"serverContent": {"interimInputTranscription": {"text": "\#(text)"}}}"#) }
    func saySettled(_ text: String) {
        say(#"{"serverContent": {"inputTranscription": {"text": "\#(text)"}}}"#)
        say(#"{"serverContent": {"generationComplete": true}}"#)
    }

    /// What was sent, in order, by kind.
    var kinds: [String] {
        sent.map { $0.contains("\"setup\"") ? "setup" : $0.contains("activityStart") ? "start" : $0.contains("activityEnd") ? "end" : "sound" }
    }
}

/// One dictation's live text: what is sent to Google and when, and what comes back.
final class LiveCaptionTests: XCTestCase {
    private let url = URL(string: "wss://example.test/live")!

    private func piece(loud: Bool = true, bytes: Int = LiveText.pieceBytes) -> Data {
        var data = Data(capacity: bytes)
        for i in 0..<(bytes / 2) {
            var sample = (loud ? Int16(i % 2 == 0 ? 6000 : -6000) : Int16(0)).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        return data
    }

    @MainActor
    func testSoundWaitsUntilGoogleIsReady() async {
        let socket = ScriptedSocket()
        let caption = LiveCaption(socket: socket)
        caption.start(url: url, vocabulary: ["Devi"])
        XCTAssertEqual(socket.opened, url)
        XCTAssertEqual(socket.kinds, ["setup"], "the first message goes at once")
        XCTAssertTrue(socket.sent[0].contains("Devi"))

        caption.feed(piece())
        caption.feed(piece())
        XCTAssertEqual(socket.kinds, ["setup"], "sound waits for Google to say it is ready")
        socket.sayReady()
        XCTAssertEqual(socket.kinds, ["setup", "start", "sound", "sound"], "then speech is declared started and the waiting sound follows, in order")

        // Sound goes out in pieces of a tenth of a second, however it arrives.
        caption.feed(piece(bytes: 1600))
        XCTAssertEqual(socket.kinds.count, 4)
        caption.feed(piece(bytes: 1600))
        XCTAssertEqual(socket.kinds.count, 5)
        caption.cancel()
        XCTAssertTrue(socket.closed)
    }

    @MainActor
    func testWordsArriveAndTheSettledTextIsReturned() async {
        let socket = ScriptedSocket()
        let caption = LiveCaption(socket: socket)
        var shown: [String] = []
        caption.onText = { shown.append($0) }
        caption.start(url: url, vocabulary: [])
        socket.sayReady()
        caption.feed(piece())
        socket.sayGuess("Lunch")
        socket.sayGuess("Lunch at one")
        XCTAssertEqual(caption.text, "Lunch at one")
        XCTAssertEqual(shown, ["Lunch", "Lunch at one"])

        // Google settles the text a moment after being told speech has ended.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            socket.saySettled("Lunch at one lah.")
        }
        let began = Date()
        let heard = await caption.finish(wait: 3)
        XCTAssertEqual(heard, "Lunch at one lah.")
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.5, "it returns as soon as the text is settled, not after the full wait")
        XCTAssertEqual(socket.kinds.last, "end")
        XCTAssertTrue(socket.closed, "and the connection is closed")
        XCTAssertFalse(caption.failed)
    }

    @MainActor
    func testAGuessIsNeverReturnedAsTheText() async {
        let socket = ScriptedSocket()
        let caption = LiveCaption(socket: socket)
        caption.start(url: url, vocabulary: [])
        socket.sayReady()
        caption.feed(piece())
        socket.sayGuess("Launch at won")
        // Google does not settle it in time.
        let heard = await caption.finish(wait: 0.3)
        XCTAssertEqual(heard, "", "an unsettled guess can be wrong, so it is shown but never typed")
        XCTAssertTrue(socket.closed)
    }

    @MainActor
    func testALongDictationHandsOverBetweenStretches() async {
        let socket = ScriptedSocket()
        let caption = LiveCaption(socket: socket)
        caption.start(url: url, vocabulary: [])
        socket.sayReady()

        // 45 seconds of speech, then a short pause: the stretch ends there.
        for _ in 0..<Int(LiveText.Stretch.splitAfter * 10) { caption.feed(piece()) }
        XCTAssertEqual(caption.splits, 0)
        XCTAssertFalse(socket.kinds.contains("end"))
        for _ in 0..<4 { caption.feed(piece(loud: false)) }
        XCTAssertEqual(caption.splits, 1)
        XCTAssertEqual(socket.kinds.last, "end")
        let sentAtSplit = socket.sent.count

        // Until Google answers for that stretch, sound is held back: a new
        // stretch started any sooner is ignored by Google and its words are lost.
        for _ in 0..<5 { caption.feed(piece()) }
        XCTAssertEqual(socket.sent.count, sentAtSplit, "nothing is sent while waiting for the answer")
        socket.saySettled("First part.")
        XCTAssertEqual(Array(socket.kinds[sentAtSplit...]), ["start", "sound", "sound", "sound", "sound", "sound"],
                       "then the next stretch starts and the held sound follows")
        caption.feed(piece())
        XCTAssertEqual(socket.kinds.last, "sound")
        socket.sayGuess("Second")
        XCTAssertEqual(caption.text, "First part. Second")

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            socket.saySettled("Second part.")
        }
        let heard = await caption.finish(wait: 3)
        XCTAssertEqual(heard, "First part. Second part.")
        XCTAssertEqual(socket.kinds.filter { $0 == "end" }.count, 2)
        XCTAssertEqual(socket.kinds.filter { $0 == "start" }.count, 2)
    }

    @MainActor
    func testStoppingRightAfterAHandOverStillSendsEverything() async {
        let socket = ScriptedSocket()
        let caption = LiveCaption(socket: socket)
        caption.start(url: url, vocabulary: [])
        socket.sayReady()
        for _ in 0..<Int(LiveText.Stretch.atMost * 10) { caption.feed(piece()) }
        XCTAssertEqual(caption.splits, 1, "with no pause at all, a new stretch starts at the upper limit")
        caption.feed(piece())
        caption.feed(piece(bytes: 1000))

        // The person stops while the keyboard is still waiting for Google's answer.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            socket.saySettled("A long first part.")
            try? await Task.sleep(nanoseconds: 100_000_000)
            socket.saySettled("And the end.")
        }
        let heard = await caption.finish(wait: 3)
        XCTAssertEqual(heard, "A long first part. And the end.")
        let tail = Array(socket.kinds.suffix(4))
        XCTAssertEqual(tail, ["start", "sound", "sound", "end"], "the held sound and the last scrap go out before the final end: \(tail)")
    }

    @MainActor
    func testAFailedConnectionGivesNothingAndSaysSoOnce() async {
        let socket = ScriptedSocket()
        let caption = LiveCaption(socket: socket)
        var failures = 0
        caption.onFailed = { failures += 1 }
        caption.start(url: url, vocabulary: [])
        socket.sayReady()
        socket.sayGuess("Hello")
        socket.onClosed?()
        XCTAssertTrue(caption.failed)
        XCTAssertEqual(failures, 1)
        let sent = socket.sent.count
        caption.feed(piece())
        XCTAssertEqual(socket.sent.count, sent, "nothing more is sent")
        let heard = await caption.finish(wait: 1)
        XCTAssertEqual(heard, "")
        XCTAssertEqual(failures, 1)

        // Google refusing (a limit, a bad key) counts the same.
        let second = ScriptedSocket()
        let refused = LiveCaption(socket: second)
        refused.start(url: url, vocabulary: [])
        second.say(#"{"error": {"message": "Quota exceeded"}}"#)
        XCTAssertTrue(refused.failed)
        XCTAssertTrue(second.closed)
    }

    @MainActor
    func testItGivesUpIfGoogleNeverSaysReady() async {
        let socket = ScriptedSocket()
        let caption = LiveCaption(socket: socket)
        caption.start(url: url, vocabulary: [])
        for _ in 0..<100 { caption.feed(piece()) }
        XCTAssertFalse(caption.failed, "ten seconds of sound may wait for a slow connection")
        for _ in 0..<20 { caption.feed(piece()) }
        XCTAssertTrue(caption.failed, "after that the wait is over, so memory is not filled")
        XCTAssertEqual(socket.kinds, ["setup"])
    }
}
