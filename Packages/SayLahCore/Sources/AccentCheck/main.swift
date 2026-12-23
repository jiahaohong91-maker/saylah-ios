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
}

struct Outcome {
    var clip: Clip
    var heard = ""
    var tidied = ""
    var errors = 0
    var tokens = 0
    var missing: [String] = []
    var problem = ""
}

func stop(_ message: String) -> Never {
    print(message)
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
guard arguments.count >= 2 else { stop("usage: AccentCheck <folder with manifest.json>") }
let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
let environment = ProcessInfo.processInfo.environment
let apiKey = (environment["GEMINI_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
guard !apiKey.isEmpty else { stop("GEMINI_API_KEY is not set.") }

let defaults = AppSettings()
let chosen = (environment["SAYLAH_MODEL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
let models = chosen.isEmpty ? [defaults.model, defaults.backupModel] : [chosen]

guard let manifest = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
      let clips = try? JSONDecoder().decode([Clip].self, from: manifest), !clips.isEmpty else {
    stop("No manifest.json with clips found in \(folder.path).")
}

let client = GeminiClient()
var outcomes: [Outcome] = []
print("Testing \(clips.count) recordings with \(models.joined(separator: ", then ")).\n")

for (index, clip) in clips.enumerated() {
    var outcome = Outcome(clip: clip)
    do {
        let audio = try Data(contentsOf: folder.appendingPathComponent(clip.file))
        var options = Prompt.Options()
        options.level = .clean
        options.style = .casual
        options.numbersAsWords = true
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
                    print("  (Gemini asked to slow down; waiting \(wait) s)")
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
            outcome.tidied = r.finalText
            let score = Score.errorRate(reference: clip.text, hypothesis: r.transcript)
            outcome.errors = score.errors
            outcome.tokens = score.refTokens
            let got = tokens(r.transcript)
            outcome.missing = (clip.expect ?? []).filter { !contains(got, tokens($0)) }
        }
    } catch {
        outcome.problem = error.localizedDescription
    }
    outcomes.append(outcome)

    print("[\(index + 1)/\(clips.count)] \(clip.source) · \(clip.file)")
    print("  said:   \(clip.text)")
    if outcome.problem.isEmpty {
        print("  heard:  \(outcome.heard)")
        if outcome.tidied != outcome.heard { print("  typed:  \(outcome.tidied.replacingOccurrences(of: "\n", with: " / "))") }
        print("  wrong:  \(outcome.errors) of \(outcome.tokens) words (\(percent(outcome.errors, outcome.tokens)))")
        if !(clip.expect ?? []).isEmpty {
            print(outcome.missing.isEmpty ? "  Singlish words: all recognised" : "  Singlish words missed: \(outcome.missing.joined(separator: ", "))")
        }
    } else {
        print("  FAILED: \(outcome.problem)")
    }
    print("")
    try? await Task.sleep(nanoseconds: 4_500_000_000)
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
summary += "The reference transcripts follow each source's own writing conventions, so read the percentages as a rough guide and the side-by-side lines in the log as the real evidence.\n"
let failed = outcomes.filter { !$0.problem.isEmpty }
if !failed.isEmpty {
    summary += "\nNot transcribed: " + failed.map { "\($0.clip.file) (\($0.problem))" }.joined(separator: "; ") + "\n"
}
print(summary)
if let path = environment["GITHUB_STEP_SUMMARY"], let handle = FileHandle(forWritingAtPath: path) {
    handle.seekToEndOfFile()
    handle.write(Data(summary.utf8))
    handle.closeFile()
}
if done.isEmpty { stop("No recording could be transcribed.") }
