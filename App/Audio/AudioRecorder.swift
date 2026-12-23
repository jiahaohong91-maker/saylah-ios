import AVFoundation
import Foundation
import SayLahCore

/// Microphone capture. Keeps one audio engine running (so a dictation can
/// start instantly, including while the app is in the background) and only
/// stores sound while a capture is in progress. Output is 16 kHz mono
/// 16-bit PCM, which Gemini accepts and which keeps a minute under 2 MB.
final class AudioRecorder {
    enum Failure: LocalizedError {
        case permission
        case noInput
        case engine(String)

        var errorDescription: String? {
            switch self {
            case .permission:
                return "Microphone access is off. Turn it on in Settings > SayLah > Microphone."
            case .noInput:
                return "No microphone is available right now."
            case .engine(let why):
                return "Could not start the microphone: \(why)"
            }
        }
    }

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Wav.sampleRate), channels: 1, interleaved: true)
    private let lock = NSLock()
    private var pcm = Data()
    private var capturing = false
    private var peak: Float = 0
    private var configObserver: NSObjectProtocol?
    #if DEBUG
    private var fakeTimer: Timer?
    private var fakeTime: Double = 0
    #endif

    private(set) var running = false
    /// Called on the main thread with a 0...1 loudness value.
    var onLevel: ((Float) -> Void)?
    /// Called on the main thread when the system takes the microphone away.
    var onInterrupted: (() -> Void)?

    static var permissionGranted: Bool {
        if TestSupport.fake { return true }
        return AVAudioApplication.shared.recordPermission == .granted
    }

    static func requestPermission() async -> Bool {
        if permissionGranted { return true }
        return await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
    }

    func startEngine() throws {
        if running { return }
        #if DEBUG
        if TestSupport.fake {
            startFakeMicrophone()
            return
        }
        #endif
        guard AudioRecorder.permissionGranted else { throw Failure.permission }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
            try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setActive(true, options: [])
        } catch {
            throw Failure.engine(error.localizedDescription)
        }
        try installTapAndStart()
        running = true
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.handleConfigurationChange()
        }
    }

    private func installTapAndStart() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let out = outFormat else { throw Failure.noInput }
        guard let conv = AVAudioConverter(from: format, to: out) else { throw Failure.engine("unsupported audio format") }
        inputFormat = format
        converter = conv
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw Failure.engine(error.localizedDescription)
        }
    }

    /// A headset was plugged in or removed: the input format may have changed.
    private func handleConfigurationChange() {
        guard running else { return }
        engine.stop()
        do {
            try installTapAndStart()
        } catch {
            stopEngine()
            onInterrupted?()
        }
    }

    #if DEBUG
    /// Test builds only: feeds a soft tone in place of the microphone.
    private func startFakeMicrophone() {
        running = true
        fakeTime = 0
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            var samples = [Int16](repeating: 0, count: Wav.sampleRate / 10)
            for i in samples.indices {
                let time = self.fakeTime + Double(i) / Double(Wav.sampleRate)
                let loudness = 0.18 + 0.12 * sin(time * 5)
                samples[i] = Int16(sin(time * 2 * Double.pi * 220) * loudness * 32767)
            }
            self.fakeTime += 0.1
            samples.withUnsafeBufferPointer { self.ingest($0) }
        }
        RunLoop.main.add(t, forMode: .common)
        fakeTimer = t
    }
    #endif

    func stopEngine() {
        #if DEBUG
        if TestSupport.fake {
            fakeTimer?.invalidate()
            fakeTimer = nil
            running = false
            lock.lock()
            capturing = false
            pcm = Data()
            lock.unlock()
            return
        }
        #endif
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        lock.lock()
        capturing = false
        pcm = Data()
        lock.unlock()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func beginCapture() {
        lock.lock()
        pcm = Data()
        peak = 0
        capturing = true
        lock.unlock()
    }

    /// Ends the capture and returns the raw 16 kHz mono PCM and its loudest sample (0...1).
    func endCapture() -> (pcm: Data, peak: Float) {
        lock.lock()
        defer { lock.unlock() }
        capturing = false
        let out = (pcm, peak)
        pcm = Data()
        return out
    }

    var capturedSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Wav.duration(pcm16Bytes: pcm.count)
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard let conv = converter, let out = outFormat, let inFormat = inputFormat else { return }
        let ratio = out.sampleRate / inFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        let status = conv.convert(to: converted, error: &error) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, converted.frameLength > 0, let channel = converted.int16ChannelData else { return }
        ingest(UnsafeBufferPointer(start: channel[0], count: Int(converted.frameLength)))
    }

    /// Stores a block of 16 kHz samples if a capture is running and reports loudness.
    private func ingest(_ samples: UnsafeBufferPointer<Int16>) {
        let count = samples.count
        var localPeak: Float = 0
        var sum: Float = 0
        for s in samples {
            let v = abs(Float(s) / 32768)
            if v > localPeak { localPeak = v }
            sum += v * v
        }
        let rms = (sum / Float(max(count, 1))).squareRoot()
        lock.lock()
        if capturing {
            pcm.append(Data(buffer: samples))
            if localPeak > peak { peak = localPeak }
        }
        lock.unlock()
        let level = min(1, rms * 9)
        DispatchQueue.main.async { [weak self] in self?.onLevel?(level) }
    }
}
