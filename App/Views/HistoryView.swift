import SayLahCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var selected: HistoryEntry?
    @State private var confirmClear = false

    private var entries: [HistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return Array(model.history.prefix(300)) }
        return Array(model.history.filter { ($0.finalText + " " + $0.transcript).lowercased().contains(q) }.prefix(300))
    }

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty {
                    Text(query.isEmpty ? "Nothing dictated yet." : "Nothing matches that search.")
                        .foregroundStyle(.secondary)
                    if query.isEmpty {
                        Button("Dictate something") { model.selectedTab = 0 }
                            .accessibilityIdentifier("history-start")
                    }
                }
                ForEach(entries) { e in
                    Button {
                        selected = e
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.finalText)
                                .lineLimit(4)
                                .foregroundStyle(Color.primary)
                            Text("\(e.ts.formatted(date: .abbreviated, time: .shortened)) · \(e.source == "note" ? "Voice note" : e.style.label)")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { model.deleteHistory(e.id) }
                        Button("Copy") {
                            UIPasteboard.general.string = e.finalText
                            model.say("Copied")
                        }
                    }
                }
            }
            .navigationTitle("History")
            .searchable(text: $query)
            .toolbar {
                if !model.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", role: .destructive) { confirmClear = true }
                    }
                }
            }
            .confirmationDialog("Delete all history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { model.clearHistory() }
            } message: {
                Text("This cannot be undone.")
            }
            .sheet(item: $selected) { entry in
                HistoryDetail(entryID: entry.id)
                    .environmentObject(model)
            }
        }
    }
}

struct HistoryDetail: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let entryID: String
    @State private var heard = ""
    @State private var meant = ""
    @State private var note = ""
    @State private var always = false
    @State private var confirmDelete = false
    @State private var exact = ""
    @State private var exactLoaded = false

    private var entry: HistoryEntry? { model.history.first { $0.id == entryID } }

    var body: some View {
        NavigationStack {
            Form {
                if let e = entry {
                    Section("Typed") {
                        Text(e.finalText).textSelection(.enabled)
                        Button("Copy") {
                            UIPasteboard.general.string = e.finalText
                            model.say("Copied")
                        }
                        ShareLink(item: e.finalText) { Text("Share or save") }
                    }
                    if e.transcript != e.finalText {
                        Section("Your exact words") {
                            Text(e.transcript).textSelection(.enabled)
                            Button("Copy exact words") {
                                UIPasteboard.general.string = e.transcript
                                model.say("Copied")
                            }
                        }
                    }
                    Section {
                        TextField("What it typed, e.g. Davy", text: $heard)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("fix-heard")
                        TextField("What you said, e.g. Devi", text: $meant)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("fix-meant")
                        TextField("What it is (optional), e.g. a name", text: $note)
                        Toggle("Always replace", isOn: $always)
                            .accessibilityIdentifier("fix-always")
                        Button("Save fix") {
                            let samplesBefore = model.samples.count
                            if model.fix(entryID: e.id, heard: heard, meant: meant, note: note, always: always) {
                                hideKeyboard()
                                exact = model.history.first { $0.id == e.id }?.transcript ?? exact
                                model.say(model.samples.count > samplesBefore ? "Saved. SayLah also learned from the recording." : "Saved. SayLah will remember it.")
                                heard = ""
                                meant = ""
                                note = ""
                                always = false
                            } else {
                                model.say("Type the correct word first.")
                            }
                        }
                        .disabled(meant.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("fix-save")
                    } header: {
                        Text("Fix a word")
                    } footer: {
                        Text("SayLah remembers the right spelling from now on. Leave “Always replace” off for ordinary words such as “law”, so they are only changed when they do not fit.")
                    }
                    if model.canLearn(from: e.id) {
                        Section {
                            TextField("What you really said", text: $exact, axis: .vertical)
                                .lineLimit(2...8)
                                .accessibilityIdentifier("teach-exact")
                            Button("Save and learn from this recording") {
                                if model.teach(entryID: e.id, exactWords: exact) {
                                    hideKeyboard()
                                    model.say("Saved as a voice sample.")
                                } else {
                                    model.say("Change the words that were heard wrongly first.")
                                }
                            }
                            .disabled(exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("teach-save")
                        } header: {
                            Text("Teach SayLah what you said")
                        } footer: {
                            Text("If it misheard you, correct the words here exactly as you spoke them. SayLah keeps this recording with your corrected words as a voice sample, and sends it with later dictations as an example of how you sound.")
                        }
                    }
                    Section {
                        Text("\(e.ts.formatted(date: .abbreviated, time: .shortened)) · \(e.source == "note" ? "Voice note" : e.style.label) · \(e.level.label)")
                        Text("\(String(format: "%.1f", e.durationSec)) s of speech · \(e.model) · \(e.samplesUsed) voice samples")
                        if e.truncated { Text("This message was cut short.").foregroundStyle(.orange) }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    Section {
                        Button("Delete", role: .destructive) { confirmDelete = true }
                            .confirmationDialog("Delete this dictation?", isPresented: $confirmDelete, titleVisibility: .visible) {
                                Button("Delete", role: .destructive) {
                                    model.deleteHistory(e.id)
                                    dismiss()
                                }
                            } message: {
                                Text("This cannot be undone.")
                            }
                    }
                } else {
                    Text("This entry no longer exists.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                if !exactLoaded {
                    exact = entry?.transcript ?? ""
                    exactLoaded = true
                }
            }
            .navigationTitle("Dictation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .modifier(ToastOverlay())
    }
}

struct WordsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var meant = ""
    @State private var heard = ""
    @State private var note = ""
    @State private var importing = false
    @State private var shareFile: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Correct spelling, e.g. Devi", text: $meant)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("words-meant")
                    TextField("Misheard as (optional), e.g. Davy", text: $heard)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("What it is (optional)", text: $note)
                    Button("Add") {
                        if model.saveCorrection(Correction(heard: heard, meant: meant, note: note)) {
                            meant = ""
                            heard = ""
                            note = ""
                            hideKeyboard()
                            model.say("Added")
                        }
                    }
                    .disabled(meant.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("words-add")
                } footer: {
                    Text("Names and words SayLah should spell your way. Most get added from History when you fix a word.")
                }
                Section {
                    if let file = shareFile {
                        ShareLink(item: file) { Text("Share my words") }
                            .accessibilityIdentifier("words-share")
                    }
                    Button("Import a word list") { importing = true }
                        .accessibilityIdentifier("words-import")
                } footer: {
                    Text("Send your names and terms to family or friends who use SayLah, or add theirs to yours. A list can also be a plain text file with one word on each line.")
                }
                Section("My words (\(model.corrections.count))") {
                    if model.corrections.isEmpty {
                        Text("No words yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.corrections) { c in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(c.meant).font(.headline)
                            if !c.heard.isEmpty || !c.note.isEmpty {
                                Text([c.heard.isEmpty ? "" : "misheard as \(c.heard)", c.note].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            if !c.heard.isEmpty {
                                Toggle("Always replace", isOn: Binding(get: { c.always }, set: { value in
                                    var copy = c
                                    copy.always = value
                                    _ = model.saveCorrection(copy)
                                }))
                                .font(.footnote)
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { model.deleteCorrection(c.id) }
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("My words")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { result in
                if case .success(let url) = result { model.importWords(from: url) }
            }
            .onAppear { shareFile = model.wordsFile() }
            .onChange(of: model.corrections) { _, _ in shareFile = model.wordsFile() }
        }
    }
}
