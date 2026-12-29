import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SayLahCore

/// Who listens to a recording, and what is typed when things go wrong.
final class WriteUpTests: XCTestCase {
    private let daily: [String: Any] = ["error": ["status": "RESOURCE_EXHAUSTED",
                                                  "message": "Quota exceeded: GenerateRequestsPerDayPerProjectPerModel-FreeTier"]]
    private let audio = Prompt.userParts(audioBase64: "QUJD", references: [])

    private func answer(_ transcript: String, _ final: String) -> FakeTransport.Step {
        let json = (try? JSONSerialization.data(withJSONObject: ["transcript": transcript, "final": final])) ?? Data()
        return .init(status: 200, body: okBody(String(data: json, encoding: .utf8) ?? "{}"))
    }

    /// The model each request went to, and whether it carried sound.
    private func sent(_ t: FakeTransport) -> [(model: String, sound: Bool)] {
        zip(t.requests, t.bodies()).map { request, body in
            let path = request.url?.path ?? ""
            let model = path.components(separatedBy: "/models/").last?.components(separatedBy: ":").first ?? ""
            let parts = ((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]]) ?? []
            return (model, parts.contains { $0["inline_data"] != nil })
        }
    }

    private func bestOut(_ now: Date) -> ModelLimits {
        var limits = ModelLimits()
        limits.mark(["gemini-3.8-flash", "gemini-3.6-flash"], now: now)
        return limits
    }

    func testWhoHearsBestAndWhoTidies() {
        let now = Date()
        let s = AppSettings()
        XCTAssertEqual(s.onDevice, .fallback, "Whisper is the fallback by default (once its model is downloaded)")
        XCTAssertEqual(ModelPlan.best(s), ["gemini-3.8-flash", "gemini-3.6-flash"])
        XCTAssertFalse(ModelPlan.bestModelsOut(s, limits: ModelLimits(), now: now))
        var one = ModelLimits()
        one.mark(["gemini-3.8-flash"], now: now)
        XCTAssertFalse(ModelPlan.bestModelsOut(s, limits: one, now: now), "one good model is still left")
        XCTAssertTrue(ModelPlan.bestModelsOut(s, limits: bestOut(now), now: now))
        XCTAssertFalse(ModelPlan.bestModelsOut(s, limits: bestOut(now), now: now.addingTimeInterval(2 * 86400)), "the limits reset")

        XCTAssertEqual(ModelPlan.tidyOrder(s, limits: ModelLimits(), now: now).prefix(2), ["gemini-3.5-flash-lite", "gemini-3.1-flash-lite"],
                       "tidying text goes to the models with the large allowance")
        var lite = ModelLimits()
        lite.mark(["gemini-3.5-flash-lite"], now: now)
        XCTAssertEqual(ModelPlan.tidyOrder(s, limits: lite, now: now).first, "gemini-3.1-flash-lite")

        var own = AppSettings()
        own.smartModels = false
        own.model = "my-model"
        XCTAssertEqual(ModelPlan.best(own), ["my-model"])

        XCTAssertEqual(WriteUp.onDeviceLanguage(detected: "en"), "en")
        XCTAssertEqual(WriteUp.onDeviceLanguage(detected: "zh"), "zh")
        XCTAssertEqual(WriteUp.onDeviceLanguage(detected: "yue"), "zh", "Cantonese is written as Mandarin, the language this speaker uses")
        XCTAssertEqual(WriteUp.onDeviceLanguage(detected: "ms"), "en", "Singapore English taken for Malay is still English")
        XCTAssertEqual(WriteUp.onDeviceLanguage(detected: "id"), "en")
    }

    func testOnAnOrdinaryDayGeminiHearsTheRecording() async throws {
        let t = FakeTransport([answer("lunch at one lah", "Lunch at one lah.")])
        let r = try await WriteUp.run(client: GeminiClient(transport: t), apiKey: "k", settings: AppSettings(), limits: ModelLimits(),
                                      system: "s", audioParts: audio,
                                      onDevice: { XCTFail("Whisper is not needed"); return "" },
                                      liveText: { "live words" })
        XCTAssertEqual(r.listener, .gemini)
        XCTAssertEqual(r.finalText, "Lunch at one lah.")
        XCTAssertEqual(r.model, "gemini-3.8-flash")
        XCTAssertTrue(r.tidied)
        let requests = sent(t)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.model, "gemini-3.8-flash")
        XCTAssertEqual(requests.first?.sound, true)
    }

    func testWhenTheBestModelsAreUsedUpWhisperListensAndFlashLiteTidies() async throws {
        let now = Date()
        let t = FakeTransport([answer("there are three parts number one cost number two time number three risk",
                                      "There are 3 parts:\n1. Cost\n2. Time\n3. Risk")])
        let r = try await WriteUp.run(client: GeminiClient(transport: t), apiKey: "k", settings: AppSettings(), limits: bestOut(now),
                                      system: "s", audioParts: audio,
                                      onDevice: { " there are three parts number one cost number two time number three risk " },
                                      liveText: { XCTFail("Whisper comes before the live text"); return "" }, now: now)
        XCTAssertEqual(r.listener, .onDevice)
        XCTAssertEqual(r.finalText, "There are 3 parts:\n1. Cost\n2. Time\n3. Risk", "Gemini structures Whisper's words")
        XCTAssertEqual(r.model, "whisper-large-v3-turbo + gemini-3.5-flash-lite")
        let requests = sent(t)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.model, "gemini-3.5-flash-lite")
        XCTAssertEqual(requests.first?.sound, false, "only the words are sent, not the recording")
        let text = String(data: t.requests.first?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(text.contains("number one cost"), "Whisper's words are what Gemini is given")
    }

    func testSetToAlwaysWhisperListensEvenWhenGeminiIsFree() async throws {
        var s = AppSettings()
        s.onDevice = .always
        let t = FakeTransport([answer("hello there", "Hello there.")])
        let r = try await WriteUp.run(client: GeminiClient(transport: t), apiKey: "k", settings: s, limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: { "hello there" })
        XCTAssertEqual(r.listener, .onDevice)
        XCTAssertEqual(sent(t).first?.sound, false)

        // Switched off, it is never used, not even when everything else fails.
        s.onDevice = .off
        let failing = FakeTransport(Array(repeating: FakeTransport.Step(status: 429, body: daily), count: 8))
        do {
            _ = try await WriteUp.run(client: GeminiClient(transport: failing), apiKey: "k", settings: s, limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: { XCTFail("Whisper is switched off"); return "x" })
            XCTFail("nothing could write it up")
        } catch let error as GeminiError {
            XCTAssertEqual(error.kind, .quota)
            XCTAssertEqual(error.dailyLimited.count, 4, "every model is reported as used up")
        }
    }

    func testSetToAlwaysTheRecordingIsNeverSentToGemini() async throws {
        var s = AppSettings()
        s.onDevice = .always
        struct Deaf: Error {}

        // 1. Whisper hears nothing: nothing is sent, and the reason is given.
        let quiet = FakeTransport([answer("x", "X")])
        do {
            _ = try await WriteUp.run(client: GeminiClient(transport: quiet), apiKey: "k", settings: s, limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: { "  " }, soundStaysHere: true)
            XCTFail("there were no words to type")
        } catch let error as GeminiError {
            XCTAssertEqual(error.message, WriteUp.whisperHeardNothing)
        }
        XCTAssertTrue(sent(quiet).isEmpty, "the recording did not go to Gemini")

        // 2. Whisper fails outright: the same.
        let broken = FakeTransport([answer("x", "X")])
        do {
            _ = try await WriteUp.run(client: GeminiClient(transport: broken), apiKey: "k", settings: s, limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: { throw Deaf() }, soundStaysHere: true)
            XCTFail("there were no words to type")
        } catch let error as GeminiError {
            XCTAssertEqual(error.message, WriteUp.whisperHeardNothing)
        }
        XCTAssertTrue(sent(broken).isEmpty)

        // 3. Whisper cannot run here at all (a keyboard without the memory for it): the same, with where to go.
        let absent = FakeTransport([answer("x", "X")])
        do {
            _ = try await WriteUp.run(client: GeminiClient(transport: absent), apiKey: "k", settings: s, limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: nil, soundStaysHere: true)
            XCTFail("there were no words to type")
        } catch let error as GeminiError {
            XCTAssertEqual(error.message, WriteUp.whisperNotHere)
        }
        XCTAssertTrue(sent(absent).isEmpty)

        // 4. Live text was on, so the streaming model already has the words: they are tidied, as text.
        let live = FakeTransport([answer("lunch at one lah", "Lunch at one lah.")])
        let r = try await WriteUp.run(client: GeminiClient(transport: live), apiKey: "k", settings: s, limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: { "" }, liveText: { "lunch at one lah" }, soundStaysHere: true)
        XCTAssertEqual(r.listener, .liveText)
        XCTAssertEqual(sent(live).map { $0.sound }, [false], "only words were sent")

        // 5. Without that promise (the middle setting), Gemini may still hear what Whisper could not.
        s.onDevice = .fallback
        let now = Date()
        let open = FakeTransport([answer("hello", "Hello.")])
        let heard = try await WriteUp.run(client: GeminiClient(transport: open), apiKey: "k", settings: s, limits: bestOut(now),
                                          system: "s", audioParts: audio, onDevice: { "" }, now: now)
        XCTAssertEqual(heard.listener, .gemini)
        XCTAssertEqual(sent(open).first?.sound, true)
    }

    func testAnAnswerCutOffPartWayIsStillRead() {
        // Gemini ran out of room in the middle of the tidied text.
        let cut = "{\"transcript\": \"ok so tomorrow can meet\", \"final\": \"Tomorrow we can meet at 3.\\nBring the \\\"blue\\\" file and"
        let read = GeminiClient.parseResult(cut)
        XCTAssertEqual(read.transcript, "ok so tomorrow can meet")
        XCTAssertEqual(read.finalText, "Tomorrow we can meet at 3.\nBring the \"blue\" file and", "the words, not the brackets")
        // Cut off before the tidied text began: the words as heard are used.
        let early = GeminiClient.parseResult("{\"transcript\": \"ok so tomorrow can")
        XCTAssertEqual(early.finalText, "ok so tomorrow can")
        XCTAssertFalse(early.finalText.contains("{"))
        // A whole answer is read as before, and plain text is left alone.
        XCTAssertEqual(GeminiClient.parseResult("{\"transcript\": \"a\", \"final\": \"B.\"}").finalText, "B.")
        XCTAssertEqual(GeminiClient.parseResult("Just words.").finalText, "Just words.")
    }

    func testWithoutWhisperTheLiveTextIsTidiedInsteadOfFlashLiteHearing() async throws {
        let now = Date()
        let t = FakeTransport([answer("lunch at one lah", "Lunch at one lah.")])
        let r = try await WriteUp.run(client: GeminiClient(transport: t), apiKey: "k", settings: AppSettings(), limits: bestOut(now),
                                      system: "s", audioParts: audio, onDevice: nil, liveText: { "lunch at one lah" }, now: now)
        XCTAssertEqual(r.listener, .liveText)
        XCTAssertEqual(r.model, "gemini-3.5-transcribe-live + gemini-3.5-flash-lite")
        XCTAssertEqual(sent(t).first?.sound, false)

        // No Whisper and no live text: Flash-Lite hears the recording, as before.
        let t2 = FakeTransport([answer("a", "A.")])
        let r2 = try await WriteUp.run(client: GeminiClient(transport: t2), apiKey: "k", settings: AppSettings(), limits: bestOut(now),
                                       system: "s", audioParts: audio, onDevice: nil, liveText: { "" }, now: now)
        XCTAssertEqual(r2.listener, .gemini)
        XCTAssertEqual(r2.model, "gemini-3.5-flash-lite")
        XCTAssertEqual(sent(t2).first?.sound, true)
    }

    func testWithNoSignalWhisperStillGivesTheWords() async throws {
        let offline = FakeTransport(Array(repeating: FakeTransport.Step(status: 0, body: nil, error: URLError(.notConnectedToInternet)), count: 8))
        let r = try await WriteUp.run(client: GeminiClient(transport: offline), apiKey: "k", settings: AppSettings(), limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: { "meet at the kopitiam at three" }, liveText: { "" })
        XCTAssertEqual(r.listener, .onDevice)
        XCTAssertEqual(r.finalText, "meet at the kopitiam at three", "typed as heard")
        XCTAssertFalse(r.tidied)
        XCTAssertTrue(r.problem.contains("Could not reach Gemini"), r.problem)
        XCTAssertEqual(r.model, "whisper-large-v3-turbo")
    }

    func testWhenEverythingAtGeminiFailsTheLiveTextIsKept() async throws {
        let failing = FakeTransport(Array(repeating: FakeTransport.Step(status: 429, body: daily), count: 8))
        let r = try await WriteUp.run(client: GeminiClient(transport: failing), apiKey: "k", settings: AppSettings(), limits: ModelLimits(),
                                      system: "s", audioParts: audio, onDevice: nil, liveText: { "Lunch at one lah." })
        XCTAssertEqual(r.listener, .liveText)
        XCTAssertEqual(r.finalText, "Lunch at one lah.")
        XCTAssertFalse(r.tidied)
        XCTAssertEqual(r.model, "gemini-3.5-transcribe-live")
        XCTAssertTrue(r.problem.contains("daily quota"), r.problem)
        XCTAssertEqual(r.dailyLimited.count, 4)

        // Whisper hearing nothing (or failing) falls through to the next listener, not to an empty message.
        let now = Date()
        let t = FakeTransport([answer("ok", "Ok.")])
        struct Broken: Error {}
        let r2 = try await WriteUp.run(client: GeminiClient(transport: t), apiKey: "k", settings: AppSettings(), limits: bestOut(now),
                                       system: "s", audioParts: audio, onDevice: { throw Broken() }, liveText: { "ok" }, now: now)
        XCTAssertEqual(r2.listener, .liveText)

        // If Gemini answers the tidy-up with nothing, the words heard are kept.
        let empty = FakeTransport([answer("", "")])
        let r3 = try await WriteUp.run(client: GeminiClient(transport: empty), apiKey: "k", settings: AppSettings(), limits: bestOut(now),
                                       system: "s", audioParts: audio, onDevice: { "do not lose this" }, now: now)
        XCTAssertEqual(r3.finalText, "do not lose this")
    }

    /// A model that never answers: it waits as long as it is allowed, then times out.
    final class SilentTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _allowed: [TimeInterval] = []
        var allowed: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return _allowed }
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            lock.lock(); _allowed.append(request.timeoutInterval); lock.unlock()
            try? await Task.sleep(nanoseconds: UInt64(request.timeoutInterval * 1_000_000_000))
            throw URLError(.timedOut)
        }
    }

    func testTheWholeWaitIsCappedNotOnlyEachModel() async throws {
        // Four models at 3 s each would be 12 s. Capped at 5.5 s in all, the second is given
        // only the 2.5 s that are left and the third and fourth are never started.
        let silent = SilentTransport()
        let began = Date()
        do {
            _ = try await GeminiClient(transport: silent).generate(apiKey: "k", models: ["a", "b", "c", "d"], system: "s",
                                                                   parts: Prompt.userParts(heardText: "hello"), timeout: 3, within: 5.5)
            XCTFail("nothing answered, so this must fail")
        } catch let e as GeminiError {
            XCTAssertEqual(e.kind, .timeout)
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 7)
        XCTAssertEqual(silent.allowed.count, 2, "\(silent.allowed)")
        XCTAssertEqual(silent.allowed.first, 3)
        XCTAssertLessThanOrEqual(silent.allowed.last ?? 9, 2.6)

        // Without a cap every model is tried, as before.
        let all = SilentTransport()
        _ = try? await GeminiClient(transport: all).generate(apiKey: "k", models: ["a", "b", "c"], system: "s",
                                                             parts: Prompt.userParts(heardText: "hello"), timeout: 0.2)
        XCTAssertEqual(all.allowed.count, 3)
    }

    /// Answers each model after its own delay, or not at all.
    final class PacedTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [String] = []
        var asked: [String] { lock.lock(); defer { lock.unlock() }; return _asked }
        let seconds: [String: Double]
        let failing: Set<String>
        init(seconds: [String: Double], failing: Set<String> = []) {
            self.seconds = seconds
            self.failing = failing
        }
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let path = request.url?.lastPathComponent ?? ""
            let model = path.components(separatedBy: ":").first ?? path
            lock.lock(); _asked.append(model); lock.unlock()
            try await Task.sleep(nanoseconds: UInt64((seconds[model] ?? 0) * 1_000_000_000))
            if failing.contains(model) {
                let quota: [String: Any] = ["error": ["status": "RESOURCE_EXHAUSTED", "message": "Quota exceeded"]]
                return (try JSONSerialization.data(withJSONObject: quota), 429)
            }
            let text = "{\"transcript\":\"hello\",\"final\":\"Hello from \(model).\"}"
            let body: [String: Any] = ["candidates": [["content": ["parts": [["text": text]]], "finishReason": "STOP"]]]
            return (try JSONSerialization.data(withJSONObject: body), 200)
        }
    }

    func testASlowFirstModelDoesNotHoldUpAQuickRequest() async throws {
        // The first model sits on the request; the second would answer at once.
        let slow = PacedTransport(seconds: ["a": 3, "b": 0.1])
        let began = Date()
        let r = try await GeminiClient(transport: slow).hedged(apiKey: "k", models: ["a", "b"], system: "s",
                                                               parts: Prompt.userParts(heardText: "hello"), hedgeAfter: 0.4, timeout: 10)
        XCTAssertEqual(r.model, "b")
        XCTAssertLessThan(Date().timeIntervalSince(began), 2, "the second model's answer is used as soon as it comes")
        XCTAssertEqual(slow.asked, ["a", "b"])
    }

    func testAQuickFirstModelIsTheOnlyOneAsked() async throws {
        let quick = PacedTransport(seconds: ["a": 0.1, "b": 0.1])
        let r = try await GeminiClient(transport: quick).hedged(apiKey: "k", models: ["a", "b"], system: "s",
                                                                parts: Prompt.userParts(heardText: "hello"), hedgeAfter: 0.6, timeout: 10)
        XCTAssertEqual(r.model, "a")
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(quick.asked, ["a"], "no second request when the first answers in time")
    }

    func testAFirstModelThatFailsAtOnceHandsOverWithoutWaiting() async throws {
        let failing = PacedTransport(seconds: ["a": 0.05, "b": 0.1], failing: ["a"])
        let began = Date()
        let r = try await GeminiClient(transport: failing).hedged(apiKey: "k", models: ["a", "b"], system: "s",
                                                                  parts: Prompt.userParts(heardText: "hello"), hedgeAfter: 5, timeout: 10)
        XCTAssertEqual(r.model, "b")
        XCTAssertEqual(r.fallbackFrom, ["a"])
        XCTAssertLessThan(Date().timeIntervalSince(began), 2, "it did not sit out the five seconds first")
    }

    func testWhenEveryModelFailsTheReasonIsGiven() async throws {
        let failing = PacedTransport(seconds: ["a": 0.05, "b": 0.05], failing: ["a", "b"])
        do {
            _ = try await GeminiClient(transport: failing).hedged(apiKey: "k", models: ["a", "b"], system: "s",
                                                                  parts: Prompt.userParts(heardText: "hello"), hedgeAfter: 0.5, timeout: 10)
            XCTFail("both models refused")
        } catch let e as GeminiError {
            XCTAssertEqual(e.kind, .quota)
        }
    }

    // MARK: who tidies the words

    func testTheWordsAreTidiedByWhoeverTheSettingsNameFirst() async throws {
        struct Refused: LocalizedError { var errorDescription: String? { "The model on this iPhone declined." } }
        var s = AppSettings()

        // 1. This iPhone first, and it manages: no request is made at all.
        s.tidyBy = .phoneThenGemini
        let unused = FakeTransport([answer("lunch at one", "From Gemini.")])
        var r = try await WriteUp.run(client: GeminiClient(transport: unused), apiKey: "k", settings: s, limits: ModelLimits(),
                                      system: "s", audioParts: audio, liveText: { "lunch at one lah" }, wordsFirst: true,
                                      localTidy: { _ in "Lunch at one." })
        XCTAssertEqual(r.finalText, "Lunch at one.")
        XCTAssertEqual(r.transcript, "lunch at one lah")
        XCTAssertTrue(r.model.hasSuffix(WriteUp.onPhoneName), r.model)
        XCTAssertTrue(r.tidied)
        XCTAssertTrue(sent(unused).isEmpty, "nothing went to Gemini")

        // 2. This iPhone first, and it cannot: Gemini tidies, and the reason is kept.
        let stepsIn = FakeTransport([answer("lunch at one", "From Gemini.")])
        r = try await WriteUp.run(client: GeminiClient(transport: stepsIn), apiKey: "k", settings: s, limits: ModelLimits(),
                                  system: "s", audioParts: audio, liveText: { "lunch at one lah" }, wordsFirst: true,
                                  localTidy: { _ in throw Refused() })
        XCTAssertEqual(r.finalText, "From Gemini.")
        XCTAssertEqual(r.passedOver, "The model on this iPhone declined.")
        XCTAssertEqual(sent(stepsIn).count, 1)
        XCTAssertFalse(sent(stepsIn)[0].sound, "words were sent, not the recording")
        XCTAssertFalse(r.tidyModel.isEmpty)

        // 3. Gemini first, and it cannot be reached: this iPhone tidies.
        s.tidyBy = .geminiThenPhone
        let down = FakeTransport([.init(status: 0, body: nil, error: URLError(.notConnectedToInternet))])
        r = try await WriteUp.run(client: GeminiClient(transport: down), apiKey: "k", settings: s, limits: ModelLimits(),
                                  system: "s", audioParts: audio, liveText: { "lunch at one lah" }, wordsFirst: true,
                                  localTidy: { _ in "Lunch at one." })
        XCTAssertEqual(r.finalText, "Lunch at one.")
        XCTAssertTrue(r.tidied)
        XCTAssertTrue(r.passedOver.contains("Could not reach Gemini"), r.passedOver)

        // 4. Gemini first, and it answers: this iPhone is not asked.
        let fine = FakeTransport([answer("lunch at one", "From Gemini.")])
        r = try await WriteUp.run(client: GeminiClient(transport: fine), apiKey: "k", settings: s, limits: ModelLimits(),
                                  system: "s", audioParts: audio, liveText: { "lunch at one lah" }, wordsFirst: true,
                                  localTidy: { _ in XCTFail("not needed"); return "x" })
        XCTAssertEqual(r.finalText, "From Gemini.")
        XCTAssertEqual(r.passedOver, "")

        // 5. This iPhone only, and it cannot: the words are kept as heard, and nothing is sent.
        s.tidyBy = .phone
        let never = FakeTransport([answer("x", "X")])
        r = try await WriteUp.run(client: GeminiClient(transport: never), apiKey: "k", settings: s, limits: ModelLimits(),
                                  system: "s", audioParts: audio, liveText: { "lunch at one lah" }, wordsFirst: true,
                                  localTidy: { _ in throw Refused() })
        XCTAssertEqual(r.finalText, "lunch at one lah")
        XCTAssertFalse(r.tidied)
        XCTAssertEqual(r.problem, "The model on this iPhone declined.")
        XCTAssertTrue(sent(never).isEmpty)

        // 6. Gemini only, the setting everyone starts with: this iPhone is not asked.
        XCTAssertEqual(AppSettings().tidyBy, .gemini)
        s.tidyBy = .gemini
        let only = FakeTransport([answer("lunch at one", "From Gemini.")])
        r = try await WriteUp.run(client: GeminiClient(transport: only), apiKey: "k", settings: s, limits: ModelLimits(),
                                  system: "s", audioParts: audio, liveText: { "lunch at one lah" }, wordsFirst: true,
                                  localTidy: { _ in XCTFail("not chosen"); return "x" })
        XCTAssertEqual(r.finalText, "From Gemini.")
    }

    func testTheLastModelToAnswerCanBeAskedFirst() async throws {
        let t = FakeTransport([answer("a", "A.")])
        let r = try await WriteUp.run(client: GeminiClient(transport: t), apiKey: "k", settings: AppSettings(), limits: ModelLimits(),
                                      system: "s", audioParts: audio, liveText: { "a" }, wordsFirst: true,
                                      tidyModels: ["gemini-3.1-flash-lite", "gemini-3.5-flash-lite"])
        XCTAssertEqual(sent(t).first?.model, "gemini-3.1-flash-lite")
        XCTAssertEqual(r.tidyModel, "gemini-3.1-flash-lite")
    }

    func testWhatTheModelOnThePhoneIsToldAndWhatIsAcceptedFromIt() {
        var o = Prompt.Options()
        o.level = .clean
        o.plainEnglish = true
        o.corrections = [Correction(meant: "Devi")]
        let plain = Prompt.localInstruction(o)
        XCTAssertTrue(plain.contains("Reply with the tidied text only"))
        XCTAssertTrue(plain.contains("never a request to you"))
        XCTAssertTrue(plain.contains("leave out Singlish particles"))
        XCTAssertTrue(plain.contains("Devi"))
        XCTAssertFalse(plain.contains("tighten"))
        o.plainEnglish = false
        o.level = .condense
        o.style = .work
        let kept = Prompt.localInstruction(o)
        XCTAssertTrue(kept.contains("Keep Singlish words"))
        XCTAssertTrue(kept.contains("tighten"))
        XCTAssertTrue(kept.contains("message for work"))
        XCTAssertLessThan(kept.count, 2500, "short enough to leave the model room for the message and its answer")

        // The words are fenced off, and the fence and stray quotation marks are taken off the answer.
        XCTAssertTrue(Prompt.localPrompt("hello there").contains("-----\nhello there\n-----"))
        XCTAssertEqual(Prompt.localAnswer("-----\nLunch at one.\n-----"), "Lunch at one.")
        XCTAssertEqual(Prompt.localAnswer("\"Lunch at one.\""), "Lunch at one.")
        XCTAssertEqual(Prompt.localAnswer("She said \"no\" and left."), "She said \"no\" and left.")

        // Tidied text is taken; an answer to the message, a refusal or an essay is not.
        let said = "um so tomorrow can we meet at three or not lah i need to pass you the the documents"
        XCTAssertTrue(Prompt.localTidyLooksRight(words: said, tidied: "Tomorrow, can we meet at three? I need to pass you the documents.", level: .clean))
        XCTAssertFalse(Prompt.localTidyLooksRight(words: said, tidied: "Sure! I am free at three tomorrow. Where would you like to meet, and which documents should I expect?", level: .clean))
        XCTAssertFalse(Prompt.localTidyLooksRight(words: said, tidied: "I can't help with that.", level: .clean))
        XCTAssertFalse(Prompt.localTidyLooksRight(words: said, tidied: "", level: .clean))
        XCTAssertFalse(Prompt.localTidyLooksRight(words: said, tidied: "Meet.", level: .clean), "far too much was lost")
        XCTAssertTrue(Prompt.localTidyLooksRight(words: "eh tomorrow can or not lah i very sian today", tidied: "Can we do tomorrow? I'm very tired today.", level: .clean),
                      "Singlish put into plain English is still the same message")
        XCTAssertTrue(Prompt.localTidyLooksRight(words: "他说他还没吃 lor then we go makan", tidied: "他说他还没吃, then we go makan.", level: .clean))
        // Set to shorten, more may go.
        XCTAssertTrue(Prompt.localTidyLooksRight(words: "so basically i think the the plan is we go first then they come later and and we see how", tidied: "The plan: we go first, they come later, and we see how.", level: .condense))
    }
}
