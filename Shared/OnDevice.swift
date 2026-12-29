import Foundation
import os
import SayLahCore

/// A speech model that runs on the phone itself. The automated tests use a stand-in.
protocol SpeechModel: AnyObject {
    /// Brings the model into memory if it is not there yet. Returns how long that took (0 if it was).
    func load() async throws -> Double
    /// 16 kHz mono 16-bit sound in, the words heard out.
    func transcribe(pcm16: Data) async throws -> String
    /// Lets the memory go.
    func unload() async
}

/// Whisper on this iPhone: where its model is kept, whether it is there, and
/// what was measured when it ran. The app downloads the model once into the
/// storage it shares with its keyboard, so either can use it.
///
/// Whether a keyboard may load a model this large is not something Apple
/// promises: iOS closes a keyboard that uses too much memory, without
/// warning. So every use inside the keyboard is marked before it starts, and
/// a mark still there at the next start means iOS closed the keyboard. After
/// two such stops the keyboard no longer tries, and says so in the app.
enum OnDevice {
    /// The large "turbo" Whisper model, compressed for iPhone (about 630 MB).
    static let variant = "openai_whisper-large-v3-v20240930_626MB"
    static let repository = "argmaxinc/whisperkit-coreml"
    static let downloadMB = 630

    struct Reading: Codable, Equatable {
        /// Seconds to bring the model into memory.
        var loadSeconds = 0.0
        /// Length of the last recording it heard, and how long that took.
        var audioSeconds = 0.0
        var seconds = 0.0
        /// Memory iOS still allowed this process, before loading and after.
        var freeBeforeMB = 0
        var freeAfterMB = 0
        var at = 0.0

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            loadSeconds = (try? c.decodeIfPresent(Double.self, forKey: .loadSeconds)) ?? 0
            audioSeconds = (try? c.decodeIfPresent(Double.self, forKey: .audioSeconds)) ?? 0
            seconds = (try? c.decodeIfPresent(Double.self, forKey: .seconds)) ?? 0
            freeBeforeMB = (try? c.decodeIfPresent(Int.self, forKey: .freeBeforeMB)) ?? 0
            freeAfterMB = (try? c.decodeIfPresent(Int.self, forKey: .freeAfterMB)) ?? 0
            at = (try? c.decodeIfPresent(Double.self, forKey: .at)) ?? 0
        }
    }

    enum KeyboardUse: String, Codable {
        case untried, works, failed
    }

    struct State: Codable, Equatable {
        /// The model's folder, relative to `base`. Empty until it is downloaded.
        var folder = ""
        var megabytes = 0
        var app = Reading()
        var keyboard = Reading()
        var keyboardUse: KeyboardUse = .untried
        /// Set while the keyboard is loading or running the model.
        var keyboardBusy = false
        /// Times the keyboard was found to have been closed mid-use.
        var keyboardStops = 0
        var keyboardProblem = ""
        /// The app asked the keyboard to try loading the model the next time it shows.
        var keyboardTrialAsked = false

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            folder = (try? c.decodeIfPresent(String.self, forKey: .folder)) ?? ""
            megabytes = (try? c.decodeIfPresent(Int.self, forKey: .megabytes)) ?? 0
            app = (try? c.decodeIfPresent(Reading.self, forKey: .app)) ?? Reading()
            keyboard = (try? c.decodeIfPresent(Reading.self, forKey: .keyboard)) ?? Reading()
            keyboardUse = (try? c.decodeIfPresent(KeyboardUse.self, forKey: .keyboardUse)) ?? .untried
            keyboardBusy = (try? c.decodeIfPresent(Bool.self, forKey: .keyboardBusy)) ?? false
            keyboardStops = (try? c.decodeIfPresent(Int.self, forKey: .keyboardStops)) ?? 0
            keyboardProblem = (try? c.decodeIfPresent(String.self, forKey: .keyboardProblem)) ?? ""
            keyboardTrialAsked = (try? c.decodeIfPresent(Bool.self, forKey: .keyboardTrialAsked)) ?? false
        }
    }

    enum Problem: LocalizedError {
        case notDownloaded
        case noModel
        case tooLittleMemory(Int)

        var errorDescription: String? {
            switch self {
            case .notDownloaded: return "Whisper has not been downloaded yet."
            case .noModel: return "Whisper is not available here."
            case .tooLittleMemory(let mb): return "iOS allows the keyboard only about \(mb) MB of memory, too little for Whisper. The app can still use it."
            }
        }
    }

    static let stopsBeforeGivingUp = 2
    static let closedMessage = "iOS closed the keyboard while Whisper was loading or running, most likely for using too much memory."

    // MARK: where things are kept

    /// Everything Whisper needs lives here, in the storage the app and keyboard share.
    static var base: URL? {
        Bridge.container?.appendingPathComponent("whisper", isDirectory: true)
    }

    private static var stateFile: URL? {
        Bridge.container?.appendingPathComponent("whisper.json")
    }

    static func read() -> State {
        guard let file = stateFile, let data = try? Data(contentsOf: file) else { return State() }
        return (try? JSONDecoder().decode(State.self, from: data)) ?? State()
    }

    static func write(_ state: State) {
        guard let file = stateFile, let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: file, options: [.atomic])
    }

    /// The downloaded model's folder, or nil if it is not on the phone.
    static var folder: URL? {
        let relative = read().folder
        guard !relative.isEmpty, let base = base else { return nil }
        let url = base.appendingPathComponent(relative, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var isDownloaded: Bool { folder != nil }

    /// Records a finished download. `folder` must be inside `base`.
    static func downloaded(to folder: URL) {
        guard var root = base else { return }
        var state = State()
        let prefix = root.standardizedFileURL.path + "/"
        let path = folder.standardizedFileURL.path
        state.folder = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : folder.lastPathComponent
        state.megabytes = Int(size(of: root) / 1_000_000)
        write(state)
        // A model can be downloaded again; it has no place in a backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }

    /// Removes the model and everything recorded about it.
    static func delete() {
        loadedInApp = false
        instance = nil
        if let base = base { try? FileManager.default.removeItem(at: base) }
        if let file = stateFile { try? FileManager.default.removeItem(at: file) }
    }

    private static func size(of folder: URL) -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    // MARK: the model itself

    /// Makes the real model. Set by the app and the keyboard when they start;
    /// the automated tests set a stand-in, or leave it nil.
    static var makeModel: (() -> SpeechModel)?
    private static var instance: SpeechModel?

    private static func model() -> SpeechModel? {
        if instance == nil { instance = makeModel?() }
        return instance
    }

    /// For the tests: forget the model made so far.
    static func reset() {
        loadedInApp = false
        instance = nil
    }

    /// Megabytes iOS still allows this process before it would be closed.
    static func freeMB() -> Int {
        #if targetEnvironment(simulator)
        return 0
        #else
        return Int(os_proc_available_memory() / 1_000_000)
        #endif
    }

    private static func seconds(of pcm16: Data) -> Double {
        Double(pcm16.count) / 32_000
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    // MARK: in the app

    /// Whisper can be used by the app: it is downloaded and there is a model to run.
    static var usableInApp: Bool { isDownloaded && makeModel != nil }

    /// Told when the app starts and stops loading the model, which can take a minute the
    /// first time after an update: the app says so rather than look stuck.
    static var onLoadingInApp: ((Bool) -> Void)?
    private static var loadingInApp: Task<Double, Error>?
    private static var loadedInApp = false

    /// Loads the model once: a dictation that ends while it is still loading waits for
    /// that load, and does not start a second one beside it.
    @MainActor
    private static func loadOnce(_ model: SpeechModel) async throws -> Double {
        if loadedInApp { return try await model.load() }
        if let underWay = loadingInApp {
            _ = try await underWay.value
            return 0
        }
        let task = Task { @MainActor in try await model.load() }
        loadingInApp = task
        onLoadingInApp?(true)
        defer {
            loadingInApp = nil
            onLoadingInApp?(false)
        }
        let seconds = try await task.value
        loadedInApp = true
        return seconds
    }

    /// Brings the model into memory in the app and notes how long it took.
    /// The first time, this is also when the small word table it needs is fetched.
    @MainActor
    static func loadInApp() async throws {
        guard isDownloaded else { throw Problem.notDownloaded }
        guard let model = model() else { throw Problem.noModel }
        var reading = read().app
        reading.freeBeforeMB = freeMB()
        let loaded = try await loadOnce(model)
        if loaded > 0 { reading.loadSeconds = rounded(loaded) }
        reading.freeAfterMB = freeMB()
        reading.at = Date().timeIntervalSince1970
        var state = read()
        state.app = reading
        write(state)
    }

    /// Runs Whisper in the app and notes how long it took.
    @MainActor
    static func hearInApp(pcm16: Data) async throws -> String {
        guard isDownloaded else { throw Problem.notDownloaded }
        guard let model = model() else { throw Problem.noModel }
        var reading = read().app
        reading.freeBeforeMB = freeMB()
        let loaded = try await loadOnce(model)
        if loaded > 0 { reading.loadSeconds = rounded(loaded) }
        let began = Date()
        let text = try await model.transcribe(pcm16: pcm16)
        reading.seconds = rounded(Date().timeIntervalSince(began))
        reading.audioSeconds = rounded(seconds(of: pcm16))
        reading.freeAfterMB = freeMB()
        reading.at = Date().timeIntervalSince1970
        var state = read()
        state.app = reading
        write(state)
        return text
    }

    /// Lets go of the model's memory (the app going to the background, a memory warning).
    @MainActor
    static func unload() async {
        loadedInApp = false
        await instance?.unload()
    }

    // MARK: in the keyboard

    private static var busyHere = false

    /// Whisper may be used inside the keyboard: downloaded, and shown to run there
    /// ("Try it in the keyboard" in the app). An untried model is never loaded during
    /// a dictation, because iOS closing the keyboard would take the dictation with it.
    static var usableInKeyboard: Bool {
        makeModel != nil && isDownloaded && read().keyboardUse == .works
    }

    /// Below this much memory left, loading Whisper is not attempted at all. Set low on
    /// purpose: much of the model is mapped from its file, so the trial, not this
    /// figure, decides whether it really fits. This only rules out the hopeless case.
    static let keyboardNeedsMB = 150

    /// Call when the keyboard starts. A busy mark left by an earlier run means
    /// iOS closed the keyboard while Whisper was in use.
    @MainActor
    static func keyboardStarted() {
        var state = read()
        guard state.keyboardBusy, !busyHere else { return }
        state.keyboardBusy = false
        state.keyboardStops += 1
        if state.keyboardStops >= stopsBeforeGivingUp {
            state.keyboardUse = .failed
            state.keyboardProblem = closedMessage
        }
        write(state)
    }

    /// The trial the app can ask for: load the model inside the keyboard and
    /// report whether it stayed open. Does nothing unless the app asked.
    @MainActor
    static func keyboardTrialIfAsked() async {
        var state = read()
        guard state.keyboardTrialAsked, !busyHere, isDownloaded, model() != nil else { return }
        state.keyboardTrialAsked = false
        write(state)
        _ = try? await inKeyboard(pcm16: nil)
    }

    /// Runs Whisper inside the keyboard.
    @MainActor
    static func hearInKeyboard(pcm16: Data) async throws -> String {
        try await inKeyboard(pcm16: pcm16)
    }

    @MainActor
    private static func inKeyboard(pcm16: Data?) async throws -> String {
        guard isDownloaded else { throw Problem.notDownloaded }
        guard let model = model() else { throw Problem.noModel }
        var state = read()
        guard state.keyboardUse != .failed else { throw Problem.noModel }
        var reading = state.keyboard
        reading.freeBeforeMB = freeMB()
        #if !targetEnvironment(simulator)
        // iOS gives a keyboard a fraction of an app's memory. Find out before loading, not by being closed.
        if reading.freeBeforeMB < keyboardNeedsMB {
            state.keyboardUse = .failed
            state.keyboardBusy = false
            state.keyboardProblem = Problem.tooLittleMemory(reading.freeBeforeMB).localizedDescription
            state.keyboard = reading
            write(state)
            throw Problem.tooLittleMemory(reading.freeBeforeMB)
        }
        #endif
        state.keyboardBusy = true
        write(state)
        busyHere = true
        do {
            let loaded = try await model.load()
            if loaded > 0 { reading.loadSeconds = rounded(loaded) }
            var text = ""
            if let pcm16 = pcm16 {
                let began = Date()
                text = try await model.transcribe(pcm16: pcm16)
                reading.seconds = rounded(Date().timeIntervalSince(began))
                reading.audioSeconds = rounded(seconds(of: pcm16))
            }
            reading.freeAfterMB = freeMB()
            reading.at = Date().timeIntervalSince1970
            state = read()
            state.keyboardBusy = false
            state.keyboardUse = .works
            state.keyboardStops = 0
            state.keyboardProblem = ""
            state.keyboard = reading
            write(state)
            busyHere = false
            return text
        } catch {
            // It failed without the keyboard being closed: not a memory stop, but still counted.
            state = read()
            state.keyboardBusy = false
            state.keyboardStops += 1
            state.keyboardProblem = error.localizedDescription
            if state.keyboardStops >= stopsBeforeGivingUp { state.keyboardUse = .failed }
            write(state)
            busyHere = false
            throw error
        }
    }

    /// The app asks the keyboard to try, starting from a clean slate.
    static func askKeyboardTrial() {
        var state = read()
        state.keyboardTrialAsked = true
        state.keyboardUse = .untried
        state.keyboardBusy = false
        state.keyboardStops = 0
        state.keyboardProblem = ""
        write(state)
    }

    /// 16-bit sound as the numbers between -1 and 1 that Whisper takes.
    static func samples(_ pcm16: Data) -> [Float] {
        let count = pcm16.count / 2
        var out = [Float](repeating: 0, count: count)
        pcm16.withUnsafeBytes { raw in
            for i in 0..<count {
                let low = UInt16(raw[i * 2])
                let high = UInt16(raw[i * 2 + 1])
                out[i] = Float(Int16(bitPattern: low | (high << 8))) / 32768
            }
        }
        return out
    }
}
