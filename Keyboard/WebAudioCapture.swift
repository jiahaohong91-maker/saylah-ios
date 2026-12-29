import UIKit
import WebKit

/// Where the keyboard gets microphone sound from when it records by itself.
/// The automated tests swap in a stand-in.
@MainActor
protocol KeyboardAudioSource: AnyObject {
    var onReady: (() -> Void)? { get set }
    var onStarted: (() -> Void)? { get set }
    /// 16 kHz mono 16-bit sound, and how loud it was (0...1).
    var onAudio: ((Data, Float) -> Void)? { get set }
    /// Why the recording ended: "stopped", or "failed: …" / "interrupted: …".
    var onEnded: ((String) -> Void)? { get set }
    var isReady: Bool { get }
    var isCapturing: Bool { get }
    func attach(to view: UIView)
    func start()
    func stop()
}

/// Records from inside the keyboard by running the web microphone feature
/// (`getUserMedia`) in a hidden web view. WebKit does the recording in its
/// own processes, where the rule that stops a keyboard from recording does
/// not apply. Apple does not document this for keyboards, so the keyboard
/// falls back to opening the app whenever it fails.
///
/// Adapted from "ios-keyboard-dictation" by Stephan Cilliers,
/// https://github.com/stephancill/ios-keyboard-dictation (MIT License,
/// Copyright (c) 2026 Stephan Cilliers).
@MainActor
final class WebAudioCapture: NSObject, KeyboardAudioSource {
    static let sampleRate: Double = 16_000

    var onReady: (() -> Void)?
    var onStarted: (() -> Void)?
    var onAudio: ((Data, Float) -> Void)?
    var onEnded: ((String) -> Void)?

    private(set) var isReady = false
    private(set) var isCapturing = false
    private let webView: WKWebView
    private var heartbeat: Timer?
    private static let origin = URL(string: "https://keyboard-dictation.invalid/")

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        super.init()
        configuration.userContentController.add(WeakMessageHandler(self), name: "capture")
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
    }

    /// The web view must sit in the keyboard's view for WebKit to record.
    func attach(to view: UIView) {
        if webView.superview === view { return }
        view.addSubview(webView)
        view.sendSubviewToBack(webView)
        // An https address (never fetched) gives the page the "secure" status the microphone needs.
        webView.loadHTMLString(Self.page, baseURL: Self.origin)
    }

    func start() {
        guard isReady, !isCapturing else { return }
        isCapturing = true
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            // With its recorder gone, the timer has nothing left to do.
            guard self != nil else {
                timer.invalidate()
                return
            }
            Task { @MainActor in self?.webView.evaluateJavaScript("captureHeartbeat(); 0", completionHandler: nil) }
        }
        webView.evaluateJavaScript("startCapture(); 0") { [weak self] _, error in
            if let error = error {
                let reason = error.localizedDescription
                Task { @MainActor in self?.finish(reason: "failed: \(reason)") }
            }
        }
    }

    func stop() {
        guard isCapturing else { return }
        webView.evaluateJavaScript("stopCapture(); 0", completionHandler: nil)
        finish(reason: "stopped")
    }

    private func finish(reason: String) {
        heartbeat?.invalidate()
        heartbeat = nil
        guard isCapturing else { return }
        isCapturing = false
        onEnded?(reason)
    }

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            onReady?()
        case "started":
            onStarted?()
        case "audio":
            guard isCapturing, let base64 = message["data"] as? String, let data = Data(base64Encoded: base64) else { return }
            onAudio?(data, (message["rms"] as? NSNumber)?.floatValue ?? 0)
        case "interrupted", "failed":
            finish(reason: "\(type): \(message["reason"] as? String ?? "unknown")")
        default:
            break
        }
    }

    // The page stops the microphone by itself if the keyboard stops sending
    // heartbeats for 3 seconds (it was dismissed, suspended or crashed), so
    // it can never keep recording unseen.
    private static let page = """
    <!doctype html><html><body><script>
    const targetRate = \(Int(sampleRate));
    const post = message => window.webkit.messageHandlers.capture.postMessage(message);
    const encode = samples => {
      const bytes = new Uint8Array(samples.buffer, samples.byteOffset, samples.length * 2);
      let binary = '';
      for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      return btoa(binary);
    };
    let lastHeartbeat = performance.now();
    window.captureHeartbeat = () => { lastHeartbeat = performance.now(); };
    let stopCapture = () => {};
    window.stopCapture = () => stopCapture();
    window.startCapture = async () => {
      let stopping = false, stream, context, source, processor, sink, watchdog;
      const audioSession = navigator.audioSession;
      const previousType = audioSession?.type ?? 'auto';
      const cleanup = () => {
        if (stopping) return;
        stopping = true;
        clearInterval(watchdog);
        if (processor) { processor.onaudioprocess = null; processor.disconnect(); }
        source?.disconnect();
        sink?.disconnect();
        stream?.getTracks().forEach(track => track.stop());
        context?.close().catch(() => {});
        try { if (audioSession) audioSession.type = previousType; } catch (_) {}
      };
      const interrupted = reason => { if (!stopping) { cleanup(); post({ type: 'interrupted', reason }); } };
      stopCapture = cleanup;
      try {
        try { if (audioSession) audioSession.type = 'play-and-record'; } catch (_) {}
        stream = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
        });
        if (stopping) { stream.getTracks().forEach(track => track.stop()); return; }
        const track = stream.getAudioTracks()[0];
        track.onended = () => interrupted('track-ended');
        // The audio context is only made now: making one earlier can take over the phone's sound.
        context = new AudioContext({ latencyHint: 'interactive' });
        await context.resume();
        processor = context.createScriptProcessor(1024, 1, 1);
        sink = context.createGain();
        sink.gain.value = 0;
        processor.connect(sink);
        sink.connect(context.destination);
        source = context.createMediaStreamSource(stream);
        source.connect(processor);
        context.onstatechange = () => { if (context.state !== 'running') interrupted('context-' + context.state); };
        if (audioSession) audioSession.onstatechange = () => { if (audioSession.state === 'interrupted') interrupted('audio-session-interrupted'); };
        lastHeartbeat = performance.now();
        watchdog = setInterval(() => { if (performance.now() - lastHeartbeat > 3000) interrupted('keyboard-went-away'); }, 500);
        const step = context.sampleRate / targetRate;
        let position = 0, sum = 0, count = 0;
        processor.onaudioprocess = event => {
          const input = event.inputBuffer.getChannelData(0);
          const output = new Int16Array(Math.ceil(input.length / step) + 1);
          let written = 0, energy = 0;
          for (const sample of input) {
            energy += sample * sample; sum += sample; count += 1; position += 1;
            if (position >= step) {
              position -= step;
              output[written++] = Math.max(-1, Math.min(1, sum / count)) * 32767;
              sum = 0; count = 0;
            }
          }
          if (written > 0) post({ type: 'audio', data: encode(output.subarray(0, written)), rms: Math.sqrt(energy / input.length) });
        };
        post({ type: 'started', sampleRate: context.sampleRate });
      } catch (error) {
        if (stopping) return;
        cleanup();
        post({ type: 'failed', reason: error.name + ': ' + error.message });
      }
    };
    post({ type: 'ready' });
    </script></body></html>
    """
}

extension WebAudioCapture: WKUIDelegate, WKNavigationDelegate {
    /// The app's own microphone permission still applies; this only skips the
    /// extra question a web page would normally ask.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        finish(reason: "interrupted: the recorder stopped unexpectedly")
        webView.loadHTMLString(Self.page, baseURL: Self.origin)
    }
}

/// Breaks the loop of references between the web view and its message handler.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WebAudioCapture?

    init(_ target: WebAudioCapture) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { target?.handle(body) }
    }
}
