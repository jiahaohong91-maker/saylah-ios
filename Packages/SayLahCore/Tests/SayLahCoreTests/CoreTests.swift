import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SayLahCore

final class ScoreTests: XCTestCase {
    func testTokenizeSplitsChinesePerCharacterAndEnglishPerWord() {
        XCTAssertEqual(Score.tokenize("这个报价 too 贵了, can't lah!"), ["这", "个", "报", "价", "too", "贵", "了", "can't", "lah"])
        XCTAssertEqual(Score.tokenize("   "), [])
    }

    func testErrorRateCountsEdits() {
        let r = Score.errorRate(reference: "I think three thirty is better", hypothesis: "I think tree thirty is better")
        XCTAssertEqual(r.errors, 1)
        XCTAssertEqual(r.refTokens, 6)
        XCTAssertEqual(Score.suggestCorrections(r.ops), [CheckRow.Fix(heard: "tree", meant: "three")])
        XCTAssertEqual(Score.errorRate(reference: "Hello, World.", hypothesis: "hello world").errors, 0)
        XCTAssertEqual(Score.errorRate(reference: "a b c", hypothesis: "a c").errors, 1)
        XCTAssertEqual(Score.errorRate(reference: "a c", hypothesis: "a b c").errors, 1)
        XCTAssertEqual(Score.errorRate(reference: "", hypothesis: "").rate, 0)
        XCTAssertEqual(Score.errorRate(reference: "", hypothesis: "x").rate, 1)
        let zh = Score.errorRate(reference: "我们下午再谈", hypothesis: "我们下午在谈")
        XCTAssertEqual(zh.errors, 1)
        XCTAssertEqual(zh.refTokens, 6)
    }

    func testSuggestCorrectionsMergesNeighbours() {
        let r = Score.errorRate(reference: "ask Devi to cook", hypothesis: "ask day vee to cook")
        XCTAssertEqual(Score.suggestCorrections(r.ops), [CheckRow.Fix(heard: "day vee", meant: "devi")])
    }
}

final class SinglishTests: XCTestCase {
    func testEverySpellingOfAWordCountsAsTheSameWord() {
        XCTAssertEqual(Score.errorRate(reference: "Pai seh, I forgot lah", hypothesis: "paiseh i forgot la").errors, 0)
        XCTAssertEqual(Score.errorRate(reference: "Pai Sei ah", hypothesis: "Pai Seh ah").errors, 0)
        XCTAssertEqual(Score.errorRate(reference: "Wa lao eh, the queue so long", hypothesis: "Wah lau eh the queue so long").errors, 0)
        XCTAssertEqual(Score.errorRate(reference: "Kor Kor fetch me", hypothesis: "korkor fetch me").errors, 0)
        XCTAssertEqual(Score.errorRate(reference: "we tabao dinner", hypothesis: "we da bao dinner").errors, 0)
        XCTAssertEqual(Score.errorRate(reference: "Alamak, I forgot", hypothesis: "Oh no, I forgot").errors, 2, "a different word is still a mistake")
        XCTAssertEqual(Singlish.normalize(["please", "la", "don't"]), ["please", "lah", "don't"])
    }

    func testWordListIsConsistent() {
        var seen: [String: String] = [:]
        for term in Singlish.terms {
            for form in [term.spelling] + term.others {
                let key = form.lowercased().filter { $0.isLetter || $0 == " " }
                if let other = seen[key] { XCTAssertEqual(other, term.spelling, "\(form) is listed under two words") }
                seen[key] = term.spelling
            }
        }
        XCTAssertGreaterThan(Singlish.terms.count, 40)
    }

    func testGeminiIsToldTheWordsAndPracticeSentencesUseThem() {
        let instruction = Prompt.systemInstruction(Prompt.Options())
        for word in ["Kor Kor (older brother)", "Alamak", "Pai Seh", "Wa Lao Eh", "lah"] {
            XCTAssertTrue(instruction.contains(word), "\(word) is in the instructions")
        }
        XCTAssertTrue(instruction.contains("use the speaker's spelling"), "a person's own spelling wins")
        let practice = Sentences.builtIn.joined(separator: " ").lowercased()
        for word in ["kor kor", "alamak", "pai seh", "wa lao eh", "please lah"] {
            XCTAssertTrue(practice.contains(word), "\(word) is in a practice sentence")
        }
    }
}

final class PromptTests: XCTestCase {
    func testInstructionReflectsOptions() {
        var a = Prompt.Options()
        a.level = .verbatim
        a.style = .casual
        a.chineseScript = .pinyin
        let ta = Prompt.systemInstruction(a)
        XCTAssertTrue(ta.contains("identical to the \"transcript\""))
        XCTAssertFalse(ta.contains(Prompt.plainEnglishRule), "Singlish is kept unless plain English is asked for")
        XCTAssertFalse(Prompt.systemInstruction(Prompt.Options()).contains(Prompt.plainEnglishRule))

        // Plain English reaches every way of writing: exact words, chat, and notes.
        var plain = a
        plain.plainEnglish = true
        let exact = Prompt.systemInstruction(plain)
        XCTAssertTrue(exact.contains("with one change only"))
        XCTAssertTrue(exact.contains("Mandarin stays Mandarin"), "plain English must never turn into translating the Mandarin")
        XCTAssertTrue(exact.contains("\"Kor Kor\" stays \"Kor Kor\""))
        XCTAssertTrue(exact.contains(Prompt.plainEnglishRule))
        XCTAssertFalse(exact.contains("must be identical"))
        plain.level = .clean
        let chat = Prompt.systemInstruction(plain)
        XCTAssertTrue(chat.contains(Prompt.plainEnglishRule))
        XCTAssertFalse(chat.contains("including Singlish particles"), "chat style no longer asks for the Singlish to be kept")
        var keepChat = a
        keepChat.level = .clean
        XCTAssertTrue(Prompt.systemInstruction(keepChat).contains("including Singlish particles"))
        plain.note = true
        XCTAssertTrue(Prompt.systemInstruction(plain).contains(Prompt.plainEnglishRule))
        XCTAssertTrue(Prompt.plainEnglishRule.contains("Kor Kor"), "names and what people are called are kept")
        XCTAssertTrue(Prompt.plainEnglishRule.contains("never translate"), "Mandarin is left alone")

        // The setting: plain English everywhere unless the user chooses otherwise.
        var settings = AppSettings()
        XCTAssertEqual(settings.singlish, .plain)
        XCTAssertTrue(settings.writesPlainEnglish(in: .casual))
        settings.singlish = .workOnly
        XCTAssertTrue(settings.writesPlainEnglish(in: .work))
        XCTAssertFalse(settings.writesPlainEnglish(in: .neutral))
        settings.singlish = .keep
        XCTAssertFalse(settings.writesPlainEnglish(in: .work))
        let saved = try? JSONDecoder().decode(AppSettings.self, from: Data("{\"workStandardEnglish\":false}".utf8))
        XCTAssertEqual(saved?.singlish, .plain, "settings saved before this choice existed get the new default")
        let round = try? JSONDecoder().decode(AppSettings.self, from: (try? JSONEncoder().encode(settings)) ?? Data())
        XCTAssertEqual(round?.singlish, .keep)
        XCTAssertTrue(ta.contains("pinyin"))
        XCTAssertFalse(ta.contains("numbered list"))

        var b = Prompt.Options()
        b.level = .condense
        b.style = .work
        b.plainEnglish = true
        b.condenseMinWords = 80
        b.profile = "Sales\nmanager"
        b.corrections = [Correction(heard: "Davy", meant: "Devi", note: "a name"), Correction(meant: "")]
        let tb = Prompt.systemInstruction(b)
        XCTAssertTrue(tb.contains("longer than about 80 words"))
        XCTAssertTrue(tb.contains("tighten lightly"))
        XCTAssertTrue(tb.contains(Prompt.plainEnglishRule))
        XCTAssertTrue(tb.contains("Keep Singlish particles and grammar exactly as spoken"), "the transcript is still word for word")
        XCTAssertTrue(tb.contains("\"Devi\" (a name), which has been misheard as \"Davy\""))
        XCTAssertTrue(tb.contains("Sales manager"))

        var c = Prompt.Options()
        c.level = .clean
        let tc = Prompt.systemInstruction(c)
        XCTAssertTrue(tc.contains("Do NOT shorten"))
        XCTAssertTrue(tc.contains("numbered list"))
        XCTAssertTrue(tc.contains("Simplified"))
        XCTAssertFalse(tc.contains("Do not use digits"))
        c.numbersAsWords = true
        XCTAssertTrue(Prompt.systemInstruction(c).contains("Do not use digits"))
    }

    func testUserPartsPutReferencesFirst() {
        let p = Prompt.userParts(audioBase64: "TARGET", references: [
            Prompt.Reference(text: "hello lah", base64: "S1"),
            Prompt.Reference(text: "", base64: "x"),
            Prompt.Reference(text: "two", base64: "S2")
        ])
        var audio: [String] = []
        for part in p { if case .audio(let b, _) = part { audio.append(b) } }
        XCTAssertEqual(audio, ["S1", "S2", "TARGET"])
        if case .text(let first) = p[0] { XCTAssertTrue(first.contains("2 reference recordings")) } else { XCTFail("first part should be text") }
        let none = Prompt.userParts(audioBase64: "T", references: [])
        XCTAssertEqual(none.filter { if case .audio = $0 { return true } else { return false } }.count, 1)
    }
}

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Step {
        var status: Int
        var body: Any?
        var error: Error?
    }

    private let lock = NSLock()
    private var script: [Step]
    private var _requests: [URLRequest] = []

    init(_ script: [Step]) { self.script = script }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    func bodies() -> [[String: Any]] {
        requests.compactMap { r in
            guard let d = r.httpBody else { return nil }
            return (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any]
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let step: Step? = {
            lock.lock(); defer { lock.unlock() }
            _requests.append(request)
            return script.isEmpty ? nil : script.removeFirst()
        }()
        guard let s = step else { throw URLError(.badServerResponse) }
        if let e = s.error { throw e }
        let data = s.body == nil ? Data() : try JSONSerialization.data(withJSONObject: s.body!, options: [])
        return (data, s.status)
    }
}

func okBody(_ text: String) -> [String: Any] {
    ["candidates": [["content": ["parts": [["text": "thinking", "thought": true], ["text": text]]], "finishReason": "STOP"]]]
}

final class GeminiTests: XCTestCase {
    func testParseResultForms() {
        let a = GeminiClient.parseResult("{\"transcript\":\"a\",\"final\":\"b\"}")
        XCTAssertEqual(a.transcript, "a")
        XCTAssertEqual(a.finalText, "b")
        XCTAssertTrue(a.structured)
        XCTAssertEqual(GeminiClient.parseResult("```json\n{\"transcript\":\"a\",\"final\":\"b\"}\n```").finalText, "b")
        XCTAssertEqual(GeminiClient.parseResult("Sure: {\"transcript\":\"a\",\"final\":\"\"} done").finalText, "a")
        let plain = GeminiClient.parseResult("just text")
        XCTAssertEqual(plain.finalText, "just text")
        XCTAssertFalse(plain.structured)
        XCTAssertEqual(GeminiClient.parseResult("{\"final\":\"only\"}").transcript, "only")
    }

    func testWalksDownRequestShapesAndRemembers() async throws {
        let unknown: [String: Any] = ["error": ["message": "Invalid JSON payload received. Unknown name \"thinkingConfig\" at 'generation_config': Cannot find field."]]
        let t = FakeTransport([
            .init(status: 400, body: unknown),
            .init(status: 200, body: okBody("{\"transcript\":\"hi lah\",\"final\":\"Hi lah.\"}")),
            .init(status: 200, body: okBody("{\"transcript\":\"x\",\"final\":\"y\"}"))
        ])
        let c = GeminiClient(transport: t)
        let r = try await c.generate(apiKey: "k", models: ["m1"], system: "s", parts: [.text("p")], thinking: "low")
        XCTAssertEqual(r.finalText, "Hi lah.")
        XCTAssertEqual(r.variant, "legacy")
        XCTAssertEqual(t.requests.count, 2)
        XCTAssertEqual(t.requests[0].value(forHTTPHeaderField: "x-goog-api-key"), "k")
        XCTAssertTrue(t.requests[0].url?.absoluteString.hasSuffix("/v1beta/models/m1:generateContent") ?? false)
        let b = t.bodies()
        // The shape today's models accept is tried first: no request is wasted on the others.
        let first = b[0]["generationConfig"] as? [String: Any]
        XCTAssertEqual((first?["responseSchema"] as? [String: Any])?["type"] as? String, "OBJECT")
        XCTAssertNotNil(first?["thinkingConfig"])
        XCTAssertNil((b[1]["generationConfig"] as? [String: Any])?["thinkingConfig"])
        _ = try await c.generate(apiKey: "k", models: ["m1"], system: "s", parts: [], thinking: "low")
        XCTAssertEqual(t.requests.count, 3, "second request goes straight to the shape that worked")
        XCTAssertNil((t.bodies()[2]["generationConfig"] as? [String: Any])?["thinkingConfig"])
    }

    func testTheAcceptedShapeIsRememberedFromOneClientToTheNext() async throws {
        // The keyboard makes a new client for each dictation. Without a memory they share,
        // every dictation would send its request in the rejected shape first.
        let unknown: [String: Any] = ["error": ["message": "Invalid JSON payload received. Unknown name \"thinkingConfig\" at 'generation_config': Cannot find field."]]
        let ok = FakeTransport.Step(status: 200, body: okBody("{\"transcript\":\"a\",\"final\":\"A.\"}"))
        let memory = ShapeMemory()
        let first = FakeTransport([.init(status: 400, body: unknown), ok])
        _ = try await GeminiClient(transport: first, memory: memory).generate(apiKey: "k", models: ["m1"], system: "s", parts: [])
        XCTAssertEqual(first.requests.count, 2)
        XCTAssertEqual(memory.shape(for: "m1"), "legacy")

        let second = FakeTransport([ok])
        let r = try await GeminiClient(transport: second, memory: memory).generate(apiKey: "k", models: ["m1"], system: "s", parts: [])
        XCTAssertEqual(second.requests.count, 1, "a new client, and still nothing wasted")
        XCTAssertEqual(r.variant, "legacy")

        // A model that no longer takes the remembered shape is still served: the others are tried.
        let changed = FakeTransport([.init(status: 400, body: unknown), ok])
        memory.note("legacy+think", for: "m2")
        let again = try await GeminiClient(transport: changed, memory: memory).generate(apiKey: "k", models: ["m2"], system: "s", parts: [])
        XCTAssertEqual(again.variant, "legacy")
        XCTAssertEqual(memory.shape(for: "m2"), "legacy")

        // And it outlives the process when given somewhere to keep it.
        let suite = "saylah-shapes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = ShapeMemory()
        kept.attach(defaults, key: "shapes")
        kept.note("legacy+think", for: "m3")
        let reopened = ShapeMemory()
        reopened.attach(defaults, key: "shapes")
        XCTAssertEqual(reopened.shape(for: "m3"), "legacy+think")
    }

    func testFallsBackToBackupModelOnQuota() async throws {
        let quota: [String: Any] = ["error": ["status": "RESOURCE_EXHAUSTED", "message": "Quota exceeded", "details": [["retryDelay": "23s"]]]]
        let t = FakeTransport([.init(status: 429, body: quota), .init(status: 200, body: okBody("{\"transcript\":\"a\",\"final\":\"a\"}"))])
        let r = try await GeminiClient(transport: t).generate(apiKey: "k", models: ["main", "backup", "main"], system: "s", parts: [])
        XCTAssertEqual(r.model, "backup")
        XCTAssertEqual(r.fallbackFrom, ["main"])
    }

    func testErrorsAreClassified() async {
        func kind(_ steps: [FakeTransport.Step], key: String = "k", models: [String] = ["a", "b"]) async -> (GeminiError?, Int) {
            let t = FakeTransport(steps)
            do {
                _ = try await GeminiClient(transport: t).generate(apiKey: key, models: models, system: "s", parts: [])
                return (nil, t.requests.count)
            } catch let e as GeminiError {
                return (e, t.requests.count)
            } catch {
                return (nil, -1)
            }
        }
        let badKey = await kind([.init(status: 400, body: ["error": ["message": "API key not valid. Please pass a valid API key."]])])
        XCTAssertEqual(badKey.0?.kind, .key)
        XCTAssertEqual(badKey.1, 1, "a bad key is not retried on the backup model")
        let noKey = await kind([], key: "")
        XCTAssertEqual(noKey.0?.kind, .key)
        let net = await kind([.init(status: 0, body: nil, error: URLError(.notConnectedToInternet))], models: ["a"])
        XCTAssertEqual(net.0?.kind, .network)
        let slow = await kind([.init(status: 0, body: nil, error: URLError(.timedOut))], models: ["a"])
        XCTAssertEqual(slow.0?.kind, .timeout)
        let blocked = await kind([.init(status: 200, body: ["promptFeedback": ["blockReason": "SAFETY"]])], models: ["a"])
        XCTAssertEqual(blocked.0?.kind, .blocked)
        let daily = await kind([.init(status: 429, body: ["error": ["message": "limit: GenerateRequestsPerDayPerProjectPerModel-FreeTier"]])], models: ["a"])
        XCTAssertEqual(daily.0?.kind, .quota)
        XCTAssertEqual(daily.0?.daily, true)
        // Google also words the daily limit this way, with underscores.
        let dailyToo = await kind([.init(status: 429, body: ["error": ["message": "Quota exceeded for metric: generativelanguage.googleapis.com/generate_requests_per_model_per_day, limit: 100"]])], models: ["a"])
        XCTAssertEqual(dailyToo.0?.daily, true)
        let minute = await kind([.init(status: 429, body: ["error": ["message": "Quota exceeded for metric: generate_requests_per_model_per_minute"]])], models: ["a"])
        XCTAssertEqual(minute.0?.daily, false, "a per-minute limit is not a daily one")
        let odd = await kind([.init(status: 400, body: ["error": ["message": "Audio is too long"]])], models: ["a"])
        XCTAssertEqual(odd.0?.kind, .bad)
        XCTAssertTrue(odd.0?.message.contains("Audio is too long") ?? false)
    }

    func testListModelsKeepsTextModels() async throws {
        let t = FakeTransport([.init(status: 200, body: ["models": [
            ["name": "models/gemini-3.8-flash", "supportedGenerationMethods": ["generateContent"]],
            ["name": "models/gemini-3.8-flash-tts", "supportedGenerationMethods": ["generateContent"]],
            ["name": "models/gemini-embedding-2", "supportedGenerationMethods": ["embedContent"]],
            ["name": "models/gemini-3.5-transcribe", "supportedGenerationMethods": ["generateContent"]]
        ]])])
        let list = try await GeminiClient(transport: t).listModels(apiKey: "k")
        XCTAssertEqual(list, ["gemini-3.5-transcribe", "gemini-3.8-flash"])
    }
}

final class RulesAndStoreTests: XCTestCase {
    func testApplyAlwaysReplacesWholeWordsOnlyWhenMarked() {
        let c = [
            Correction(heard: "Davy", meant: "Devi", always: true),
            Correction(heard: "law", meant: "LOL", always: false),
            Correction(heard: "宝贝", meant: "Baobei", always: true)
        ]
        XCTAssertEqual(TextRules.applyAlways("Ask davy. The Davys know the law. 我的宝贝", corrections: c), "Ask Devi. The Davys know the law. 我的Baobei")
    }

    func testSentencesFromFile() {
        let text = "\u{FEFF}- First one lah\n2. Second one\n\n   \nx\nFirst one lah\n3) 第三句"
        XCTAssertEqual(TextRules.sentences(fromFile: text), ["First one lah", "Second one", "第三句"])
    }

    func testWavHeader() {
        let pcm = Data(repeating: 0, count: 32000)
        let wav = Wav.encode(pcm16: pcm)
        XCTAssertEqual(wav.count, 32044)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(wav[24], 0x80)
        XCTAssertEqual(wav[25], 0x3E, "16000 Hz little-endian")
        XCTAssertEqual(wav[22], 1, "mono")
        XCTAssertEqual(Wav.duration(wav: wav), 1.0, accuracy: 0.001)
    }

    func testSettingsDecodeToleratesMissingAndUnknownKeys() throws {
        let json = "{\"tidy\":\"condense\",\"somethingNew\":1,\"sampleCount\":\"bad\"}".data(using: .utf8)!
        let s = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertEqual(s.tidy, .condense)
        XCTAssertEqual(s.sampleCount, 8)
        XCTAssertEqual(s.model, "gemini-3.5-flash-lite")
        XCTAssertEqual(s.backupModel, "gemini-3.1-flash-lite")
        XCTAssertTrue(s.keyboardMic, "recording inside the keyboard is on unless switched off")
    }

    func testStorePersistsEverything() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sl-\(UUID().uuidString)", isDirectory: true)
        var st = FileStore(dir: dir)
        XCTAssertEqual(st.settings.tidy, .clean)
        st.update { $0.tidy = .condense; $0.historyDays = 1 }
        let e = st.addHistory(HistoryEntry(style: .casual, level: .clean, transcript: "hello lah", finalText: "hello lah"))
        st.addHistory(HistoryEntry(ts: Date().addingTimeInterval(-3 * 86400), style: .casual, level: .clean, transcript: "old", finalText: "old"))
        XCTAssertEqual(st.history.count, 1)
        XCTAssertEqual(st.searchHistory("HELLO").first?.id, e.id)
        XCTAssertEqual(st.searchHistory("zzz").count, 0)

        st.saveCorrection(Correction(heard: "Davy", meant: "Devi"))
        st.saveCorrection(Correction(heard: "davy", meant: "devi", note: "name"))
        XCTAssertEqual(st.corrections.count, 1)
        XCTAssertEqual(st.corrections.first?.note, "name")
        XCTAssertNil(st.saveCorrection(Correction(heard: "x", meant: "")))

        let a = st.addSample(text: "one", wav: Data("AAAA".utf8), durationSec: 2)!
        st.addSample(text: "two", wav: Data("BBBB".utf8), durationSec: 2)
        let a2 = st.addSample(text: "one", wav: Data("CCCC".utf8), durationSec: 3)!
        XCTAssertEqual(st.samples.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: st.samplePath(a.id).path), "re-recording replaces the old file")
        st.updateSample(id: a2.id) { $0.baselineErr = 0.5 }
        let picked = st.pickSamples(count: 5)
        XCTAssertEqual(picked.first?.text, "one", "worst-recognised sample goes first")
        XCTAssertEqual(picked.first?.base64, Data("CCCC".utf8).base64EncodedString())
        XCTAssertEqual(st.pickSamples(count: 5, excluding: a2.id).count, 1)
        XCTAssertEqual(st.pickSamples(count: 0).count, 0)

        st = FileStore(dir: dir)
        XCTAssertEqual(st.settings.tidy, .condense)
        XCTAssertEqual(st.samples.count, 2)
        XCTAssertEqual(st.corrections.count, 1)

        try "{broken".data(using: .utf8)!.write(to: dir.appendingPathComponent("history.json"))
        st = FileStore(dir: dir)
        XCTAssertEqual(st.history.count, 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("history.json.broken-") }, "broken file is kept aside")

        st.wipeAll()
        XCTAssertEqual(st.samples.count, 0)
        XCTAssertEqual(st.settings.tidy, .clean)
    }

    func testCheckSummaryRates() {
        let rows = [
            CheckRow(id: "1", text: "a", base: .init(text: "", errors: 2, tokens: 10, fixes: []), tuned: .init(text: "", errors: 1, tokens: 10, fixes: [])),
            CheckRow(id: "2", text: "b", base: .init(text: "", errors: 3, tokens: 10, fixes: []), tuned: nil)
        ]
        let s = CheckSummary(model: "m", rows: rows)
        XCTAssertEqual(s.sentences, 1)
        XCTAssertEqual(s.baseRate, 0.2, accuracy: 0.0001)
        XCTAssertEqual(s.tunedRate, 0.1, accuracy: 0.0001)
    }
}

final class NewFeatureTests: XCTestCase {
    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    func testSelfCorrectionsAndNotesAreInTheInstructions() {
        var clean = Prompt.Options()
        clean.level = .clean
        let t = Prompt.systemInstruction(clean)
        XCTAssertTrue(t.contains("no wait"), "the speaker can change their mind mid-sentence")
        XCTAssertTrue(t.contains("meet at 4 pm"))

        var exact = Prompt.Options()
        exact.level = .verbatim
        XCTAssertFalse(Prompt.systemInstruction(exact).contains("no wait"), "Exact words leaves the take-backs in")

        var note = Prompt.Options()
        note.note = true
        let n = Prompt.systemInstruction(note)
        XCTAssertTrue(n.contains("saved as a note"))
        XCTAssertTrue(n.contains("a short title"))
        XCTAssertTrue(n.contains("To do"))
        XCTAssertTrue(n.contains("Never add anything that was not said"))
        XCTAssertFalse(n.contains("typed straight into"))
    }

    func testSmartOrderStepsDownAndBackUp() {
        var s = AppSettings()
        XCTAssertTrue(s.smartModels)
        XCTAssertEqual(ModelPlan.chosen(s).first, "gemini-3.8-flash", "the most accurate model goes first")
        XCTAssertEqual(ModelPlan.chosen(s).count, 4)

        // 23 Dec, 7 pm in California: limits reset at midnight there, 8 am UTC.
        let now = date("2026-12-24T03:00:00Z")
        XCTAssertEqual(ModelPlan.nextReset(after: now), date("2026-12-24T08:00:00Z"))

        var limits = ModelLimits()
        XCTAssertTrue(limits.mark(["gemini-3.8-flash"], now: now))
        XCTAssertFalse(limits.mark(["gemini-3.8-flash"], now: now), "marking it again changes nothing")
        XCTAssertEqual(ModelPlan.order(s, limits: limits, now: now).first, "gemini-3.6-flash", "the limited model is skipped")
        XCTAssertEqual(ModelPlan.order(s, limits: limits, now: date("2026-12-24T08:00:01Z")).first, "gemini-3.8-flash", "after the reset it is used again")

        limits.mark(ModelPlan.smartChain, now: now)
        XCTAssertEqual(ModelPlan.order(s, limits: limits, now: now), ModelPlan.smartChain, "if every model is marked, all are tried anyway")

        s.smartModels = false
        s.model = "a"
        s.backupModel = "a"
        XCTAssertEqual(ModelPlan.order(s, limits: ModelLimits()), ["a"], "switched off, the user's own choice is used")
    }

    func testGenerateSaysWhichModelsHitTheirDailyLimit() async throws {
        let daily: [String: Any] = ["error": ["status": "RESOURCE_EXHAUSTED",
                                              "message": "Quota exceeded for metric: generate_content_free_tier_requests, limit: 20 (GenerateRequestsPerDayPerProjectPerModel-FreeTier)"]]
        let t = FakeTransport([.init(status: 429, body: daily), .init(status: 200, body: okBody("{\"transcript\":\"a\",\"final\":\"a\"}"))])
        let r = try await GeminiClient(transport: t).generate(apiKey: "k", models: ["best", "lite"], system: "s", parts: [])
        XCTAssertEqual(r.model, "lite")
        XCTAssertEqual(r.dailyLimited, ["best"])

        let t2 = FakeTransport([.init(status: 429, body: daily), .init(status: 429, body: daily)])
        do {
            _ = try await GeminiClient(transport: t2).generate(apiKey: "k", models: ["best", "lite"], system: "s", parts: [])
            XCTFail("both models are over their limit")
        } catch let e as GeminiError {
            XCTAssertEqual(e.dailyLimited, ["best", "lite"])
        }
    }

    func testWordListsCanBeSharedAndImported() {
        let mine = [Correction(heard: "Davy", meant: "Devi", note: "a name", always: true), Correction(meant: "Jalan Besar"), Correction(meant: "")]
        let back = WordList.parse(WordList.export(mine))
        XCTAssertEqual(back.map { $0.meant }, ["Devi", "Jalan Besar"])
        XCTAssertEqual(back[0].heard, "Davy")
        XCTAssertEqual(back[0].note, "a name")
        XCTAssertTrue(back[0].always)

        let typed = WordList.parse(Data("# family names\nDevi\nDavy => Devi\n\n  宝贝  \n".utf8))
        XCTAssertEqual(typed.map { $0.meant }, ["Devi", "Devi", "宝贝"])
        XCTAssertEqual(typed[1].heard, "Davy")
        XCTAssertTrue(WordList.parse(Data([0xFF, 0xFE, 0x00])).isEmpty, "a file that is not text adds nothing")
    }

    func testACorrectedDictationBecomesAVoiceSample() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sl-\(UUID().uuidString)", isDirectory: true)
        let st = FileStore(dir: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = Wav.encode(pcm16: Data(count: 16000 * 2 * 3))

        XCTAssertNil(st.learn(entryID: "e1", exactWords: "Devi will come", missed: 0.3), "nothing to learn from without the sound")
        st.saveRecentAudio(id: "e1", wav: wav)
        XCTAssertTrue(st.hasRecentAudio(id: "e1"))
        let first = try XCTUnwrap(st.learn(entryID: "e1", exactWords: "Devi will come", missed: 0.05))
        XCTAssertEqual(first.learned, true)
        XCTAssertEqual(first.durationSec, 3.0, accuracy: 0.01)
        XCTAssertEqual(first.baselineErr ?? 0, 0.2, accuracy: 0.001, "a corrected recording always counts as one Gemini found hard")
        XCTAssertEqual(st.samples.count, 1)

        // Correcting the same dictation again replaces the sample instead of adding another.
        st.learn(entryID: "e1", exactWords: "Devi will come later", missed: 0.5)
        XCTAssertEqual(st.samples.count, 1)
        XCTAssertEqual(st.samples.first?.text, "Devi will come later")
        XCTAssertEqual(st.pickSamples(count: 8).first?.text, "Devi will come later", "it is sent with later dictations")

        // Only the newest recordings are kept.
        for i in 0..<5 { st.saveRecentAudio(id: "n\(i)", wav: wav, keep: 3) }
        let kept = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("recent").path)) ?? []
        XCTAssertEqual(kept.count, 3)

        // A long recording is not used as a sample.
        st.saveRecentAudio(id: "long", wav: Wav.encode(pcm16: Data(count: 16000 * 2 * 40)))
        XCTAssertNil(st.learn(entryID: "long", exactWords: "too long", missed: 0.5))

        st.saveRecentAudio(id: "e2", wav: wav)
        st.deleteHistory(id: "e2")
        XCTAssertFalse(st.hasRecentAudio(id: "e2"), "deleting a dictation deletes its sound too")
    }
}

/// Live text while speaking: the messages to and from Gemini's streaming speech model.
final class LiveTextTests: XCTestCase {
    private func object(_ text: String) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]) ?? [:]
    }

    func testTheFirstMessageNamesTheModelAndTheWordsToExpect() {
        let words = LiveText.vocabulary(corrections: [Correction(heard: "Davy", meant: "Devi"), Correction(meant: "devi"), Correction(meant: " ")])
        XCTAssertEqual(words.first, "Devi", "the person's own words come first")
        XCTAssertEqual(words.filter { $0.lowercased() == "devi" }.count, 1, "no word is listed twice")
        XCTAssertTrue(words.contains("Kor Kor") && words.contains("Pai Seh"), "the Singlish list follows")
        XCTAssertLessThanOrEqual(words.count, 100, "Google advises about a hundred words at most")

        let setup = object(LiveText.setup(vocabulary: words))["setup"] as? [String: Any]
        XCTAssertEqual(setup?["model"] as? String, "models/gemini-3.5-transcribe-live")
        XCTAssertEqual((setup?["generationConfig"] as? [String: Any])?["responseModalities"] as? [String], ["TEXT"])
        let hearing = setup?["inputAudioTranscription"] as? [String: Any]
        XCTAssertEqual(hearing?["customVocabulary"] as? [String], words)
        XCTAssertEqual(hearing?["languageCodes"] as? [String], [], "no fixed language: English and Chinese may be mixed")
        XCTAssertEqual(hearing?["mode"] as? String, "VERBATIM")
        let detection = (setup?["realtimeInputConfig"] as? [String: Any])?["automaticActivityDetection"] as? [String: Any]
        XCTAssertEqual(detection?["disabled"] as? Bool, true, "the keyboard says when speech starts and ends; left to itself Google missed whole recordings")
    }

    func testSoundAndTheStartAndEndOfSpeech() {
        let pcm = Data([1, 2, 3, 4])
        let sound = (object(LiveText.sound(pcm))["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
        XCTAssertEqual(sound?["data"] as? String, pcm.base64EncodedString())
        XCTAssertEqual(sound?["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertNotNil((object(LiveText.speechStarts)["realtimeInput"] as? [String: Any])?["activityStart"])
        XCTAssertNotNil((object(LiveText.speechEnds)["realtimeInput"] as? [String: Any])?["activityEnd"])
    }

    func testTheAddressUsesTheKeyAndAnyCustomServer() {
        let google = LiveText.address(base: "", key: "abc 123")
        XCTAssertEqual(google?.scheme, "wss")
        XCTAssertEqual(google?.host, "generativelanguage.googleapis.com")
        XCTAssertEqual(google?.path, "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
        XCTAssertEqual(google?.query, "key=abc%20123")
        let custom = LiveText.address(base: "https://example.test:8443/v1beta", key: "k")
        XCTAssertEqual(custom?.host, "example.test")
        XCTAssertEqual(custom?.port, 8443)
        XCTAssertNil(LiveText.address(base: "http://plain.test", key: "k"), "never over an unprotected connection")
    }

    func testReadingWhatGoogleSends() {
        func read(_ json: String) -> [LiveText.Event] { LiveText.read(Data(json.utf8)) }
        XCTAssertEqual(read(#"{"setupComplete": {}}"#), [.ready])
        XCTAssertEqual(read(#"{"serverContent": {"interimInputTranscription": {"text": "Furthermore, I"}}}"#), [.guess("Furthermore, I")])
        XCTAssertEqual(read(#"{"serverContent": {"inputTranscription": {"text": "Furthermore, I have to."}}, "usageMetadata": {"totalTokenCount": 150}}"#),
                       [.settled("Furthermore, I have to.")])
        XCTAssertEqual(read(#"{"serverContent": {"generationComplete": true}}"#), [.done])
        XCTAssertEqual(read(#"{"serverContent": {}, "voiceActivity": {"type": "ACTIVITY_START", "audioOffset": "0s"}}"#), [])
        XCTAssertEqual(read(#"{"error": {"message": "Quota exceeded"}}"#), [.problem("Quota exceeded")])
        XCTAssertEqual(read("not json"), [])
    }

    func testThePageGrowsAsWordsArrive() {
        var page = LiveText.Page()
        XCTAssertTrue(page.isEmpty)
        page.apply(.guess("Lunch"))
        page.apply(.guess("Lunch at one"))
        XCTAssertEqual(page.text, "Lunch at one", "a new guess replaces the last one")
        XCTAssertEqual(page.settled, "", "a guess is shown but is not settled")
        page.apply(.settled("Lunch at one lah."))
        XCTAssertEqual(page.text, "Lunch at one lah.")
        page.apply(.guess("See you"))
        XCTAssertEqual(page.text, "Lunch at one lah. See you")
        XCTAssertEqual(page.settled, "Lunch at one lah.")
        page.apply(.settled("See you there."))
        XCTAssertEqual(page.settled, "Lunch at one lah. See you there.", "the next stretch is added after the first")
        page.apply(.settled("我们下午"))
        page.apply(.settled("再谈"))
        XCTAssertTrue(page.settled.hasSuffix("there. 我们下午再谈"), "no space is put between Chinese characters: \(page.settled)")

        // Seen in testing: in a silent moment Google guessed the word list itself.
        var quiet = LiveText.Page()
        quiet.apply(.guess("'Kor Kor', 'Jie Jie', 'Mei Mei', 'Alamak'"))
        XCTAssertEqual(quiet.text, "", "that is never shown")
        quiet.apply(.guess("hmm"))
        quiet.dropGuess()
        XCTAssertEqual(quiet.text, "")
    }

    func testALongDictationIsSentAsSeveralStretches() {
        func piece(loud: Bool) -> Data {
            var data = Data(capacity: LiveText.pieceBytes)
            for i in 0..<(LiveText.pieceBytes / 2) {
                var sample = (loud ? Int16(i % 2 == 0 ? 6000 : -6000) : Int16(0)).littleEndian
                withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
            }
            return data
        }
        XCTAssertGreaterThan(LiveText.loudness(piece(loud: true)), 0.1)
        XCTAssertEqual(LiveText.loudness(piece(loud: false)), 0)
        XCTAssertEqual(LiveText.loudness(Data()), 0)

        // Speaking without a break: a new stretch starts anyway at the upper limit.
        var steady = LiveText.Stretch()
        var splitAt = 0
        for n in 1...700 where splitAt == 0 {
            if steady.splitsAfter(piece(loud: true)) { splitAt = n }
        }
        XCTAssertEqual(splitAt, Int(LiveText.Stretch.atMost * 10))

        // With pauses: no split in the first part however long the pause, then at the first short pause.
        var paused = LiveText.Stretch()
        for _ in 0..<100 { XCTAssertFalse(paused.splitsAfter(piece(loud: false))) }
        for _ in 0..<360 { XCTAssertFalse(paused.splitsAfter(piece(loud: true))) }
        var quietPieces = 0
        while !paused.splitsAfter(piece(loud: false)) { quietPieces += 1 }
        XCTAssertEqual(quietPieces + 1, Int((LiveText.Stretch.pause * 10).rounded(.up)), "a short pause is enough once the stretch is long")
        XCTAssertEqual(paused.seconds, 0, "the next stretch starts from nothing")
    }

    func testTextFromAPhoneSpeechModelCanBeSentInsteadOfSound() {
        let parts = Prompt.userParts(heardText: "I am waiting for Don to come back\nfrom strata title bowl")
        XCTAssertFalse(parts.contains { if case .audio = $0 { return true } else { return false } }, "no sound is sent")
        let text = parts.compactMap { part -> String? in if case .text(let t) = part { return t } else { return nil } }.joined(separator: "\n")
        XCTAssertTrue(text.contains("No recording is attached"))
        XCTAssertTrue(text.contains("from strata title bowl"))
        XCTAssertTrue(text.contains("When you are not sure a word is wrong, keep it"))
        XCTAssertTrue(text.contains("Never add words"))
    }

    func testTheNewSwitchesAreOnByDefaultAndSurviveOlderSettings() throws {
        let fresh = AppSettings()
        XCTAssertTrue(fresh.liveText && fresh.holdToTalk)
        XCTAssertTrue(fresh.typeLiveFirst, "the words are typed the instant speech ends, and tidied after")
        XCTAssertFalse(fresh.rehear, "the recording is not sent to be heard again unless asked for")
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model": "gemini-3.5-flash-lite"}"#.utf8))
        XCTAssertTrue(old.liveText && old.typeLiveFirst && !old.rehear && old.holdToTalk, "settings saved before these existed get the defaults")
        // The switch was turned off for everyone under its old name, when the swap was slow.
        // That old value no longer counts: only a choice made under the new name does.
        let switchedOff = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"typeLiveFirst": false, "liveText": true}"#.utf8))
        XCTAssertTrue(switchedOff.typeLiveFirst)
        var off = AppSettings()
        off.liveText = false
        off.holdToTalk = false
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(off))
        XCTAssertFalse(back.liveText)
        XCTAssertFalse(back.holdToTalk)
        XCTAssertTrue(back.typeLiveFirst)
        off.typeLiveFirst = false
        off.rehear = true
        let chosen = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(off))
        XCTAssertFalse(chosen.typeLiveFirst)
        XCTAssertTrue(chosen.rehear)
    }
}
