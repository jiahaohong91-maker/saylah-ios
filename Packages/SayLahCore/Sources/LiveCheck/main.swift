import Foundation
import SayLahCore

// Plays recordings through the app's own live-text code and Apple's own web
// socket, against Google's real streaming speech model, at speaking speed.
// It proves the keyboard's side of "live text" end to end, short of a real
// microphone: the connection, the messages, the hand-over between stretches
// of a long dictation, and the wait for the settled text.
//
//   GEMINI_API_KEY=... swift run LiveCheck <folder>
//
// The folder holds manifest.json (written by Tools/accent_samples.py) and the
// recordings as 16 kHz mono 16-bit WAV files. Needs a Mac. The key is never printed.

/// Writes a line straight away, so the log shows progress while the test runs.
func say(_ line: String) {
    print(line)
    fflush(stdout)
}

#if canImport(Darwin)
struct Clip: Decodable {
    var file: String
    var text: String
    var source: String
}

/// The sound inside a WAV file.
func sound(in wav: Data) -> Data? {
    let bytes = [UInt8](wav)
    var i = 12
    while i + 8 <= bytes.count {
        let id = String(decoding: bytes[i..<(i + 4)], as: UTF8.self)
        let size = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]) << 16 | Int(bytes[i + 7]) << 24
        if id == "data" { return Data(bytes[(i + 8)..<min(bytes.count, i + 8 + size)]) }
        i += 8 + size + (size % 2)
    }
    return nil
}

struct Heard {
    var text = ""
    var firstWords: Double?
    var updates = 0
    var waited = 0.0
    var splits = 0
    var failed = false
}

/// Sends one recording the way the keyboard does: 20 ms at a time, at speaking speed.
@MainActor
func listen(to pcm: Data, key: String) async -> Heard {
    var heard = Heard()
    guard let url = LiveText.address(base: "", key: key) else {
        heard.failed = true
        return heard
    }
    let caption = LiveCaption(socket: WebLiveSocket())
    let began = Date()
    var updates = 0
    var first: Double?
    caption.onText = { text in
        updates += 1
        if first == nil, !text.isEmpty { first = Date().timeIntervalSince(began) }
    }
    caption.start(url: url, vocabulary: LiveText.vocabulary(corrections: []))
    let step = 640
    var offset = 0
    var sent = 0
    while offset < pcm.count {
        caption.feed(pcm.subdata(in: offset..<min(pcm.count, offset + step)))
        offset += step
        sent += 1
        let ahead = began.addingTimeInterval(Double(sent) * 0.02).timeIntervalSinceNow
        if ahead > 0 { try? await Task.sleep(nanoseconds: UInt64(ahead * 1_000_000_000)) }
    }
    let ended = Date()
    heard.text = await caption.finish(wait: 3)
    heard.waited = Date().timeIntervalSince(ended)
    heard.firstWords = first
    heard.updates = updates
    heard.splits = caption.splits
    heard.failed = caption.failed
    return heard
}

func describe(_ heard: Heard, said: String) {
    let first = heard.firstWords.map { String(format: "%.1f", $0) } ?? "-"
    say(String(format: "   first words after %@ s; %d live updates; settled text %.1f s after the sound ended; %d new stretch(es)%@",
               first, heard.updates, heard.waited, heard.splits, heard.failed ? "; LIVE TEXT FAILED" : ""))
    say("   heard: " + (heard.text.isEmpty ? "(nothing)" : heard.text))
    if !said.isEmpty, !heard.text.isEmpty {
        let score = Score.errorRate(reference: said, hypothesis: heard.text)
        say("   words wrong: \(Int((score.rate * 100).rounded()))%")
    }
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    say("usage: LiveCheck <folder>")
    exit(2)
}
let key = (ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
if key.isEmpty {
    say("No GEMINI_API_KEY, so nothing was sent.")
    exit(0)
}
let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
guard let manifest = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
      let all = try? JSONDecoder().decode([Clip].self, from: manifest) else {
    say("No manifest.json in that folder.")
    exit(2)
}
let clips = all.filter { $0.file.hasPrefix("nsc-") }
say("Model: \(LiveText.model) | recordings: \(clips.count)")

var answered = 0
var loaded: [(clip: Clip, pcm: Data)] = []
for clip in clips {
    guard let wav = try? Data(contentsOf: folder.appendingPathComponent(clip.file)), let pcm = sound(in: wav) else {
        say("\n\(clip.file): could not be read")
        continue
    }
    loaded.append((clip, pcm))
    say(String(format: "\n%@  (%.1f s)  %@", clip.file, Double(pcm.count) / 32_000, clip.source))
    say("   said:  " + clip.text)
    let heard = await listen(to: pcm, key: key)
    describe(heard, said: clip.text)
    if !heard.text.isEmpty { answered += 1 }
}

// One long dictation: every recording back to back with short pauses. Long
// enough that the keyboard starts a new stretch part-way (see LiveText.Stretch).
var long = Data()
for item in loaded {
    if !long.isEmpty { long.append(Data(count: Int(32_000 * 0.7))) }
    long.append(item.pcm)
}
var longWorked = true
if loaded.count >= 3 {
    let said = loaded.map { $0.clip.text }.joined(separator: " ")
    say(String(format: "\n=== One long dictation, %.0f s ===", Double(long.count) / 32_000))
    let heard = await listen(to: long, key: key)
    describe(heard, said: said)
    let lower = heard.text.lowercased()
    let expectSplit = Double(long.count) / 32_000 > LiveText.Stretch.atMost
    let start = lower.contains("furthermore") || lower.contains("pregnant")
    let end = lower.contains("frustration") || lower.contains("options")
    say("   beginning present: \(start); end present: \(end); split as expected: \(!expectSplit || heard.splits >= 1)")
    longWorked = start && end && (!expectSplit || heard.splits >= 1) && !heard.failed
}

say("\n\(answered) of \(loaded.count) recordings came back with text; long dictation \(longWorked ? "complete" : "NOT complete")")
exit(answered * 5 >= loaded.count * 4 && !loaded.isEmpty && longWorked ? 0 : 1)
#else
say("LiveCheck needs a Mac: it uses Apple's own web socket, the one the keyboard uses.")
#endif
