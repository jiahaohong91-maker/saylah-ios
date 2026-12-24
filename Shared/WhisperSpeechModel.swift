// The automated tests never load the real model; they use a stand-in
// (SAYLAH_TESTS is set for the test target in project.yml).
#if !SAYLAH_TESTS
import Foundation
import SayLahCore
import WhisperKit

/// Whisper, run on the phone by WhisperKit (https://github.com/argmaxinc/WhisperKit, MIT License).
final class WhisperSpeechModel: SpeechModel {
    private var kit: WhisperKit?

    func load() async throws -> Double {
        if kit != nil { return 0 }
        guard let base = OnDevice.base, let folder = OnDevice.folder else { throw OnDevice.Problem.notDownloaded }
        let began = Date()
        // Nothing is downloaded here. The tokenizer was fetched into the same
        // shared folder when the app first loaded the model.
        let config = WhisperKitConfig(model: OnDevice.variant, downloadBase: base, modelFolder: folder.path, tokenizerFolder: base,
                                      verbose: false, prewarm: false, load: true, download: false)
        kit = try await WhisperKit(config)
        return Date().timeIntervalSince(began)
    }

    func transcribe(pcm16: Data) async throws -> String {
        _ = try await load()
        guard let kit = kit else { throw OnDevice.Problem.noModel }
        let samples = OnDevice.samples(pcm16)
        // Whisper writes one language per recording. Left to choose from every
        // language, it took Singapore English for Malay in testing, so its
        // choice is narrowed to English or Mandarin (see WriteUp.onDeviceLanguage).
        var language = "en"
        if let detected = try? await kit.detectLangauge(audioArray: samples) {
            language = WriteUp.onDeviceLanguage(detected: detected.language)
        }
        let long = Double(samples.count) / 16_000 > 28
        // No word list is given as a hint: in testing that made Whisper worse.
        let options = DecodingOptions(verbose: false, task: .transcribe, language: language, temperature: 0, usePrefillPrompt: true,
                                      detectLanguage: false, skipSpecialTokens: true, withoutTimestamps: true, wordTimestamps: false,
                                      chunkingStrategy: long ? .vad : nil)
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        let text = results.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        return language == "zh" ? WhisperSpeechModel.simplified(text) : text
    }

    func unload() async {
        await kit?.unloadModels()
        kit = nil
    }

    /// Whisper writes Mandarin in either script; Simplified is the app's default,
    /// and Gemini's tidy-up applies the person's own choice of script after this.
    static func simplified(_ text: String) -> String {
        text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }

    /// Fetches the model into the shared folder (about 630 MB, once). App only.
    static func download(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let base = OnDevice.base else { throw OnDevice.Problem.noModel }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return try await WhisperKit.download(variant: OnDevice.variant, downloadBase: base, from: OnDevice.repository) { state in
            progress(state.fractionCompleted)
        }
    }
}
#endif
