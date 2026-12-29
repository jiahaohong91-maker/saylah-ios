import SayLahCore
import SwiftUI

/// Full-screen view shown when the keyboard (or a Shortcut) opens the app
/// to dictate. The user can finish here, or go back to their app and use the
/// stop button on the keyboard.
struct ListeningView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var dictation: DictationController

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            switch dictation.phase {
            case .listening:
                LevelBars(level: dictation.level, active: true)
                    .foregroundStyle(.red)
                Text("Listening")
                    .font(.largeTitle.bold())
                Text(timeText(dictation.elapsed))
                    .font(.title3.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("Speak now. Tap Done when finished.\nOr go back to your app and tap stop on the SayLah keyboard.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 28)
            case .transcribing:
                ProgressView()
                    .controlSize(.large)
                Text(model.whisperLoading ? "Loading Whisper…" : "Writing…")
                    .font(.largeTitle.bold())
                if model.whisperLoading {
                    Text("The first time after an update this can take a minute. Your recording is kept.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 28)
                }
            case .error(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .imageScale(.large)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(message)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            case .idle:
                if dictation.resultWaitingForKeyboard {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .imageScale(.large)
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("Ready")
                        .font(.largeTitle.bold())
                    Text("Go back to your app. With the SayLah keyboard showing, the text is typed for you. It is also copied, so you can paste.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 28)
                    ScrollView {
                        Text(dictation.lastFinal)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .frame(maxHeight: 180)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 20)
                } else {
                    ProgressView()
                    Text("Starting the microphone…")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 14) {
                if dictation.phase == .listening {
                    Button(role: .cancel) {
                        dictation.cancel()
                        model.showListening = false
                    } label: {
                        Text("Cancel").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    Button {
                        dictation.stop()
                    } label: {
                        Text("Done").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("listening-done")
                } else {
                    Button {
                        if dictation.phase == .transcribing { dictation.cancel() }
                        dictation.clearError()
                        model.showListening = false
                    } label: {
                        Text(dictation.phase == .transcribing ? "Cancel" : "Close").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("listening-close")
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .interactiveDismissDisabled(dictation.isBusy)
    }
}
