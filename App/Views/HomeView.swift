import SayLahCore
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var dictation: DictationController
    @State private var showExact = false
    @State private var showKeyboardHelp = false

    var body: some View {
        NavigationStack {
            List {
                if !setupItems.isEmpty {
                    Section("Finish setting up") {
                        ForEach(setupItems, id: \.title) { item in
                            Button {
                                item.action()
                            } label: {
                                HStack {
                                    Image(systemName: "circle")
                                        .foregroundStyle(Color.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).foregroundStyle(Color.primary)
                                        Text(item.hint).font(.footnote).foregroundStyle(Color.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    VStack(spacing: 14) {
                        LevelBars(level: dictation.level, active: dictation.phase == .listening)
                            .foregroundStyle(dictation.phase == .listening ? Color.red : Color.secondary)
                        Button {
                            toggle()
                        } label: {
                            Label(buttonTitle, systemImage: dictation.phase == .listening ? "stop.fill" : "mic.fill")
                                .font(.headline)
                                .foregroundStyle(Color.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(dictation.phase == .listening ? Color.red : Color.accentColor)
                        .disabled(dictation.phase == .transcribing)
                        .accessibilityIdentifier("home-mic")
                        if !dictation.isBusy {
                            Button {
                                Task { await dictation.start(style: nil, source: .note) }
                            } label: {
                                Label("Record a voice note", systemImage: "note.text")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("home-note")
                        }
                        if dictation.phase == .listening {
                            Text(timeText(dictation.elapsed))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if case .error(let message) = dictation.phase {
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.vertical, 6)
                } footer: {
                    Text("Dictate here to try it. In other apps, use the microphone on the SayLah keyboard. A voice note can run up to 5 minutes; SayLah turns it into tidy notes and saves them in the Files app.")
                }

                if !dictation.lastFinal.isEmpty {
                    Section(dictation.lastWasNote ? "Last voice note" : "Last dictation") {
                        Text(showExact ? dictation.lastTranscript : dictation.lastFinal)
                            .textSelection(.enabled)
                        if !dictation.lastNote.isEmpty {
                            Text(dictation.lastNote)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if dictation.lastTranscript != dictation.lastFinal {
                            Toggle("Show my exact words", isOn: $showExact)
                        }
                        Button("Copy") {
                            UIPasteboard.general.string = showExact ? dictation.lastTranscript : dictation.lastFinal
                            model.say("Copied")
                        }
                        ShareLink(item: showExact ? dictation.lastTranscript : dictation.lastFinal) {
                            Text("Share or save")
                        }
                    }
                }

                Section("Tidy-up") {
                    Picker("Tidy-up", selection: model.binding(\.tidy)) {
                        ForEach(TidyLevel.allCases, id: \.self) { level in
                            Text(level.label).tag(level)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            .navigationTitle("SayLah")
            .sheet(isPresented: $showKeyboardHelp) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            KeyboardSteps()
                            Button("Open Settings") { model.openSystemSettings() }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(22)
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

    private var buttonTitle: String {
        switch dictation.phase {
        case .listening: return "Stop"
        case .transcribing: return model.whisperLoading ? "Loading Whisper…" : "Writing…"
        default: return "Start dictating"
        }
    }

    private func toggle() {
        if dictation.phase == .listening {
            dictation.stop()
        } else {
            Task { await dictation.start(style: nil, source: .app) }
        }
    }

    private struct SetupItem {
        var title: String
        var hint: String
        var action: () -> Void
    }

    private var setupItems: [SetupItem] {
        var items: [SetupItem] = []
        if !model.hasKey {
            items.append(SetupItem(title: "Add your Gemini API key", hint: "Free from Google AI Studio.", action: { model.selectedTab = 4 }))
        }
        if !model.keyboardAdded {
            items.append(SetupItem(title: "Turn on the SayLah keyboard", hint: "So your words can be typed into other apps.", action: { showKeyboardHelp = true }))
        }
        if model.samples.count < 5 {
            items.append(SetupItem(title: "Record 5 practice sentences", hint: "\(model.samples.count) recorded so far. 15 or more is better.", action: { model.selectedTab = 1 }))
        }
        return items
    }
}
