import Foundation

/// Turns one recording into the text to type, choosing who listens.
///
/// Gemini's most accurate models hear well but allow few free requests a
/// day. When they are used up, or Gemini cannot be reached, something else
/// listens and Gemini (a Flash-Lite model, with its large allowance) only
/// tidies the words into the text to type:
///
///   1. Whisper on the phone, where it can run and the settings allow it;
///   2. otherwise the text Gemini's streaming model settled while the
///      person was speaking (live text), when there is any;
///   3. otherwise Gemini hears the recording, with whichever model is left.
///
/// The app and the keyboard both write up through here.
public enum WriteUp {
    public enum Listener: String, Sendable {
        /// Gemini heard the recording itself.
        case gemini
        /// Whisper on the phone heard it.
        case onDevice
        /// Gemini's streaming model heard it while it was spoken.
        case liveText
    }

    public struct Outcome: Sendable {
        /// The exact words.
        public var transcript: String
        /// The text to type.
        public var finalText: String
        /// Who produced it, for History ("whisper-large-v3-turbo + gemini-3.5-flash-lite").
        public var model: String
        public var truncated = false
        /// Models that answered that their free daily limit is used up.
        public var dailyLimited: [String] = []
        public var listener: Listener
        /// False when the words are as heard, because the tidy-up could not be done.
        public var tidied = true
        /// Why the tidy-up or Gemini's own hearing failed, when it did.
        public var problem = ""
        /// Models that were tried before the one that answered.
        public var fallbackFrom: [String] = []
        /// The Gemini model that tidied the words, when one did.
        public var tidyModel = ""
        /// Why the first choice for tidying (Gemini, or the model on the phone) did not do it,
        /// when the second choice did.
        public var passedOver = ""

        public init(transcript: String, finalText: String, model: String, listener: Listener) {
            self.transcript = transcript
            self.finalText = finalText
            self.model = model
            self.listener = listener
        }
    }

    /// Name shown in History for the speech model on the phone.
    public static let onDeviceName = "whisper-large-v3-turbo"

    /// Whisper writes one language per recording and can mistake Singapore
    /// English for Malay or Indonesian (seen in testing). The speaker uses
    /// English and Mandarin, so anything it takes for a Chinese language is
    /// written as Mandarin and everything else as English.
    public static func onDeviceLanguage(detected: String) -> String {
        ["zh", "yue"].contains(detected.lowercased()) ? "zh" : "en"
    }

    /// How a write-up tidied by the language model on the phone is named.
    public static let onPhoneName = "on this iPhone"
    public static let whisperNotHere = "Whisper is set to listen to every dictation, but it cannot run here, so the recording was not sent anywhere. Dictate in the SayLah app, or change this under Settings > Whisper on this iPhone."
    public static let whisperHeardNothing = "Whisper could not make out any words, and with Whisper set to listen to every dictation the recording is not sent to Gemini. Try again."

    private static func words(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// - Parameters:
    ///   - system: the instructions for Gemini (who the speaker is, the tidy-up rules).
    ///   - audioParts: the request that sends the recording itself.
    ///   - onDevice: runs Whisper on the recording; nil where it cannot be used.
    ///   - liveText: the text settled by the streaming model for this recording; nil if there was none.
    ///   - soundStaysHere: Whisper is set to listen to every dictation, so the recording itself
    ///     must never be sent to Gemini, whatever goes wrong. Only words may go, to be tidied.
    public static func run(client: GeminiClient, apiKey: String, settings: AppSettings, limits: ModelLimits,
                           system: String, audioParts: [Prompt.Part],
                           onDevice: (@Sendable () async throws -> String)? = nil,
                           liveText: (@Sendable () async -> String)? = nil,
                           soundStaysHere: Bool = false,
                           wordsFirst: Bool = false, wordsWithin: TimeInterval = 45, hedgeWordsAfter: TimeInterval = 0,
                           localTidy: (@Sendable (String) async throws -> String)? = nil, tidyModels: [String]? = nil,
                           timeout: TimeInterval = 90, budget: TimeInterval? = nil, now: Date = Date()) async throws -> Outcome {
        var limited: [String] = []
        func note(_ models: [String]) {
            for m in models where !limited.contains(m) { limited.append(m) }
        }

        /// The words, not the sound, are given to a model that returns them tidied: Gemini,
        /// the model on the phone, or one and then the other, as the settings say.
        func tidy(_ heard: String, by listener: Listener, named name: String) async -> Outcome {
            var phoneProblem = ""
            func byPhone() async -> Outcome? {
                guard let localTidy = localTidy else {
                    phoneProblem = "The model on this iPhone is not available here."
                    return nil
                }
                do {
                    let text = try await localTidy(heard)
                    guard !words(text).isEmpty else {
                        phoneProblem = "The model on this iPhone returned nothing."
                        return nil
                    }
                    var out = Outcome(transcript: heard, finalText: text, model: "\(name) + \(WriteUp.onPhoneName)", listener: listener)
                    out.dailyLimited = limited
                    return out
                } catch {
                    phoneProblem = error.localizedDescription
                    return nil
                }
            }
            func byGemini() async -> Outcome {
                do {
                    // Words alone are quick to tidy: a model that has not answered by then will not.
                    let r = try await client.hedged(apiKey: apiKey, models: tidyModels ?? ModelPlan.tidyOrder(settings, limits: limits, now: now),
                                                    system: system, parts: Prompt.userParts(heardText: heard), thinking: settings.thinking,
                                                    hedgeAfter: hedgeWordsAfter, timeout: min(timeout, wordsWithin),
                                                    within: wordsWithin < 45 ? wordsWithin : budget.map { min($0, 45) })
                    note(r.dailyLimited)
                    // Words were heard, so an empty answer is Gemini's slip, not silence: keep the words.
                    let final = words(r.finalText).isEmpty ? heard : r.finalText
                    var out = Outcome(transcript: words(r.transcript).isEmpty ? heard : r.transcript, finalText: final,
                                      model: "\(name) + \(r.model)", listener: listener)
                    out.truncated = r.truncated
                    out.dailyLimited = limited
                    out.tidyModel = r.model
                    return out
                } catch {
                    if let problem = error as? GeminiError { note(problem.dailyLimited) }
                    var out = Outcome(transcript: heard, finalText: heard, model: name, listener: listener)
                    out.tidied = false
                    out.problem = error.localizedDescription
                    out.dailyLimited = limited
                    return out
                }
            }
            switch settings.tidyBy {
            case .gemini:
                return await byGemini()
            case .phoneThenGemini:
                if let out = await byPhone() { return out }
                var out = await byGemini()
                out.passedOver = phoneProblem
                return out
            case .geminiThenPhone:
                let gemini = await byGemini()
                if gemini.tidied { return gemini }
                if var out = await byPhone() {
                    out.passedOver = gemini.problem
                    return out
                }
                return gemini
            case .phone:
                if let out = await byPhone() { return out }
                var out = Outcome(transcript: heard, finalText: heard, model: name, listener: listener)
                out.tidied = false
                out.problem = phoneProblem
                out.dailyLimited = limited
                return out
            }
        }

        let bestOut = ModelPlan.bestModelsOut(settings, limits: limits, now: now)
        var triedOnDevice = false

        // 1. Whisper on the phone, when the settings ask for it.
        if let onDevice = onDevice, settings.onDevice == .always || (settings.onDevice == .fallback && bestOut) {
            triedOnDevice = true
            if let heard = try? await onDevice(), !words(heard).isEmpty {
                return await tidy(words(heard), by: .onDevice, named: onDeviceName)
            }
        }

        // The recording is not to leave the phone. What the streaming model heard, if live
        // text was on, is already words; failing that, say so rather than send the sound.
        if soundStaysHere {
            if let liveText = liveText {
                let heard = words(await liveText())
                if !heard.isEmpty { return await tidy(heard, by: .liveText, named: LiveText.model) }
            }
            throw GeminiError(.empty, onDevice == nil ? WriteUp.whisperNotHere : WriteUp.whisperHeardNothing)
        }

        // 2. The streaming model already heard this, and it hears about as well. Its words are
        // used when the best models are used up, and whenever the caller would rather have text
        // in a second or two than wait for the recording to be heard again.
        if bestOut || wordsFirst, let liveText = liveText {
            let heard = words(await liveText())
            if !heard.isEmpty { return await tidy(heard, by: .liveText, named: LiveText.model) }
        }

        // 3. Gemini hears the recording.
        do {
            let r = try await client.generate(apiKey: apiKey, models: ModelPlan.order(settings, limits: limits, now: now),
                                              system: system, parts: audioParts, thinking: settings.thinking, timeout: timeout, within: budget)
            note(r.dailyLimited)
            var out = Outcome(transcript: r.transcript, finalText: r.finalText, model: r.model, listener: .gemini)
            out.truncated = r.truncated
            out.fallbackFrom = r.fallbackFrom
            out.dailyLimited = limited
            return out
        } catch {
            if let problem = error as? GeminiError { note(problem.dailyLimited) }
            // 4. Gemini could not (no signal, every model used up). Use what else heard it, rather than lose the words.
            if let onDevice = onDevice, !triedOnDevice, settings.onDevice != .off,
               let heard = try? await onDevice(), !words(heard).isEmpty {
                return await tidy(words(heard), by: .onDevice, named: onDeviceName)
            }
            if let liveText = liveText {
                let heard = words(await liveText())
                if !heard.isEmpty {
                    var out = Outcome(transcript: heard, finalText: heard, model: LiveText.model, listener: .liveText)
                    out.tidied = false
                    out.problem = error.localizedDescription
                    out.dailyLimited = limited
                    return out
                }
            }
            if var problem = error as? GeminiError {
                problem.dailyLimited = limited
                throw problem
            }
            throw error
        }
    }
}
