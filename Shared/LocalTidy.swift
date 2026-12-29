import Foundation
import SayLahCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Tidying on the iPhone itself, by the language model Apple builds into iOS 26 and
/// later on iPhones with Apple Intelligence. Nothing is sent anywhere, no signal is
/// needed, and none of Gemini's allowance is used. The model runs in the system, not
/// in this process, so the keyboard's small memory allowance is not what limits it.
///
/// It is a much smaller model than Gemini and nobody has yet shown how well it copes
/// with Singapore English, so it is an experiment behind a switch, and whatever it
/// returns is checked before it is used. Gemini does the tidying whenever this cannot.
enum LocalTidy {
    struct Unavailable: LocalizedError {
        var reason: String
        var errorDescription: String? { reason }
    }

    /// Stands in for Apple's model in tests: (instructions, words) -> tidied text.
    static var testOverride: ((String, String) async throws -> String)?
    /// Longer than this and the words, the instructions and the answer would not fit in
    /// what the model can hold at once (4,096 tokens; a Chinese character is a token).
    static let mostCharacters = 2200

    /// Nil when the model can be used, otherwise why not, in words for the person.
    static var problem: String? {
        if testOverride != nil { return nil }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(.deviceNotEligible):
                return "This iPhone does not have Apple Intelligence."
            case .unavailable(.modelNotReady):
                return "Apple's model is not ready: it may still be downloading, or Apple Intelligence was only just switched on."
            case .unavailable(let other):
                return "Apple's model is not available (\(String(describing: other))). Check that Apple Intelligence is on in the iPhone's Settings."
            }
        }
        return "Needs iOS 26 or later."
        #else
        return "This build of SayLah was made without Apple's model."
        #endif
    }

    /// The words tidied by the model on this iPhone. Throws when it cannot be used, takes
    /// longer than `seconds`, refuses, or returns something that does not look like the
    /// same message tidied.
    static func tidy(_ words: String, options: SayLahCore.Prompt.Options, seconds: Double) async throws -> String {
        if let problem = problem { throw Unavailable(reason: problem) }
        guard words.count <= mostCharacters else { throw Unavailable(reason: "The dictation is too long for the model on this iPhone.") }
        let instructions = SayLahCore.Prompt.localInstruction(options)
        let prompt = SayLahCore.Prompt.localPrompt(words)
        let answer = try await withThrowingTaskGroup(of: String.self) { group -> String in
            group.addTask { try await ask(instructions: instructions, prompt: prompt) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw Unavailable(reason: "The model on this iPhone took longer than \(Int(seconds)) s.")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw Unavailable(reason: "The model on this iPhone gave no answer.") }
            return first
        }
        let tidied = SayLahCore.Prompt.localAnswer(answer)
        guard SayLahCore.Prompt.localTidyLooksRight(words: words, tidied: tidied, level: options.level) else {
            throw Unavailable(reason: "The model on this iPhone returned something other than the message tidied.")
        }
        return tidied
    }

    private static func ask(instructions: String, prompt: String) async throws -> String {
        if let stand = testOverride { return try await stand(instructions, prompt) }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            // A new session each time: nothing of one dictation is carried into the next.
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0))
            return response.content
        }
        #endif
        throw Unavailable(reason: "Needs iOS 26 or later.")
    }
}
