import SayLahCore
import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var step = 0
    @State private var adult = false
    @State private var understands = false
    @State private var key = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case 0: welcome
                    case 1: consent
                    case 2: apiKey
                    default: keyboard
                    }
                }
                .padding(22)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("SayLah")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var welcome: some View {
        Group {
            Text("Speak. It types.")
                .font(.largeTitle.bold())
            Text("SayLah turns what you say into text, in any app. It is built for Singapore English and for people who mix Mandarin into English.")
            Label("Learns how you sound from short practice recordings", systemImage: "waveform")
            Label("Cleans up rambling, adds paragraphs and lists", systemImage: "text.alignleft")
            Label("Uses your own free Google Gemini key", systemImage: "key")
            Button {
                step = 1
            } label: {
                Text("Get started").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
            .accessibilityIdentifier("onboarding-start")
        }
    }

    private var consent: some View {
        Group {
            Text("Before you start")
                .font(.title.bold())
            Text("To turn speech into text, SayLah sends your recordings to Google's Gemini service using your own Gemini API key. This includes your practice recordings, the words you teach it and the \"About you\" note, if you add one.")
            Text("On Gemini's free tier, Google may use what you send to improve its products, and people at Google may review it. Do not dictate confidential, medical or other sensitive information on a free key.")
            Text("SayLah itself has no server. Your history, recordings and settings stay on this iPhone.")
                .foregroundStyle(.secondary)
            Toggle("I am 18 or older", isOn: $adult)
                .accessibilityIdentifier("consent-adult")
            Toggle("I agree to my recordings being sent to Google Gemini", isOn: $understands)
                .accessibilityIdentifier("consent-share")
            if let url = URL(string: AppLinks.privacyPolicy) {
                Link("Privacy policy", destination: url)
            }
            Button {
                model.update { $0.consentAccepted = true }
                step = 2
            } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!(adult && understands))
            .accessibilityIdentifier("consent-continue")
        }
    }

    private var apiKey: some View {
        Group {
            Text("Add your Gemini key")
                .font(.title.bold())
            Text("Each person uses their own key. It is free from Google AI Studio and is stored in this iPhone's Keychain. While “Record inside the keyboard” is on, the keyboard needs a copy, kept in storage that only SayLah and its keyboard can open.")
            if let url = URL(string: AppLinks.getKey) {
                Link("Get a free key from Google AI Studio", destination: url)
            }
            SecureField("Paste your Gemini API key", text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("onboarding-key")
            Button {
                // Only move on once the key is really stored.
                if model.saveKey(key) { step = 3 }
            } label: {
                Text("Save key").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !model.keyProblem.isEmpty {
                Text(model.keyProblem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button("I'll add it later") { step = 3 }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("onboarding-skip-key")
        }
    }

    private var keyboard: some View {
        Group {
            Text("Turn on the keyboard")
                .font(.title.bold())
            Text("The SayLah keyboard is how your words get typed into WhatsApp and other apps.")
            KeyboardSteps()
            Button {
                model.openSystemSettings()
            } label: {
                Text("Open Settings").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            Button {
                // The keyboard's mic button uses the permission given to the app,
                // and only the app can show the question.
                if TestSupport.isUITest || TestSupport.fake {
                    model.update { $0.onboardingDone = true }
                } else {
                    Task {
                        _ = await AudioRecorder.requestPermission()
                        model.update { $0.onboardingDone = true }
                    }
                }
            } label: {
                Text("Done").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("onboarding-done")
        }
    }
}

struct KeyboardSteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, "Open the iPhone Settings app, then SayLah.")
            step(2, "Tap Keyboards and switch on SayLah.")
            step(3, "Switch on Allow Full Access. Dictation needs it. Typing works without it.")
            step(4, "Allow the microphone when SayLah asks, so the keyboard's mic button can record.")
            step(5, "In any app, hold the globe key and choose SayLah.")
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)")
                .font(.footnote.bold())
                .frame(width: 22, height: 22)
                .background(Color(.tertiarySystemFill), in: Circle())
            Text(text)
        }
    }
}

enum AppLinks {
    /// Replace with the address where you host docs/privacy-policy.md.
    static var privacyPolicy: String {
        (Bundle.main.object(forInfoDictionaryKey: "SLPrivacyPolicyURL") as? String) ?? ""
    }
    static let getKey = "https://aistudio.google.com/apikey"
}
