import Foundation
import SayLahCore

/// Switches used only by the automated tests.
///
/// `fake` replaces the microphone with a generated tone and Gemini with a
/// canned reply, so a whole dictation can be exercised in the simulator. It
/// only exists in test builds: the App Store build cannot turn it on.
enum TestSupport {
    static var isUITest: Bool {
        ProcessInfo.processInfo.environment["SAYLAH_UITEST"] == "1"
    }

    static var fake: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["SAYLAH_FAKE"] == "1"
        #else
        return false
        #endif
    }
}

#if DEBUG
/// Answers like Gemini would, without the network.
struct FakeGeminiTransport: HTTPTransport {
    static let transcript = "ok so tomorrow can meet at 3 or not ah Davy will bring 宝贝 along"
    static let finalText = "Tomorrow can meet at 3 or not? Davy will bring 宝贝 along."

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        try? await Task.sleep(nanoseconds: 300_000_000)
        let address = request.url?.absoluteString ?? ""
        let body: [String: Any]
        if address.contains("/models?") {
            body = ["models": [
                ["name": "models/gemini-3.5-flash-lite", "supportedGenerationMethods": ["generateContent"]],
                ["name": "models/gemini-3.1-flash-lite", "supportedGenerationMethods": ["generateContent"]],
                ["name": "models/gemini-3.8-flash", "supportedGenerationMethods": ["generateContent"]],
                ["name": "models/gemini-3.6-flash", "supportedGenerationMethods": ["generateContent"]]
            ]]
        } else {
            let reply: [String: Any] = ["transcript": FakeGeminiTransport.transcript, "final": FakeGeminiTransport.finalText]
            let text = String(data: (try? JSONSerialization.data(withJSONObject: reply, options: [])) ?? Data(), encoding: .utf8) ?? "{}"
            body = ["candidates": [["content": ["parts": [["text": text]]], "finishReason": "STOP"]]]
        }
        return (try JSONSerialization.data(withJSONObject: body, options: []), 200)
    }
}
#endif
