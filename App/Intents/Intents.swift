import AppIntents
import SayLahCore

/// Lets Siri, Shortcuts, the Action Button and Back Tap start a dictation:
/// "Hey Siri, dictate with SayLah".
struct StartDictationIntent: AppIntent {
    static var title: LocalizedStringResource = "Start dictation"
    static var description = IntentDescription("Opens SayLah and starts listening.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.startFromOutside(style: nil)
        return .result()
    }
}

struct SayLahShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: [
                "Dictate with \(.applicationName)",
                "Start \(.applicationName) dictation"
            ],
            shortTitle: "Start dictation",
            systemImageName: "mic.fill"
        )
    }
}
