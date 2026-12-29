import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct GeminiError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case key, quota, busy, model, blocked, network, timeout, shape, bad, empty
    }

    public var kind: Kind
    public var message: String
    public var detail: String
    public var retryAfterSec: Int
    public var daily: Bool
    /// Models that said their free daily limit is used up, on the way to this error.
    public var dailyLimited: [String] = []

    public init(_ kind: Kind, _ message: String, detail: String = "", retryAfterSec: Int = 0, daily: Bool = false) {
        self.kind = kind
        self.message = message
        self.detail = detail
        self.retryAfterSec = retryAfterSec
        self.daily = daily
    }

    public var errorDescription: String? { message }

    /// Worth trying the backup model for these.
    var retryOnOtherModel: Bool {
        kind == .quota || kind == .busy || kind == .model || kind == .timeout
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        #if canImport(FoundationNetworking)
        // Linux (used only by the command-line accent test).
        return try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0))
                }
            }.resume()
        }
        #else
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, code)
        #endif
    }
}

public struct GeminiResult: Equatable, Sendable {
    public var transcript: String
    public var finalText: String
    public var structured: Bool
    public var model: String
    public var variant: String
    public var truncated: Bool
    public var fallbackFrom: [String]
    /// Models tried first that said their free daily limit is used up.
    public var dailyLimited: [String] = []
}

/// Gemini client using models.generateContent with inline audio.
///
/// Which request shape each model accepted, kept beyond the life of one client. The
/// keyboard makes a new client for every dictation; without this, each one would send
/// its request in the shapes the model rejects before the one it accepts, and for a
/// recording that means uploading the sound more than once.
public final class ShapeMemory: @unchecked Sendable {
    public static let shared = ShapeMemory()
    private let lock = NSLock()
    private var known: [String: String] = [:]
    private var defaults: UserDefaults?
    private var key = ""

    public init() {}

    /// Keeps what is learned in `defaults`, so it also outlives the process.
    public func attach(_ defaults: UserDefaults, key: String) {
        lock.lock(); defer { lock.unlock() }
        guard self.defaults == nil else { return }
        self.defaults = defaults
        self.key = key
        if let saved = defaults.dictionary(forKey: key) as? [String: String] {
            for (model, shape) in saved where known[model] == nil { known[model] = shape }
        }
    }

    public func shape(for model: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return known[model]
    }

    public func note(_ shape: String, for model: String) {
        lock.lock(); defer { lock.unlock() }
        guard known[model] != shape else { return }
        known[model] = shape
        defaults?.set(known, forKey: key)
    }
}

/// Google has renamed the JSON-output and thinking settings between model
/// generations, so each request walks a short ladder of equivalent request
/// shapes and remembers which one a model accepted.
public actor GeminiClient {
    public static let defaultBase = "https://generativelanguage.googleapis.com/v1beta"

    private let transport: HTTPTransport
    private var base: String
    private let memory: ShapeMemory

    /// `memory`: where accepted request shapes are remembered. Left out, they are
    /// remembered for the life of this client only.
    public init(transport: HTTPTransport = URLSessionTransport(), base: String = "", memory: ShapeMemory? = nil) {
        self.transport = transport
        self.base = base.isEmpty ? GeminiClient.defaultBase : base
        self.memory = memory ?? ShapeMemory()
    }

    public func setBase(_ value: String) {
        base = value.isEmpty ? GeminiClient.defaultBase : value
    }

    struct Variant {
        var id: String
        var config: [String: Any]
    }

    /// `finalOnly`: the answer holds the text to type and nothing else. The words are
    /// already in hand when text is being tidied, and writing them out again takes as
    /// long as writing the tidied text does.
    static func variants(thinking: String, finalOnly: Bool = false) -> [Variant] {
        let baseCfg: [String: Any] = ["temperature": 0, "maxOutputTokens": 8192]
        let think: [String: Any]? = (thinking.isEmpty || thinking == "default") ? nil : ["thinkingConfig": ["thinkingLevel": thinking]]
        let modern: [String: Any] = ["responseFormat": ["text": ["mimeType": "application/json",
                                                                 "schema": finalOnly ? Prompt.finalOnlySchema : Prompt.responseSchema]]]
        let legacy: [String: Any] = ["responseMimeType": "application/json",
                                     "responseSchema": finalOnly ? Prompt.legacyFinalOnlySchema : Prompt.legacyResponseSchema]
        func merge(_ parts: [String: Any]...) -> [String: Any] {
            var out = baseCfg
            for p in parts { for (k, v) in p { out[k] = v } }
            return out
        }
        // The shape the models of today accept comes first (measured against Gemini's
        // Flash-Lite models, December 2026); the others are there for models that differ.
        var list: [Variant] = []
        if let t = think { list.append(Variant(id: "legacy+think", config: merge(legacy, t))) }
        list.append(Variant(id: "legacy", config: merge(legacy)))
        if let t = think { list.append(Variant(id: "modern+think", config: merge(modern, t))) }
        list.append(Variant(id: "modern", config: merge(modern)))
        list.append(Variant(id: "json", config: merge(["responseMimeType": "application/json"])))
        list.append(Variant(id: "plain", config: baseCfg))
        return list
    }

    static func looksLikeShapeProblem(_ msg: String) -> Bool {
        let m = msg.lowercased()
        let needles = ["unknown name", "cannot find field", "invalid json payload", "thinking", "response_format", "response_schema",
                       "response_mime", "responseformat", "responseschema", "responsemime", "json mode", "is not supported", "unsupported"]
        return needles.contains { m.contains($0) }
    }

    static func flat(_ s: String, max: Int = 180) -> String {
        let parts = s.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\t" })
        return String(parts.joined(separator: " ").prefix(max))
    }

    static func classify(status: Int, body: [String: Any]?) -> GeminiError {
        let err = body?["error"] as? [String: Any] ?? [:]
        let msg = (err["message"] as? String) ?? "HTTP \(status)"
        let st = (err["status"] as? String) ?? ""
        if (status == 400 && msg.lowercased().contains("api key")) || status == 401 {
            return GeminiError(.key, "Gemini rejected the API key. Check it in Settings.", detail: msg)
        }
        if status == 403 {
            return GeminiError(.key, "This API key is not allowed to use that model (or Gemini is not available in your location).", detail: msg)
        }
        if status == 404 {
            return GeminiError(.model, "Gemini does not recognise that model name.", detail: msg)
        }
        if status == 429 || st == "RESOURCE_EXHAUSTED" {
            var retry = 0
            if let details = err["details"] as? [[String: Any]] {
                for d in details {
                    if let delay = d["retryDelay"] as? String, delay.hasSuffix("s"), let v = Double(delay.dropLast()) {
                        retry = Int(v.rounded(.up))
                    }
                }
            }
            var all = msg
            if let d = try? JSONSerialization.data(withJSONObject: err, options: []), let s = String(data: d, encoding: .utf8) { all = s }
            let lower = all.lowercased()
            let daily = lower.contains("perday") || lower.contains("per day") || lower.contains("per_day") || lower.contains("daily")
            return GeminiError(.quota, daily ? "The free daily quota for this model is used up." : "Too many requests just now. Gemini asked to slow down.",
                               detail: msg, retryAfterSec: retry, daily: daily)
        }
        if status >= 500 {
            return GeminiError(.busy, "Gemini is busy or having problems right now.", detail: msg)
        }
        if status == 400 && looksLikeShapeProblem(msg) {
            return GeminiError(.shape, msg, detail: msg)
        }
        return GeminiError(.bad, "Gemini could not process the request: \(flat(msg))", detail: msg)
    }

    static func extractText(_ body: [String: Any]) throws -> (text: String, finish: String) {
        guard let cand = (body["candidates"] as? [[String: Any]])?.first else {
            if let fb = body["promptFeedback"] as? [String: Any], let br = fb["blockReason"] as? String {
                throw GeminiError(.blocked, "Gemini declined this recording (\(br)).")
            }
            throw GeminiError(.empty, "Gemini returned nothing.")
        }
        let finish = (cand["finishReason"] as? String) ?? ""
        let parts = ((cand["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        var text = ""
        for p in parts {
            if (p["thought"] as? Bool) == true { continue }
            if let t = p["text"] as? String { text += t }
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let f = finish.uppercased()
            if f.contains("SAFETY") || f.contains("PROHIBITED") || f.contains("BLOCK") || f.contains("RECITATION") {
                throw GeminiError(.blocked, "Gemini declined this recording (\(finish)).")
            }
            throw GeminiError(.empty, finish.isEmpty ? "Gemini returned nothing." : "Gemini returned nothing (\(finish)).")
        }
        return (text, finish)
    }

    /// Accepts strict JSON, JSON wrapped in a code fence, JSON inside other
    /// text, or plain text.
    public static func parseResult(_ raw: String) -> (transcript: String, finalText: String, structured: Bool) {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") && t.hasSuffix("```") && t.count >= 6 {
            var inner = String(t.dropFirst(3).dropLast(3))
            if inner.lowercased().hasPrefix("json") { inner = String(inner.dropFirst(4)) }
            t = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func object(_ s: String) -> [String: Any]? {
            guard let d = s.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: d, options: [])) as? [String: Any]
        }
        var obj = object(t)
        if obj == nil, let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}"), a < b {
            obj = object(String(t[a...b]))
        }
        if let o = obj {
            let tr = ((o["transcript"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fi = ((o["final"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (tr.isEmpty ? fi : tr, fi.isEmpty ? tr : fi, true)
        }
        // An answer cut off part-way (too long, or the connection dropped) is not valid
        // JSON. Read what it holds, so that the words are typed and never the brackets.
        if t.hasPrefix("{"), t.contains("\"transcript\"") || t.contains("\"final\"") {
            let tr = cutOffValue("transcript", in: t).trimmingCharacters(in: .whitespacesAndNewlines)
            let fi = cutOffValue("final", in: t).trimmingCharacters(in: .whitespacesAndNewlines)
            return (tr.isEmpty ? fi : tr, fi.isEmpty ? tr : fi, true)
        }
        return (t, t, false)
    }

    /// The text of one field of a JSON object that may stop before its end.
    static func cutOffValue(_ key: String, in text: String) -> String {
        guard let found = text.range(of: "\"\(key)\"") else { return "" }
        var rest = text[found.upperBound...].drop { $0 == " " || $0 == "\n" || $0 == "\t" }
        guard rest.first == ":" else { return "" }
        rest = rest.dropFirst().drop { $0 == " " || $0 == "\n" || $0 == "\t" }
        guard rest.first == "\"" else { return "" }
        rest = rest.dropFirst()
        var out = ""
        var escaped = false
        var index = rest.startIndex
        while index < rest.endIndex {
            let c = rest[index]
            index = rest.index(after: index)
            if escaped {
                escaped = false
                switch c {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": break
                case "u":
                    // Four hex digits; a cut-off or odd one is left out.
                    let end = rest.index(index, offsetBy: 4, limitedBy: rest.endIndex) ?? rest.endIndex
                    if rest.distance(from: index, to: end) == 4, let code = UInt32(rest[index..<end], radix: 16), let scalar = Unicode.Scalar(code) {
                        out.unicodeScalars.append(scalar)
                    }
                    index = end
                default: out.append(c)
                }
            } else if c == "\\" {
                escaped = true
            } else if c == "\"" {
                return out
            } else {
                out.append(c)
            }
        }
        return out
    }

    private func post(model: String, apiKey: String, payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let encoded = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        guard let url = URL(string: "\(base)/models/\(encoded):generateContent") else {
            throw GeminiError(.bad, "The Gemini address is not valid.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
        let data: Data
        let status: Int
        do {
            (data, status) = try await transport.send(req)
        } catch let e as GeminiError {
            throw e
        } catch let e as URLError where e.code == .timedOut {
            throw GeminiError(.timeout, "Gemini took too long to answer.")
        } catch is CancellationError {
            throw GeminiError(.network, "Cancelled.")
        } catch {
            throw GeminiError(.network, "Could not reach Gemini. Check your internet connection.", detail: error.localizedDescription)
        }
        let body = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
        if status < 200 || status >= 300 { throw GeminiClient.classify(status: status, body: body) }
        guard let b = body else { throw GeminiError(.empty, "Gemini returned an unreadable answer.") }
        return b
    }

    public func generateOnce(apiKey: String, model: String, system: String, parts: [Prompt.Part], thinking: String = "low",
                             finalOnly: Bool = false, timeout: TimeInterval = 90) async throws -> GeminiResult {
        if apiKey.isEmpty { throw GeminiError(.key, "Add your Gemini API key in Settings first.") }
        var all = GeminiClient.variants(thinking: thinking, finalOnly: finalOnly)
        // The shape this model accepted last time goes first; the rest follow in their usual
        // order, so a model that has changed its mind is still served.
        if let known = memory.shape(for: model), let i = all.firstIndex(where: { $0.id == known }), i > 0 {
            all.insert(all.remove(at: i), at: 0)
        }
        var lastShape: GeminiError?
        for v in all {
            let payload: [String: Any] = [
                "system_instruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": parts.map { $0.json }]],
                "generationConfig": v.config
            ]
            do {
                let body = try await post(model: model, apiKey: apiKey, payload: payload, timeout: timeout)
                memory.note(v.id, for: model)
                let ex = try GeminiClient.extractText(body)
                let parsed = GeminiClient.parseResult(ex.text)
                return GeminiResult(transcript: parsed.transcript, finalText: parsed.finalText, structured: parsed.structured, model: model,
                                    variant: v.id, truncated: ex.finish == "MAX_TOKENS", fallbackFrom: [])
            } catch let e as GeminiError where e.kind == .shape {
                lastShape = e
                continue
            }
        }
        let why = lastShape?.detail ?? "unknown reason"
        throw GeminiError(.bad, "Gemini rejected the request: \(GeminiClient.flat(why))", detail: why)
    }

    /// Moves to the next model when the current one is over quota, busy,
    /// missing or too slow. `within` caps the whole of it: once that long has
    /// passed no further model is started, and each is given only what is left.
    public func generate(apiKey: String, models: [String], system: String, parts: [Prompt.Part], thinking: String = "low",
                         finalOnly: Bool = false,
                         timeout: TimeInterval = 90, within total: TimeInterval? = nil) async throws -> GeminiResult {
        let began = Date()
        var unique: [String] = []
        for m in models where !m.isEmpty && !unique.contains(m) { unique.append(m) }
        if unique.isEmpty { throw GeminiError(.model, "Choose a Gemini model in Settings.") }
        var tried: [String] = []
        var limited: [String] = []
        var last: GeminiError?
        for m in unique {
            var allowed = timeout
            if let total = total {
                let left = total - Date().timeIntervalSince(began)
                // Not worth starting a model with under two seconds to answer in.
                if let e = last, left < 2 { throw e }
                allowed = min(timeout, max(left, 2))
            }
            do {
                var r = try await generateOnce(apiKey: apiKey, model: m, system: system, parts: parts, thinking: thinking,
                                               finalOnly: finalOnly, timeout: allowed)
                r.fallbackFrom = tried
                r.dailyLimited = limited
                return r
            } catch let caught as GeminiError {
                var e = caught
                tried.append(m)
                if e.kind == .quota && e.daily { limited.append(m) }
                e.dailyLimited = limited
                last = e
                if !e.retryOnOtherModel { throw e }
            }
        }
        throw last ?? GeminiError(.bad, "Gemini could not process the request.")
    }

    private struct Raced: @unchecked Sendable {
        var who: Int
        var answer: GeminiResult?
        var failure: Error?
    }

    /// For requests that should be quick. Gemini's free tier now and then sits on a request
    /// for many seconds while the next model would have answered at once. The models are
    /// asked in order as in `generate`; if no answer has come after `hedgeAfter`, the same
    /// request also goes to them starting from the second, and the first good answer wins.
    public func hedged(apiKey: String, models: [String], system: String, parts: [Prompt.Part], thinking: String = "low",
                       hedgeAfter: TimeInterval, timeout: TimeInterval = 90, within total: TimeInterval? = nil) async throws -> GeminiResult {
        var unique: [String] = []
        for m in models where !m.isEmpty && !unique.contains(m) { unique.append(m) }
        guard unique.count > 1, hedgeAfter > 0 else {
            return try await generate(apiKey: apiKey, models: models, system: system, parts: parts, thinking: thinking, timeout: timeout, within: total)
        }
        let first = unique
        let second = [unique[1], unique[0]] + unique.dropFirst(2)
        return try await withThrowingTaskGroup(of: Raced.self) { group in
            group.addTask {
                do {
                    let r = try await self.generate(apiKey: apiKey, models: first, system: system, parts: parts, thinking: thinking,
                                                    timeout: timeout, within: total)
                    return Raced(who: 0, answer: r, failure: nil)
                } catch {
                    return Raced(who: 0, answer: nil, failure: error)
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(hedgeAfter * 1_000_000_000))
                    let r = try await self.generate(apiKey: apiKey, models: second, system: system, parts: parts, thinking: thinking,
                                                    timeout: timeout, within: total.map { max(2, $0 - hedgeAfter) })
                    return Raced(who: 1, answer: r, failure: nil)
                } catch {
                    return Raced(who: 1, answer: nil, failure: error)
                }
            }
            var firstFailure: Error?
            for try await raced in group {
                if let r = raced.answer {
                    group.cancelAll()
                    return r
                }
                let error: Error = raced.failure ?? GeminiError(.bad, "Gemini could not process the request.")
                // The first has by then been through every model itself: there is nothing
                // the second could add. If it is the second that failed, the first carries on.
                if raced.who == 0 {
                    group.cancelAll()
                    throw error
                }
                firstFailure = firstFailure ?? error
            }
            throw firstFailure ?? GeminiError(.bad, "Gemini could not process the request.")
        }
    }

    public func listModels(apiKey: String) async throws -> [String] {
        if apiKey.isEmpty { throw GeminiError(.key, "Add your Gemini API key in Settings first.") }
        guard let url = URL(string: "\(base)/models?pageSize=1000") else { throw GeminiError(.bad, "The Gemini address is not valid.") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let data: Data
        let status: Int
        do {
            (data, status) = try await transport.send(req)
        } catch {
            throw GeminiError(.network, "Could not reach Gemini. Check your internet connection.", detail: error.localizedDescription)
        }
        let body = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
        if status < 200 || status >= 300 { throw GeminiClient.classify(status: status, body: body) }
        let skip = ["tts", "image", "embedding", "imagen", "veo", "lyria", "live", "robotics", "aqa", "research", "banana", "omni", "antigravity"]
        var out: [String] = []
        for m in (body?["models"] as? [[String: Any]]) ?? [] {
            let methods = (m["supportedGenerationMethods"] as? [String]) ?? []
            guard methods.contains("generateContent"), let name = m["name"] as? String else { continue }
            let id = name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
            let lower = id.lowercased()
            if id.isEmpty || skip.contains(where: { lower.contains($0) }) { continue }
            out.append(id)
        }
        return out.sorted()
    }
}
