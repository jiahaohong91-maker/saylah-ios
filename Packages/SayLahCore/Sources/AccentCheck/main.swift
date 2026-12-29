import Foundation
import SayLahCore

// Runs real recordings through the same instructions and Gemini client the
// app uses, and reports how many words came out wrong.
//
//   GEMINI_API_KEY=... swift run AccentCheck <folder>
//
// The folder holds WAV files and a manifest.json written by
// Tools/accent_samples.py. This is a measurement, not a pass/fail test.

struct Clip: Decodable {
    var file: String
    var text: String
    var source: String
    /// Words to send as "My words", the way a user would have taught them.
    var words: [String]?
    /// Words that should appear in the result, in any accepted spelling.
    var expect: [String]?
    /// Words the tidied text must contain, and must not contain: for
    /// sentences where the speaker changes their mind.
    var typed: [String]?
    var not_typed: [String]?
    /// What Whisper heard, when Tools/whisper_samples.py has been run on the folder.
    var whisper_small: String?
    var whisper_turbo: String?
}

struct Tally {
    var errors = 0
    var tokens = 0
    var clips = 0
}

/// Asks Gemini, waiting and trying again when it says to slow down or is busy.
func ask(_ client: GeminiClient, key: String, models: [String], system: String, parts: [Prompt.Part], thinking: String,
         finalOnly: Bool = false) async throws -> GeminiResult {
    var attempt = 0
    while true {
        do {
            return try await client.generate(apiKey: key, models: models, system: system, parts: parts, thinking: thinking, finalOnly: finalOnly)
        } catch let error as GeminiError {
            attempt += 1
            if error.kind == .quota && !error.daily && attempt < 4 {
                let wait = min(70, max(error.retryAfterSec, 20))
                say("  (Gemini asked to slow down; waiting \(wait) s)")
                try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
            } else if (error.kind == .busy || error.kind == .timeout) && attempt < 3 {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } else {
                throw error
            }
        }
    }
}

struct Outcome {
    var clip: Clip
    var model = ""
    var heard = ""
    var tidied = ""
    var errors = 0
    var tokens = 0
    var missing: [String] = []
    /// For change-of-mind sentences: what was wrong with the tidied text, or nil if it was right.
    var mindProblem: String?
    var problem = ""
}

/// Writes a line straight away, so the log shows progress while the test runs.
func say(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func stop(_ message: String) -> Never {
    say(message)
    exit(1)
}

func tokens(_ text: String) -> [String] {
    Singlish.normalize(Score.tokenize(text))
}

func contains(_ haystack: [String], _ needle: [String]) -> Bool {
    if needle.isEmpty { return true }
    if needle.count > haystack.count { return false }
    for start in 0...(haystack.count - needle.count) where Array(haystack[start..<(start + needle.count)]) == needle {
        return true
    }
    return false
}

func percent(_ errors: Int, _ total: Int) -> String {
    total == 0 ? "n/a" : String(format: "%.1f%%", Double(errors) / Double(total) * 100)
}

let arguments = CommandLine.arguments
let environment = ProcessInfo.processInfo.environment
guard arguments.count >= 2 || environment["SAYLAH_SHAPES"] == "1" else { stop("usage: AccentCheck <folder with manifest.json>") }
let folder = URL(fileURLWithPath: arguments.count >= 2 ? arguments[1] : ".", isDirectory: true)
let apiKey = (environment["GEMINI_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
guard !apiKey.isEmpty else { stop("GEMINI_API_KEY is not set.") }

let defaults = AppSettings()
let chosen = (environment["SAYLAH_MODEL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
// One model, or several separated by commas: the next one is used when the
// one before is over its limit, busy or unknown.
let named = chosen.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
let models = named.isEmpty ? ModelPlan.chosen(defaults) : named

// SAYLAH_SHAPES=1: does Gemini lay the words out properly when it is given
// text instead of sound (as it is after Whisper or the live text listened)?
// A spoken list, two topics, a long-winded message, mixed languages, a change
// of mind and a short message go through the app's own instructions.
if environment["SAYLAH_SHAPES"] == "1" {
    struct Shape {
        var name: String
        var level: TidyLevel
        var said: String
        var wants: String
        var check: (String) -> Bool
        /// Singlish written as plain English (the app's default), or kept as spoken.
        var plain = true
        var style: WritingStyle = .neutral
    }
    /// Whole words only, so that "lah" is not found inside another word.
    func hasWord(_ text: String, _ words: [String]) -> Bool {
        let found = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return words.contains { found.contains($0) }
    }
    func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    func numbered(_ text: String, _ count: Int) -> Bool {
        let all = lines(text)
        return (1...count).allSatisfy { n in all.contains { $0.hasPrefix("\(n). ") || $0.hasPrefix("\(n)) ") } }
    }
    let rambling = "so i was thinking about the dinner on saturday right and i think we should probably start a bit later because you know "
        + "devi can only reach at about seven thirty she told me she can only come at seven thirty so maybe we start later like seven thirty "
        + "instead of seven and then the other thing is the budget i think two hundred dollars is enough for the food i mean we dont need "
        + "more than that two hundred should be okay for everything and ya so basically start at seven thirty and budget two hundred "
        + "thats what i think lah and also someone needs to book the table can you book the table please"
    // Thinking aloud at work, the way people talk a plan through: one long breath, a point
    // made twice, "right?" after every clause, a stumble, Singlish grammar.
    let aloud = "check how many shops need to do by courier then we see how many can accept one combined delivery must be sent out "
        + "and also how many can how many don't need courier so we can also see how many we can just pack and send in one go "
        + "because the whole idea is that you have a lot of parcels right then you don't want to like if you have 50 parcels "
        + "then can't be like booking 50 times right then if you are able to pack the parcels all into one carton "
        + "then it's just one booking and then stick one label onto it then it's done"
    func aloudKept(_ out: String) -> Bool {
        let lower = out.lowercased()
        return lower.contains("50") && lower.contains("carton") && lower.contains("courier") && lower.contains("label")
    }
    func aloudProper(_ out: String) -> Bool {
        let lower = out.lowercased()
        return !lower.contains("right?") && !lower.contains("right,") && !lower.contains("how many can how many")
            && !lower.contains("can't be like") && !lower.contains("then it's done")
    }
    let shapes: [Shape] = [
        Shape(name: "Thinking aloud at work, clean up only", level: .clean, said: aloud,
              wants: "the stumble gone, nothing left out",
              check: { !$0.lowercased().contains("how many can how many") && aloudKept($0) }),
        Shape(name: "Thinking aloud at work, set to shorten", level: .condense, said: aloud,
              wants: "proper sentences, clearly shorter, still with 50 parcels, one carton, one booking, one label",
              check: { Double($0.count) < Double(aloud.count) * 0.8 && aloudKept($0) && aloudProper($0) }),
        Shape(name: "The same in Work style", level: .condense, said: aloud,
              wants: "proper sentences, clearly shorter, nothing left out",
              check: { Double($0.count) < Double(aloud.count) * 0.8 && aloudKept($0) && aloudProper($0) },
              style: .work),
        Shape(name: "A spoken list of three", level: .clean,
              said: "ok so for the proposal there are three parts to it number one we need to confirm the pricing with the vendor number two we need to get the timeline from the product team and number three legal has to review the contract before we send it out",
              wants: "a lead-in line, then 1. 2. 3. on their own lines",
              check: { numbered($0, 3) && !(lines($0).first ?? "").hasPrefix("1") && ($0.first?.isUppercase ?? false) }),
        Shape(name: "Two separate topics", level: .clean,
              said: "hi team quick update on the delivery the shipment arrived on time yesterday and everything was checked this morning so no issues there on a separate note the office will be closed next monday for the public holiday so if you need anything signed please send it to me by friday",
              wants: "two paragraphs with a blank line between",
              check: { $0.contains("\n\n") && !numbered($0, 2) }),
        Shape(name: "Long-winded, set to shorten", level: .condense, said: rambling,
              wants: "clearly shorter, still with 7:30, $200, Devi and the request to book the table",
              check: { out in
                  let lower = out.lowercased()
                  return Double(out.count) < Double(rambling.count) * 0.7 && (lower.contains("7:30") || lower.contains("7.30") || lower.contains("seven thirty"))
                      && lower.contains("200") && lower.contains("devi") && lower.contains("book")
              }),
        Shape(name: "A list in mixed Mandarin and English", level: .clean,
              said: "我们现在有两个问题 number one 价钱太贵了 number two delivery 太慢 客户一直在 complain",
              wants: "1. and 2. on their own lines, Mandarin left in Chinese characters",
              check: { numbered($0, 2) && $0.contains("价钱") && $0.lowercased().contains("delivery") }),
        Shape(name: "A change of mind", level: .clean,
              said: "lets meet on thursday no wait friday at ten in the morning",
              wants: "only Friday",
              check: { $0.lowercased().contains("friday") && !$0.lowercased().contains("thursday") && ($0.first?.isUppercase ?? false) }),
        Shape(name: "A short plain message", level: .clean,
              said: "can you send me the file later thanks",
              wants: "one line with a capital letter, not turned into a list or paragraphs",
              check: { !$0.contains("\n") && !numbered($0, 1) && $0.lowercased().contains("file") && ($0.first?.isUppercase ?? false) }),
        Shape(name: "Singlish chat, written as plain English", level: .clean,
              said: "wah today damn hot sia i dun feel like going out leh you all go ahead first lah later i see how then i let you know can or not",
              wants: "no wah, sia, leh, lah, dun or \"can or not\"; still about the heat and going out",
              check: { !hasWord($0, ["wah", "sia", "leh", "lah", "dun"]) && !$0.lowercased().contains("can or not") && $0.lowercased().contains("hot") && $0.lowercased().contains("out") },
              style: .casual),
        Shape(name: "Exact words, but in plain English", level: .verbatim,
              said: "wah the queue damn long sia i wait half an hour already then they say sold out liao",
              wants: "no wah, sia or liao; still half an hour and sold out",
              check: { !hasWord($0, ["wah", "sia", "liao"]) && $0.lowercased().contains("half an hour") && $0.lowercased().contains("sold out") }),
        Shape(name: "Plain English keeps names, dishes and Mandarin", level: .clean,
              said: "jie jie say she will tabao chicken rice for ah gong tonight lah 他说他还没吃 lor",
              wants: "Jie Jie, Ah Gong, chicken rice and the Mandarin kept; no lah, lor or tabao",
              check: { $0.lowercased().contains("jie jie") && $0.lowercased().contains("ah gong") && $0.lowercased().contains("chicken rice") && $0.contains("还没吃") && !hasWord($0, ["lah", "lor", "tabao"]) }),
        Shape(name: "Singlish kept when the setting says so", level: .clean,
              said: "eh tomorrow can or not lah i very sian today",
              wants: "lah and sian still there",
              check: { hasWord($0, ["lah"]) && hasWord($0, ["sian"]) },
              plain: false, style: .casual)
    ]
    let tidyModels = named.isEmpty ? ModelPlan.tidyOrder(defaults, limits: ModelLimits()) : named
    let shapeClient = GeminiClient()
    say("Laying out text with \(tidyModels.joined(separator: ", then ")). Gemini is given words, not sound.\n")
    // How long does tidying take, and what makes it quicker without spoiling it? Each case is
    // tidied three ways and timed: as the app does it now, with less thinking, and with less
    // thinking and only the text to type asked for.
    if environment["SAYLAH_TIDY_TRIALS"] == "1" {
        struct Way { var name: String; var thinking: String; var finalOnly: Bool }
        let ways = [Way(name: "now (both fields, low)", thinking: defaults.thinking, finalOnly: false),
                    Way(name: "both fields, minimal", thinking: "minimal", finalOnly: false),
                    Way(name: "final only, minimal", thinking: "minimal", finalOnly: true)]
        var table = "## How long tidying takes, three ways\n\n| Case | " + ways.map { $0.name }.joined(separator: " | ") + " |\n|---|" + ways.map { _ in "---|" }.joined() + "\n"
        var totals = [Double](repeating: 0, count: ways.count)
        var passes = [Int](repeating: 0, count: ways.count)
        var counted = [Int](repeating: 0, count: ways.count)
        for shape in shapes {
            var options = Prompt.Options()
            options.level = shape.level
            options.style = shape.style
            options.plainEnglish = shape.plain
            options.corrections = [Correction(meant: "Devi")]
            say("\(shape.name)")
            var row = "| \(shape.name) |"
            for (i, way) in ways.enumerated() {
                let began = Date()
                do {
                    // One attempt, no retries: a retry would be counted as time.
                    let r = try await shapeClient.generate(apiKey: apiKey, models: tidyModels, system: Prompt.systemInstruction(options),
                                                           parts: Prompt.userParts(heardText: shape.said, finalOnly: way.finalOnly),
                                                           thinking: way.thinking, finalOnly: way.finalOnly)
                    let took = Date().timeIntervalSince(began)
                    let ok = shape.check(r.finalText)
                    totals[i] += took
                    counted[i] += 1
                    if ok { passes[i] += 1 }
                    say("  \(way.name): \(String(format: "%.2f", took)) s, \(ok ? "yes" : "NO"), \(r.model), shape \(r.variant)\(r.fallbackFrom.isEmpty ? "" : ", after " + r.fallbackFrom.joined(separator: ", "))")
                    for line in r.finalText.components(separatedBy: "\n") { say("    | \(line)") }
                    row += " \(String(format: "%.2f", took)) s \(ok ? "yes" : "NO") |"
                } catch {
                    say("  \(way.name): FAILED after \(String(format: "%.2f", Date().timeIntervalSince(began))) s: \(error.localizedDescription)")
                    row += " failed |"
                }
                try? await Task.sleep(nanoseconds: 4_500_000_000)
            }
            table += row + "\n"
        }
        table += "| **Average, and how many came out right** |"
        for i in ways.indices {
            table += counted[i] == 0 ? " none answered |" : " \(String(format: "%.2f", totals[i] / Double(counted[i]))) s, \(passes[i]) of \(counted[i]) |"
        }
        table += "\n"
        say(table)
        if let path = environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(table.utf8))
            handle.closeFile()
        }
        exit(counted.reduce(0, +) == 0 ? 1 : 0)
    }

    var summary = "## Lists, paragraphs and long-winded speech, from text\n\n| Case | Wanted | Result | Model |\n|---|---|---|---|\n"
    var good = 0
    var answered = 0
    for shape in shapes {
        var options = Prompt.Options()
        options.level = shape.level
        options.style = shape.style
        options.plainEnglish = shape.plain
        options.corrections = [Correction(meant: "Devi")]
        say("\(shape.name)")
        say("  given:  \(shape.said)")
        do {
            let r = try await ask(shapeClient, key: apiKey, models: tidyModels, system: Prompt.systemInstruction(options),
                                  parts: Prompt.userParts(heardText: shape.said), thinking: defaults.thinking)
            answered += 1
            let ok = shape.check(r.finalText)
            if ok { good += 1 }
            say("  typed:")
            for line in r.finalText.components(separatedBy: "\n") { say("    | \(line)") }
            say("  wanted: \(shape.wants) -> \(ok ? "yes" : "NO") · \(r.model)\n")
            summary += "| \(shape.name) | \(shape.wants) | \(ok ? "yes" : "NO") | \(r.model) |\n"
        } catch {
            say("  FAILED: \(error.localizedDescription)\n")
            summary += "| \(shape.name) | \(shape.wants) | failed: \(error.localizedDescription) | |\n"
        }
        try? await Task.sleep(nanoseconds: 6_000_000_000)
    }
    summary += "\n\(good) of \(shapes.count) came out in the wanted shape.\n"
    say(summary)
    if let path = environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
        handle.seekToEndOfFile()
        handle.write(Data(summary.utf8))
        handle.closeFile()
    }
    exit(answered == 0 ? 1 : 0)
}

guard let manifest = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
      let listed = try? JSONDecoder().decode([Clip].self, from: manifest), !listed.isEmpty else {
    stop("No manifest.json with clips found in \(folder.path).")
}
// The Singlish sentences go first: a free key allows few requests a day, and
// these are the ones that test the word list.
let special = listed.filter { !($0.typed ?? []).isEmpty } + listed.filter { ($0.typed ?? []).isEmpty && !($0.expect ?? []).isEmpty }
let clips = special + listed.filter { ($0.typed ?? []).isEmpty && ($0.expect ?? []).isEmpty }

let client = GeminiClient()

// SAYLAH_COMPARE=1: Whisper on the phone against Gemini. For each recording:
// what Whisper heard by itself (two sizes), what Gemini heard from the sound,
// and what Gemini made of Whisper's text without hearing the sound.
if environment["SAYLAH_COMPARE"] == "1" {
    let methods = ["Whisper small, alone", "Whisper large-v3-turbo, alone", "Gemini hears the sound", "Whisper turbo, then Gemini"]
    var tallies: [String: [String: Tally]] = [:]
    var kinds: [String] = []
    var answeredBy: [String: Int] = [:]
    var limitReached = false
    var paired = 0
    // The most telling recordings first, in case the free allowance runs out part-way.
    let order = ["mix-", "nsc-part2", "nsc-part1", "nsc-part3", "synthetic-", "nsc-"]
    let withWhisper = listed.filter { !($0.whisper_turbo ?? "").isEmpty }
    var queue: [Clip] = []
    for prefix in order {
        for clip in withWhisper where clip.file.hasPrefix(prefix) && !queue.contains(where: { $0.file == clip.file }) { queue.append(clip) }
    }
    if queue.isEmpty { stop("No recording has Whisper's text. Run Tools/whisper_samples.py on the folder first.") }
    say("Comparing \(queue.count) recordings. Gemini models: \(models.joined(separator: ", then ")).\n")

    for (index, clip) in queue.enumerated() {
        if !kinds.contains(clip.source) { kinds.append(clip.source) }
        say("[\(index + 1)/\(queue.count)] \(clip.source) · \(clip.file)")
        say("  said:              \(clip.text)")
        var lines: [(String, String, Score.Result)] = []
        let small = clip.whisper_small ?? ""
        let turbo = clip.whisper_turbo ?? ""
        lines.append((methods[0], small, Score.errorRate(reference: clip.text, hypothesis: small)))
        lines.append((methods[1], turbo, Score.errorRate(reference: clip.text, hypothesis: turbo)))
        say("  Whisper small:     \(small)  [\(lines[0].2.errors) of \(lines[0].2.refTokens) wrong]")
        say("  Whisper turbo:     \(turbo)  [\(lines[1].2.errors) of \(lines[1].2.refTokens) wrong]")

        if !limitReached {
            do {
                var options = Prompt.Options()
                options.level = .clean
                options.style = .casual
                options.numbersAsWords = true
                options.corrections = (clip.words ?? []).map { Correction(meant: $0) }
                let system = Prompt.systemInstruction(options)
                let audio = try Data(contentsOf: folder.appendingPathComponent(clip.file))
                let heard = try await ask(client, key: apiKey, models: models, system: system,
                                          parts: Prompt.userParts(audioBase64: audio.base64EncodedString(), references: []), thinking: defaults.thinking)
                try? await Task.sleep(nanoseconds: 13_000_000_000)
                // The same model for both, so the only difference is hearing the sound or reading Whisper's text.
                let same = [heard.model] + models.filter { $0 != heard.model }
                let mended = try await ask(client, key: apiKey, models: same, system: system,
                                           parts: Prompt.userParts(heardText: turbo), thinking: defaults.thinking)
                let a = Score.errorRate(reference: clip.text, hypothesis: heard.transcript)
                let b = Score.errorRate(reference: clip.text, hypothesis: mended.transcript)
                say("  Gemini, sound:     \(heard.transcript)  [\(a.errors) of \(a.refTokens) wrong · \(heard.model)]")
                say("  Whisper + Gemini:  \(mended.transcript)  [\(b.errors) of \(b.refTokens) wrong · \(mended.model)]")
                if heard.model == mended.model {
                    lines.append((methods[2], heard.transcript, a))
                    lines.append((methods[3], mended.transcript, b))
                    answeredBy[heard.model, default: 0] += 1
                    paired += 1
                    // Only recordings with all four answers go into the table, so the columns compare like with like.
                    for (method, _, score) in lines {
                        var tally = tallies[method]?[clip.source] ?? Tally()
                        tally.errors += score.errors
                        tally.tokens += score.refTokens
                        tally.clips += 1
                        tallies[method, default: [:]][clip.source] = tally
                    }
                } else {
                    say("  (left out of the table: the two answers came from different models)")
                }
            } catch let error as GeminiError {
                say("  Gemini FAILED: \(error.localizedDescription)")
                if error.kind == .quota && error.daily {
                    limitReached = true
                    say("  The free daily limit is used up; the remaining recordings show Whisper only.")
                }
            } catch {
                say("  FAILED: \(error.localizedDescription)")
            }
            try? await Task.sleep(nanoseconds: 13_000_000_000)
        }
        say("")
    }

    var summary = "## Whisper on the phone against Gemini\n\n"
    summary += "\(paired) of \(queue.count) recordings got all four answers. Gemini model used: "
        + answeredBy.sorted { $0.value > $1.value }.map { "\($0.key) (\($0.value))" }.joined(separator: ", ") + ".\n\n"
    summary += "Words wrong:\n\n| Recordings | Count | " + methods.joined(separator: " | ") + " |\n|---|---|" + methods.map { _ in "---|" }.joined() + "\n"
    for kind in kinds {
        let count = tallies[methods[0]]?[kind]?.clips ?? 0
        if count == 0 { continue }
        summary += "| \(kind) | \(count) |"
        for method in methods {
            let t = tallies[method]?[kind] ?? Tally()
            summary += " \(percent(t.errors, t.tokens)) |"
        }
        summary += "\n"
    }
    summary += "| All | \(paired) |"
    for method in methods {
        let all = (tallies[method] ?? [:]).values
        summary += " \(percent(all.reduce(0) { $0 + $1.errors }, all.reduce(0) { $0 + $1.tokens })) |"
    }
    summary += "\n\nSome conversation recordings have a reference that covers only part of what is said, which inflates every column alike; read the side-by-side lines in the log as the real evidence.\n"
    say(summary)
    if let path = environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
        handle.seekToEndOfFile()
        handle.write(Data(summary.utf8))
        handle.closeFile()
    }
    exit(paired == 0 ? 1 : 0)
}

var outcomes: [Outcome] = []
say("Testing \(clips.count) recordings with \(models.joined(separator: ", then ")).\n")
var dailyLimitReached = false

for (index, clip) in clips.enumerated() {
    var outcome = Outcome(clip: clip)
    if dailyLimitReached {
        outcome.problem = "Not tried: the free daily limit was already used up."
        outcomes.append(outcome)
        continue
    }
    do {
        let audio = try Data(contentsOf: folder.appendingPathComponent(clip.file))
        var options = Prompt.Options()
        options.level = .clean
        options.style = .casual
        // Spelled-out numbers make the word counts fair; change-of-mind sentences are judged as the app would type them.
        options.numbersAsWords = (clip.typed ?? []).isEmpty
        options.corrections = (clip.words ?? []).map { Correction(meant: $0) }
        let system = Prompt.systemInstruction(options)
        let parts = Prompt.userParts(audioBase64: audio.base64EncodedString(), references: [])
        var attempt = 0
        var result: GeminiResult?
        while result == nil {
            do {
                result = try await client.generate(apiKey: apiKey, models: models, system: system, parts: parts, thinking: defaults.thinking)
            } catch let error as GeminiError {
                attempt += 1
                if error.kind == .quota && !error.daily && attempt < 4 {
                    let wait = min(70, max(error.retryAfterSec, 20))
                    say("  (Gemini asked to slow down; waiting \(wait) s)")
                    try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                } else if (error.kind == .busy || error.kind == .timeout) && attempt < 3 {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                } else {
                    throw error
                }
            }
        }
        if let r = result {
            outcome.heard = r.transcript
            outcome.model = r.model
            outcome.tidied = r.finalText
            let score = Score.errorRate(reference: clip.text, hypothesis: r.transcript)
            outcome.errors = score.errors
            outcome.tokens = score.refTokens
            let got = tokens(r.transcript)
            outcome.missing = (clip.expect ?? []).filter { !contains(got, tokens($0)) }
            if !(clip.typed ?? []).isEmpty || !(clip.not_typed ?? []).isEmpty {
                let typedText = r.finalText.lowercased()
                let absent = (clip.typed ?? []).filter { !typedText.contains($0.lowercased()) }
                let leftIn = (clip.not_typed ?? []).filter { typedText.contains($0.lowercased()) }
                var notes: [String] = []
                if !absent.isEmpty { notes.append("missing \(absent.joined(separator: ", "))") }
                if !leftIn.isEmpty { notes.append("still has \(leftIn.joined(separator: ", "))") }
                outcome.mindProblem = notes.isEmpty ? nil : notes.joined(separator: "; ")
                if notes.isEmpty { outcome.mindProblem = "" }
            }
        }
    } catch let error as GeminiError {
        outcome.problem = error.localizedDescription
        let detail = String(error.detail.replacingOccurrences(of: "\n", with: " ").prefix(240))
        if !detail.isEmpty { outcome.problem += " [Google said: \(detail)]" }
        if error.kind == .quota && error.daily { dailyLimitReached = true }
    } catch {
        outcome.problem = error.localizedDescription
    }
    outcomes.append(outcome)

    say("[\(index + 1)/\(clips.count)] \(clip.source) · \(clip.file)")
    say("  said:   \(clip.text)")
    if outcome.problem.isEmpty {
        say("  heard:  \(outcome.heard)")
        if outcome.tidied != outcome.heard { say("  typed:  \(outcome.tidied.replacingOccurrences(of: "\n", with: " / "))") }
        say("  wrong:  \(outcome.errors) of \(outcome.tokens) words (\(percent(outcome.errors, outcome.tokens))) · answered by \(outcome.model)")
        if !(clip.expect ?? []).isEmpty {
            say(outcome.missing.isEmpty ? "  Singlish words: all recognised" : "  Singlish words missed: \(outcome.missing.joined(separator: ", "))")
        }
        if let mind = outcome.mindProblem {
            say(mind.isEmpty ? "  Change of mind: handled, only the corrected version was typed" : "  Change of mind NOT handled: \(mind)")
        }
    } else {
        say("  FAILED: \(outcome.problem)")
    }
    say("")
    if dailyLimitReached {
        say("The free daily limit for \(models.joined(separator: " and ")) is used up, so the remaining recordings are skipped. It resets at midnight Pacific time (3 to 4 pm in Singapore).\n")
        continue
    }
    // A free key allows about five requests a minute.
    try? await Task.sleep(nanoseconds: 13_000_000_000)
}

let done = outcomes.filter { $0.problem.isEmpty }
var summary = "## Singapore accent test\n\n"
summary += "Model: \(models.joined(separator: ", then ")). \(done.count) of \(outcomes.count) recordings were transcribed.\n\n"
summary += "| Recordings | Count | Words wrong |\n|---|---|---|\n"
var sources: [String] = []
for o in outcomes where !sources.contains(o.clip.source) { sources.append(o.clip.source) }
for source in sources {
    let group = done.filter { $0.clip.source == source }
    summary += "| \(source) | \(group.count) | \(percent(group.reduce(0) { $0 + $1.errors }, group.reduce(0) { $0 + $1.tokens })) |\n"
}
summary += "| All | \(done.count) | \(percent(done.reduce(0) { $0 + $1.errors }, done.reduce(0) { $0 + $1.tokens })) |\n\n"

let expected = done.flatMap { $0.clip.expect ?? [] }
let missed = done.flatMap { $0.missing }
if !expected.isEmpty {
    summary += "Singlish words recognised: \(expected.count - missed.count) of \(expected.count)."
    if !missed.isEmpty { summary += " Missed: \(missed.joined(separator: ", "))." }
    summary += "\n\n"
}
let minds = done.filter { $0.mindProblem != nil }
if !minds.isEmpty {
    let good = minds.filter { $0.mindProblem == "" }.count
    summary += "Changing your mind mid-sentence: \(good) of \(minds.count) typed only the corrected version.\n\n"
}
summary += "The reference transcripts follow each source's own writing conventions, so read the percentages as a rough guide and the side-by-side lines in the log as the real evidence.\n"
let failed = outcomes.filter { !$0.problem.isEmpty }
if !failed.isEmpty {
    summary += "\nNot transcribed: " + failed.map { "\($0.clip.file) (\($0.problem))" }.joined(separator: "; ") + "\n"
}
say(summary)
if let path = environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
    handle.seekToEndOfFile()
    handle.write(Data(summary.utf8))
    handle.closeFile()
}
if done.isEmpty { stop("No recording could be transcribed.") }
