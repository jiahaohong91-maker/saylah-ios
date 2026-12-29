import SayLahCore
import SwiftUI
import UIKit

/// Whisper on this iPhone: download it, choose when it listens, and see how
/// it ran in the app and inside the keyboard.
struct WhisperView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmDelete = false

    private var state: OnDevice.State { model.whisper }

    var body: some View {
        Form {
            Section {
                if let progress = model.whisperProgress {
                    ProgressView(value: progress) {
                        Text("Downloading… \(Int(progress * 100))%")
                    }
                    .accessibilityIdentifier("whisper-progress")
                } else if model.whisperDownloaded {
                    LabeledContent("Model", value: state.megabytes > 0 ? "On this iPhone, \(state.megabytes) MB" : "On this iPhone")
                    if model.whisperBusy {
                        HStack {
                            ProgressView()
                            Text("Working… the first time can take a minute.")
                        }
                    }
                    Button("Delete the model", role: .destructive) { confirmDelete = true }
                        .disabled(model.whisperBusy)
                } else {
                    Button("Download (about \(OnDevice.downloadMB) MB)") { model.downloadWhisper() }
                        .accessibilityIdentifier("whisper-download")
                }
                if !model.whisperProblem.isEmpty {
                    ProblemText(model.whisperProblem)
                }
            } header: {
                Text("The model")
            } footer: {
                Text("Whisper is an open speech model. It is fetched once, over Wi-Fi if you can, from the public WhisperKit collection on Hugging Face, and stays on this iPhone. Keep SayLah open while it downloads.")
            }

            Section {
                Picker("Whisper listens", selection: model.binding(\.onDevice)) {
                    Text("When Gemini's best is used up, or no signal").tag(OnDeviceUse.fallback)
                    Text("For every dictation").tag(OnDeviceUse.always)
                    Text("Never").tag(OnDeviceUse.off)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .accessibilityIdentifier("whisper-use")
            } header: {
                Text("When it listens")
            } footer: {
                Text("Whisper only does the listening. Its words still go to Gemini as text to be tidied into lists and paragraphs; with no signal you get the words as heard.\n\nWith “For every dictation”, a recording is never sent to Gemini: if Whisper cannot make out the words, you are told and nothing is sent. With the middle choice, Gemini may still hear a recording that Whisper could not.\n\nLive text is separate: while it is on, the sound goes to Gemini as you speak.\n\nOn the keyboard, where Whisper usually cannot run: with “For every dictation” and live text on, the keyboard stays where you are and has the live text's words tidied, which is quick but is not Whisper's hearing. With live text off, the mic opens SayLah so that Whisper can listen. For Gemini's best hearing on the keyboard, pick the first choice.")
            }

            if model.whisperDownloaded {
                Section {
                    reading(state.app)
                    Button("Test with my last dictation") { model.testWhisper() }
                        .disabled(model.whisperBusy)
                        .accessibilityIdentifier("whisper-test")
                    if !model.whisperTest.isEmpty {
                        Text(model.whisperTest)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("In the app")
                }

                Section {
                    LabeledContent("Inside the keyboard", value: keyboardStatus)
                    if state.keyboardUse == .works {
                        reading(state.keyboard)
                    }
                    if !state.keyboardProblem.isEmpty {
                        ProblemText(state.keyboardProblem)
                    }
                    Button(state.keyboardTrialAsked ? "Waiting for the keyboard…" : "Try it in the keyboard") { model.askWhisperKeyboardTrial() }
                        .disabled(state.keyboardTrialAsked)
                        .accessibilityIdentifier("whisper-keyboard-trial")
                } header: {
                    Text("In the keyboard")
                } footer: {
                    Text("A keyboard is allowed far less memory than an app, and iOS closes one that uses too much. Tap the button, switch to any app, bring up the SayLah keyboard and wait about half a minute. If the keyboard vanishes, that was iOS closing it: bring it back once more, then return here for the result. The keyboard only uses Whisper once this trial has passed. Until then, or if it cannot run there, the keyboard uses the live text or Gemini instead. Only with Whisper set to hear every dictation and live text off does it hand the dictation to the app.")
                }
            }
        }
        .navigationTitle("Whisper")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.refreshWhisper() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in model.refreshWhisper() }
        .confirmationDialog("Delete the Whisper model from this iPhone?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.deleteWhisper() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can download it again later.")
        }
    }

    private var keyboardStatus: String {
        switch state.keyboardUse {
        case .works: return "Works"
        case .failed: return "Does not work"
        case .untried: return state.keyboardStops > 0 ? "Closed once, will try again" : "Not tried yet"
        }
    }

    /// The measurements from the last time the model ran.
    @ViewBuilder
    private func reading(_ r: OnDevice.Reading) -> some View {
        if r.at <= 0 {
            Text("Not run yet.")
                .foregroundStyle(Color.secondary)
        } else {
            if r.loadSeconds > 0 {
                LabeledContent("Time to load", value: String(format: "%.1f s", r.loadSeconds))
            }
            if r.audioSeconds > 0 {
                LabeledContent("Last recording", value: String(format: "%.1f s of speech in %.1f s", r.audioSeconds, r.seconds))
            }
            if r.freeBeforeMB > 0 {
                LabeledContent("Memory left", value: "\(r.freeBeforeMB) MB before, \(r.freeAfterMB) MB after")
            }
        }
    }
}
