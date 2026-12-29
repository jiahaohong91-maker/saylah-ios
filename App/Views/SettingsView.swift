import SayLahCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var key = ""
    @State private var pickingFolder = false
    @State private var confirmDelete = false
    @State private var loadingModels = false
    @State private var showKeyboardHelp = false
    @State private var confirmRemoveKey = false
    @State private var folderProblem = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(model.hasKey ? "Key saved. Paste a new one to replace it." : "Paste your Gemini API key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("settings-key")
                    Button("Save key") {
                        model.saveKey(key)
                        key = ""
                        hideKeyboard()
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if !model.keyProblem.isEmpty {
                        ProblemText(model.keyProblem)
                    }
                    if model.hasKey {
                        Button("Remove key", role: .destructive) { confirmRemoveKey = true }
                    }
                    if let url = URL(string: AppLinks.getKey) {
                        Link("Get a free key from Google AI Studio", destination: url)
                    }
                } header: {
                    Text("Gemini")
                } footer: {
                    Text(model.hasKey ? (model.settings.keyboardMic
                                         ? "Your key is stored in this iPhone's Keychain. The keyboard keeps a copy, in storage only SayLah and its keyboard can open, while “Record inside the keyboard” is on."
                                         : "Your key is stored in this iPhone's Keychain.")
                                      : "Each person uses their own free key.")
                }

                Section {
                    Toggle("Smart model order", isOn: model.binding(\.smartModels))
                        .accessibilityIdentifier("settings-smart-models")
                    if model.settings.smartModels {
                        LabeledContent("Using now", value: ModelPlan.order(model.settings, limits: Kit.limits()).first ?? "")
                    } else {
                        Picker("Main model", selection: model.binding(\.model)) {
                            ForEach(model.modelChoices(including: model.settings.model, allowNone: false), id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Backup model", selection: model.binding(\.backupModel)) {
                            ForEach(model.modelChoices(including: model.settings.backupModel, allowNone: true), id: \.self) { Text($0.isEmpty ? "None" : $0).tag($0) }
                        }
                        Button(loadingModels ? "Loading…" : "Load models from my key") {
                            loadingModels = true
                            Task {
                                await model.loadModels()
                                loadingModels = false
                            }
                        }
                        .disabled(!model.hasKey || loadingModels)
                        if !model.hasKey {
                            Text("Add your key above to see the models it can use.")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                        if !model.modelsProblem.isEmpty {
                            ProblemText(model.modelsProblem)
                        }
                    }
                    Picker("Thinking effort", selection: model.binding(\.thinking)) {
                        Text("Low (fast)").tag("low")
                        Text("Medium").tag("medium")
                        Text("High (slow)").tag("high")
                        Text("Model's own default").tag("default")
                    }
                } footer: {
                    Text(model.settings.smartModels
                         ? "Smart model order starts each day on the most accurate model, Gemini 3.8 Flash, then steps down to 3.6 Flash and the Flash-Lite models as each one reaches its free daily limit. Limits reset at midnight Pacific time, mid-afternoon in Singapore."
                         : "The backup model is used automatically when the main one is busy or over its free limit. Flash-Lite models allow the most free requests a day. The larger Flash models are more accurate but allow far fewer.")
                }

                Section {
                    NavigationLink {
                        WhisperView()
                    } label: {
                        LabeledContent("Whisper on this iPhone", value: model.whisperDownloaded ? "Downloaded" : "Not downloaded")
                    }
                    .accessibilityIdentifier("settings-whisper")
                } footer: {
                    Text("A speech model that listens on the phone itself: no daily limit, and no signal needed for the listening. A one-time download of about \(OnDevice.downloadMB) MB.")
                }

                Section {
                    NavigationLink("Keyboard speed") {
                        KeyboardSpeedView()
                    }
                    .accessibilityIdentifier("settings-keyboard-speed")
                } footer: {
                    Text("How quickly the keyboard's keys respond on this iPhone.")
                }

                Section {
                    Picker("Tidy-up", selection: model.binding(\.tidy)) {
                        ForEach(TidyLevel.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Stepper("Only shorten messages over \(model.settings.condenseMinWords) words", value: model.binding(\.condenseMinWords), in: 20...400, step: 10)
                    Picker("Mandarin is written as", selection: model.binding(\.chineseScript)) {
                        ForEach(ChineseScript.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Style when not chosen on the keyboard", selection: model.binding(\.defaultStyle)) {
                        ForEach(WritingStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Singlish in what is typed", selection: model.binding(\.singlish)) {
                        ForEach(SinglishWriting.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .accessibilityIdentifier("settings-singlish")
                    Toggle("Add a space after each dictation", isOn: model.binding(\.trailingSpace))
                } header: {
                    Text("Writing")
                } footer: {
                    Text("Exact words changes nothing but the Singlish, if that is set to plain English. Clean up removes fillers and adds paragraphs and lists. Shorten also tightens rambling, and never drops facts, numbers, names or requests. Plain English drops lah, lor and the like, and writes Singlish wording as standard English; names, dishes and places are kept. Mandarin is never translated.")
                }

                Section {
                    TextEditor(text: model.binding(\.profile))
                        .frame(minHeight: 90)
                        .accessibilityLabel("About you")
                } header: {
                    Text("About you")
                } footer: {
                    Text("Your work, and the names and terms you use. It is sent to Gemini with every dictation, so leave out anything private.")
                }

                Section {
                    Toggle("Send my voice samples with each dictation", isOn: model.binding(\.useSamples))
                    Stepper("\(model.settings.sampleCount) samples per dictation", value: model.binding(\.sampleCount), in: 0...20)
                    Toggle("Learn from my corrections", isOn: model.binding(\.learnFromFixes))
                        .accessibilityIdentifier("settings-learn")
                    Picker("Keep the microphone ready", selection: model.binding(\.keepMicMinutes)) {
                        Text("Off").tag(0)
                        Text("3 minutes").tag(3)
                        Text("10 minutes").tag(10)
                        Text("30 minutes").tag(30)
                    }
                    Stepper("Longest recording: \(model.settings.maxSeconds) s", value: model.binding(\.maxSeconds), in: 30...300, step: 30)
                    Toggle("Vibrate when listening starts and stops", isOn: model.binding(\.sounds))
                } header: {
                    Text("Voice")
                } footer: {
                    Text("While the microphone is kept ready, the keyboard's mic button works without opening SayLah first, and iOS shows the orange microphone dot. Nothing is recorded or sent until you tap the mic.\n\nWith “Learn from my corrections” on, a misheard word you fix in the text field straight after dictating is remembered and added to My words. Rewording is left alone.")
                }

                Section {
                    Toggle("Also copy each dictation", isOn: model.binding(\.copyToClipboard))
                    Toggle("Save each dictation to a file", isOn: model.binding(\.saveToFolder))
                    if model.settings.saveToFolder {
                        LabeledContent("Folder", value: FolderSaver.folderName)
                        Button("Choose another folder") { pickingFolder = true }
                        if !folderProblem.isEmpty {
                            ProblemText(folderProblem)
                        }
                        if FolderSaver.hasCustomFolder {
                            Button("Use the SayLah folder on this iPhone") {
                                FolderSaver.clearFolder()
                                folderProblem = ""
                                model.say("Saving to On My iPhone > SayLah")
                            }
                        }
                        Toggle("Include my exact words", isOn: model.binding(\.saveOriginal))
                    }
                    Stepper(model.settings.historyDays == 0 ? "Keep history until I clear it" : "Keep history for \(model.settings.historyDays) days",
                            value: model.binding(\.historyDays), in: 0...365, step: 30)
                } header: {
                    Text("Saving")
                } footer: {
                    Text("Files are saved one per day. The default folder appears in the Files app under On My iPhone > SayLah. Some storage apps, including Google Drive, may not let other apps write into their folders; iCloud Drive does.")
                }

                Section {
                    Toggle("Auto-correction", isOn: model.binding(\.autocorrect))
                    Toggle("Vibrate on each key", isOn: model.binding(\.keyHaptics))
                    Toggle("Record inside the keyboard", isOn: model.binding(\.keyboardMic))
                        .accessibilityIdentifier("settings-keyboard-mic")
                    if model.settings.keyboardMic {
                        Toggle("Live text while I speak", isOn: model.binding(\.liveText))
                            .accessibilityIdentifier("settings-live-text")
                        if model.settings.liveText {
                            Toggle("Type it at once, tidy after", isOn: model.binding(\.typeLiveFirst))
                                .accessibilityIdentifier("settings-type-live-first")
                            Toggle("Hear the recording a second time", isOn: model.binding(\.rehear))
                                .accessibilityIdentifier("settings-rehear")
                            Picker("Tidy with", selection: model.binding(\.tidyBy)) {
                                ForEach(TidyBy.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .accessibilityIdentifier("settings-tidy-by")
                            LabeledContent("Model on this iPhone", value: LocalTidy.problem == nil ? "Ready" : "Not available")
                            if model.settings.tidyBy.usesPhone, let why = LocalTidy.problem {
                                Text(why)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                        }
                        Toggle("Hold the mic to talk", isOn: model.binding(\.holdToTalk))
                            .accessibilityIdentifier("settings-hold-to-talk")
                    }
                    LabeledContent("SayLah keyboard", value: model.keyboardAdded ? "On" : "Not turned on")
                    Button("How to turn it on") { showKeyboardHelp = true }
                    Button("Open Settings") { model.openSystemSettings() }
                } header: {
                    Text("Keyboard")
                } footer: {
                    Text("With \"Record inside the keyboard\" on, the mic button records without leaving the app you are in. Apple does not officially support this, so a future iOS update may stop it; the mic button then opens SayLah to record instead. While it is on, your Gemini key is also kept in the private storage SayLah shares with its keyboard.\n\nLive text sends the sound to Google while you are still speaking, so the words show on the keyboard as you talk. \"Type it at once\" puts those words into your message the instant you stop, waiting for nothing, and a second or two later swaps in the tidied version if you have not touched or sent it. Switch it off to have the text typed once, already tidied, after a short wait.\n\n\"Hear the recording a second time\" also sends the recording to Gemini's best model. It can catch names and mixed Mandarin that the live text missed, but it takes several seconds, uses your daily allowance of the best models, and changes the text again when it arrives.\n\n\"Tidy with\" chooses who tidies the words. Gemini is the larger model and needs a signal. \"This iPhone\" is the language model Apple builds into iPhones with Apple Intelligence (iOS 26 or later): nothing is sent anywhere and no signal is needed, but it is a much smaller model, it is an experiment here, and it is used for dictations of up to about 2,000 characters. With one \"then\" the other, the second steps in when the first cannot do it. Keyboard speed, below, shows who tidied each dictation and how long it took. Hold the mic to talk: keep the mic key pressed while you speak and let go to finish; a quick tap still starts and stops.")
                }

                Section {
                    if let url = URL(string: AppLinks.privacyPolicy) {
                        Link("Privacy policy", destination: url)
                    }
                    Button("Delete all my data", role: .destructive) { confirmDelete = true }
                        .accessibilityIdentifier("settings-delete-all")
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Removes your key, history, words, recordings and settings from this iPhone. SayLah keeps nothing anywhere else.")
                }

                Section {
                    LabeledContent("Version", value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settings")
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    if FolderSaver.setFolder(url) {
                        folderProblem = ""
                        model.say("Saving to \(url.lastPathComponent)")
                    } else {
                        folderProblem = "SayLah is not allowed to save into \(url.lastPathComponent). Choose a folder in iCloud Drive or On My iPhone."
                    }
                }
            }
            .confirmationDialog("Remove your Gemini key from this iPhone?", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
                Button("Remove key", role: .destructive) { model.saveKey("") }
            } message: {
                Text("Dictation stops working until you paste a key again. The key itself stays valid in your Google account.")
            }
            .confirmationDialog("Delete everything SayLah has stored?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete all my data", role: .destructive) { model.deleteEverything() }
            } message: {
                Text("Your key, history, words, recordings and settings are removed. This cannot be undone.")
            }
            .sheet(isPresented: $showKeyboardHelp) {
                NavigationStack {
                    ScrollView {
                        KeyboardSteps().padding(22)
                    }
                    .navigationTitle("Turn on the keyboard")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showKeyboardHelp = false }
                        }
                    }
                }
            }
        }
    }
}
