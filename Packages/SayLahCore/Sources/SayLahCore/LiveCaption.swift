import Foundation

/// The connection live text travels over. The automated tests use a stand-in.
@MainActor
public protocol LiveSocket: AnyObject {
    var onMessage: ((Data) -> Void)? { get set }
    /// The connection ended or could not be made.
    var onClosed: (() -> Void)? { get set }
    func open(_ url: URL)
    func send(_ text: String)
    func close()
}

#if canImport(Darwin)
/// A web socket to Google. The address carries the Gemini key, so nothing
/// here logs or shows the address or the errors that might quote it.
@MainActor
public final class WebLiveSocket: LiveSocket {
    public var onMessage: ((Data) -> Void)?
    public var onClosed: (() -> Void)?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var generation = 0

    public init() {}

    public func open(_ url: URL) {
        close()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        let task = session.webSocketTask(with: url)
        self.session = session
        self.task = task
        generation += 1
        task.resume()
        listen(task, generation: generation)
    }

    private func listen(_ task: URLSessionWebSocketTask, generation: Int) {
        task.receive { [weak self] result in
            var data: Data?
            var ended = false
            switch result {
            case .success(let message):
                switch message {
                case .data(let d): data = d
                case .string(let s): data = Data(s.utf8)
                @unknown default: break
                }
            case .failure:
                ended = true
            }
            let received = data
            let isOver = ended
            Task { @MainActor in self?.handle(received, ended: isOver, generation: generation) }
        }
    }

    private func handle(_ data: Data?, ended: Bool, generation: Int) {
        guard generation == self.generation, let task = task else { return }
        if ended {
            close()
            onClosed?()
            return
        }
        if let data = data { onMessage?(data) }
        listen(task, generation: generation)
    }

    public func send(_ text: String) {
        task?.send(.string(text)) { _ in }
    }

    public func close() {
        generation += 1
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }
}
#endif

/// Live text for one dictation: sends the sound to Gemini's streaming speech
/// model as it is recorded and keeps the text it sends back.
///
/// This is an extra on top of the recording, never a requirement: if the
/// connection fails, the dictation carries on and is written up as before.
@MainActor
public final class LiveCaption {
    /// Called whenever the text changes.
    public var onText: ((String) -> Void)?
    /// Called once if live text stops working.
    public var onFailed: (() -> Void)?

    public private(set) var failed = false
    /// For showing: includes Google's current guess, which may still change.
    public var text: String { page.text }
    /// How many times a long dictation has been split into a new stretch.
    public private(set) var splits = 0

    private let socket: LiveSocket
    private var page = LiveText.Page()
    private var ready = false
    /// Messages waiting for Google to say it is ready.
    private var waiting: [String] = []
    /// Sound not yet sent: less than one piece.
    private var pending = Data()
    private var ended = false
    private var over = false
    /// A long dictation is sent as several stretches of speech (see LiveText.Stretch).
    private var stretch = LiveText.Stretch()
    private var stretchesEnded = 0
    private var settledSeen = 0
    private var doneSeen = 0
    /// Google has answered for every stretch that was ended.
    private var complete: Bool { ended && max(settledSeen, doneSeen) >= stretchesEnded }
    /// Between two stretches: sound is held back until Google has answered for
    /// the one that just ended. A new stretch started any sooner is ignored by
    /// Google, and everything said in it would be lost.
    private var holding = false
    private var answersAtHold = 0
    private var holdUntil = Date.distantPast
    /// Sound waits at most this long for the connection (about 10 s of speech).
    private static let mostWaiting = 110

    public init(socket: LiveSocket) {
        self.socket = socket
    }

    public func start(url: URL, vocabulary: [String]) {
        socket.onMessage = { [weak self] data in self?.receive(data) }
        socket.onClosed = { [weak self] in self?.connectionLost() }
        socket.open(url)
        socket.send(LiveText.setup(vocabulary: vocabulary))
        waiting = [LiveText.speechStarts]
    }

    /// More recorded sound (16 kHz, 16-bit, mono).
    public func feed(_ pcm: Data) {
        guard !over, !failed, !ended else { return }
        pending.append(pcm)
        while pending.count >= LiveText.pieceBytes {
            let piece = Data(pending.prefix(LiveText.pieceBytes))
            pending.removeFirst(LiveText.pieceBytes)
            post(LiveText.sound(piece))
            if stretch.splitsAfter(piece), ready, !holding {
                socket.send(LiveText.speechEnds)
                stretchesEnded += 1
                holding = true
                splits += 1
                answersAtHold = settledSeen + doneSeen
                holdUntil = Date().addingTimeInterval(2)
                waiting = [LiveText.speechStarts]
            }
        }
        if holding, Date() > holdUntil { release() }
    }

    /// Sends what was held back and carries on.
    private func release() {
        guard ready else { return }
        holding = false
        for message in waiting { socket.send(message) }
        waiting = []
    }

    private func post(_ message: String) {
        if ready && !holding {
            socket.send(message)
        } else {
            waiting.append(message)
            if waiting.count > LiveCaption.mostWaiting { fail() }
        }
    }

    /// Speech has ended. Waits a moment for Google to settle the last words
    /// and returns the settled text (empty if live text was not working).
    /// Google's unsettled guesses are never returned: they can be wrong.
    public func finish(wait: TimeInterval) async -> String {
        guard !over, !failed else { return failed ? "" : page.settled }
        let deadline = Date().addingTimeInterval(wait)
        // A stretch has only just ended: let Google answer before the rest is sent.
        while holding, !failed, !over, Date() < min(holdUntil, deadline) {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        if failed || over { return failed ? "" : page.settled }
        if holding { release() }
        if !pending.isEmpty {
            post(LiveText.sound(pending))
            pending = Data()
        }
        post(LiveText.speechEnds)
        stretchesEnded += 1
        ended = true
        while !complete, !failed, !over, Date() < deadline {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        let heard = failed ? "" : page.settled
        cancel()
        return heard
    }

    /// Ends the session without waiting.
    public func cancel() {
        guard !over else { return }
        over = true
        socket.onMessage = nil
        socket.onClosed = nil
        socket.close()
    }

    private func receive(_ data: Data) {
        guard !over else { return }
        for event in LiveText.read(data) {
            switch event {
            case .ready:
                ready = true
                release()
            case .guess, .settled:
                page.apply(event)
                if case .settled = event { settledSeen += 1 }
                onText?(page.text)
            case .done:
                doneSeen += 1
                // Google answered without settling anything: the guess on show was not speech.
                if ended, settledSeen < stretchesEnded {
                    page.dropGuess()
                    onText?(page.text)
                }
            case .problem:
                fail()
            }
        }
        if holding, settledSeen + doneSeen > answersAtHold { release() }
    }

    private func connectionLost() {
        if !over { fail() }
    }

    private func fail() {
        guard !failed, !over else { return }
        failed = true
        waiting = []
        pending = Data()
        socket.onMessage = nil
        socket.onClosed = nil
        socket.close()
        over = true
        onFailed?()
    }
}
