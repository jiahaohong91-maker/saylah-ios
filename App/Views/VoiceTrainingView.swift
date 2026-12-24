import AVFoundation
import SayLahCore
import SwiftUI
import UniformTypeIdentifiers

struct VoiceTrainingView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var dictation: DictationController
    @State private var index = 0
    @State private var recording = false
    @State private var importing = false
    @State private var confirmDeleteAll = false
    @State private var confirmRemoveSentences = false
    @State private var recordProblem = ""
    @State private var player: AVAudioPlayer?

    private var sentences: [String] { model.sentences }
    private var current: String { sentences.indices.contains(index) ? sentences[index] : "" }
    private var recordedTexts: Set<String> { Set(model.samples.map { $0.text }) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Sentence \(min(index + 1, max(sentences.count, 1))) of \(sentences.count)")
                            Spacer()
                            Text("\(model.samples.count) recorded")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        Text(current.isEmpty ? "No sentences yet. Add a file below." : current)
                            .font(.title3)
                            .fixedSize(horizontal: false, vertical: true)
                        if recording {
                            HStack {
                                LevelBars(level: dictation.level, active: true)
                                    .foregroundStyle(.red)
                                Text(String(format: "%.1f s", dictation.elapsed))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 12) {
                            Button {
                                Task { await toggleRecording() }
                            } label: {
                                Label(recording ? "Stop" : (recordedTexts.contains(current) ? "Record again" : "Record"), systemImage: recording ? "stop.fill" : "mic.fill")
                                    .foregroundStyle(Color.white)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(recording ? Color.red : Color.accentColor)
                            .disabled(current.isEmpty || dictation.isBusy)
                            .accessibilityIdentifier("train-record")
                            Button("Skip") {
                                recordProblem = ""
                                advance(toUnrecorded: false)
                            }
                            .buttonStyle(.bordered)
                            .disabled(recording || sentences.count < 2)
                        }
                        if !recordProblem.isEmpty {
                            ProblemText(recordProblem)
                        }
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text("Read it the way you normally talk, not carefully. Recordings stay on this iPhone, and a few are sent to Gemini with each dictation as examples of how you sound.")
                }

                Section {
                    NavigationLink("Accuracy check") { AccuracyCheckView() }
                    Button("Add my own sentences (.txt)") { importing = true }
                    if !model.settings.customSentences.isEmpty {
                        Button("Remove my sentences", role: .destructive) { confirmRemoveSentences = true }
                    }
                } footer: {
                    Text("Your own file works best: one sentence per line, with the names, places and phrases you really say.")
                }

                Section("My recordings (\(model.samples.count))") {
                    if model.samples.isEmpty {
                        Text("Nothing recorded yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.samples.reversed()) { s in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(s.text)
                            HStack(spacing: 14) {
                                Text(String(format: "%.1f s", s.durationSec))
                                if s.learned == true {
                                    Text("From a correction")
                                } else if let e = s.baselineErr {
                                    Text("\(percent(e)) wrong untrained")
                                }
                                Spacer()
                                Button {
                                    play(s.id)
                                } label: {
                                    Image(systemName: "play.fill")
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Play recording")
                                Toggle("Use", isOn: Binding(get: { s.use }, set: { model.setSampleUse(s.id, $0) }))
                                    .labelsHidden()
                                    .accessibilityLabel("Send this recording as an example")
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { model.deleteSample(s.id) }
                        }
                    }
                    if !model.samples.isEmpty {
                        Button("Delete all recordings", role: .destructive) { confirmDeleteAll = true }
                    }
                }
            }
            .navigationTitle("Voice training")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    model.importSentences(from: url)
                    index = 0
                }
            }
            .confirmationDialog("Remove the sentences you added?", isPresented: $confirmRemoveSentences, titleVisibility: .visible) {
                Button("Remove my sentences", role: .destructive) {
                    model.update { $0.customSentences = [] }
                    index = 0
                }
            } message: {
                Text("Recordings you already made are kept.")
            }
            .confirmationDialog("Delete all \(model.samples.count) recordings?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { model.deleteAllSamples() }
            } message: {
                Text("This cannot be undone.")
            }
            .onChange(of: dictation.elapsed) { _, seconds in
                if recording && seconds >= 29.5 { Task { await toggleRecording() } }
            }
            .onDisappear {
                if recording {
                    _ = dictation.endTrainingCapture()
                    recording = false
                }
            }
        }
    }

    private func toggleRecording() async {
        if recording {
            let out = dictation.endTrainingCapture()
            recording = false
            if let problem = model.addSample(text: current, wav: out.wav, seconds: out.seconds, peak: out.peak) {
                recordProblem = problem
            } else {
                recordProblem = ""
                model.say("Saved")
                advance(toUnrecorded: true)
            }
        } else {
            do {
                try await dictation.beginTrainingCapture()
                recordProblem = ""
                recording = true
            } catch {
                recordProblem = error.localizedDescription
            }
        }
    }

    private func advance(toUnrecorded: Bool) {
        let n = sentences.count
        if n == 0 { return }
        if toUnrecorded {
            let done = recordedTexts
            for step in 1...n {
                let j = (index + step) % n
                if !done.contains(sentences[j]) {
                    index = j
                    return
                }
            }
        }
        index = (index + 1) % n
    }

    private func play(_ id: String) {
        guard !recording, let data = model.store.sampleData(id) else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(data: data)
            player = p
            p.play()
            recordProblem = ""
        } catch {
            recordProblem = "That recording could not be played."
        }
    }
}

struct AccuracyCheckView: View {
    @EnvironmentObject private var model: AppModel
    @State private var limit = 20
    @State private var modelName = ""

    private var usable: Int { model.samples.filter { $0.use }.count }

    var body: some View {
        List {
            Section {
                Stepper("Test \(min(limit, max(usable, 2))) of \(usable) sentences", value: $limit, in: 2...max(2, usable))
                TextField("Model", text: $modelName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if model.checkRunning {
                    ProgressView(value: Double(model.checkDone), total: Double(max(model.checkTotal, 1)))
                    Text(model.checkNote).font(.footnote).foregroundStyle(.secondary)
                    Button("Cancel", role: .cancel) { model.cancelCheck() }
                } else {
                    Button("Run check") {
                        model.runCheck(limit: limit, model: modelName.trimmingCharacters(in: .whitespaces))
                    }
                    .disabled(usable < 2 || !model.hasKey)
                    // Say why the button cannot be pressed, and what stopped the last run.
                    if !model.hasKey {
                        Text("Add your Gemini API key in Settings first.").font(.footnote).foregroundStyle(Color.secondary)
                    } else if usable < 2 {
                        Text("Record at least 2 practice sentences first.").font(.footnote).foregroundStyle(Color.secondary)
                    } else if !model.checkNote.isEmpty && model.checkNote != "Cancelled" {
                        ProblemText(model.checkNote)
                    }
                }
            } footer: {
                let n = min(limit, max(usable, 2))
                Text("Runs each practice recording through Gemini twice, once on its own and once with your voice training, and counts the words it gets wrong. \(n * 2) requests, about \(max(1, n * 2 * 9 / 60)) min, paced slowly to stay inside the free limit. Keep the app open while it runs.")
            }

            if let sum = model.checkSummary {
                Section("Result") {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading) {
                            Text("Gemini on its own").font(.footnote).foregroundStyle(.secondary)
                            Text(percent(min(sum.baseRate, 1))).font(.title.bold()).monospacedDigit()
                            Text("of words wrong").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .leading) {
                            Text("With your training").font(.footnote).foregroundStyle(.secondary)
                            Text(percent(min(sum.tunedRate, 1))).font(.title.bold()).monospacedDigit()
                            Text("of words wrong").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Text(verdict(sum))
                    if !sum.stopped.isEmpty {
                        Text("Stopped early: \(sum.stopped)").font(.footnote).foregroundStyle(.orange)
                    }
                    Text("\(sum.sentences) sentences, \(sum.model). Counted per English word and per Chinese character, ignoring punctuation and capitals. Singlish words with no fixed spelling inflate both figures, so compare them with each other.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Sentence by sentence") {
                    ForEach(sum.rows) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.text).font(.subheadline.weight(.semibold))
                            if let b = row.base {
                                Text("On its own (\(b.errors) wrong of \(b.tokens)): \(b.text)").font(.footnote)
                            }
                            if let t = row.tuned {
                                Text("With training (\(t.errors) wrong of \(t.tokens)): \(t.text)").font(.footnote)
                                ForEach(Array(t.fixes.prefix(3)), id: \.self) { f in
                                    Button("Remember “\(f.heard)” → “\(f.meant)”") {
                                        if model.saveCorrection(Correction(heard: f.heard, meant: f.meant)) { model.say("Saved to My words") }
                                    }
                                    .font(.footnote)
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Accuracy check")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if modelName.isEmpty { modelName = model.settings.model }
            limit = min(20, max(2, usable))
        }
    }

    private func verdict(_ s: CheckSummary) -> String {
        let better = s.baseRate - s.tunedRate
        if s.sentences < 8 { return "Too few sentences to trust the comparison. Record more and run it again." }
        if better > 0.015 { return "Training helped: \(percent(better)) fewer words wrong." }
        if better < -0.015 { return "Training made it worse here. Consider turning voice samples off in Settings." }
        return "Training made no clear difference on these sentences."
    }
}
