import UIKit
import XCTest

/// Stands in for the text field the keyboard types into.
final class FakeTextField: NSObject, UITextDocumentProxy {
    var text = ""
    /// The end of `text` that is still being composed (pinyin letters waiting for a word).
    private(set) var marked = ""
    var returnKeyType: UIReturnKeyType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    var autocorrectionType: UITextAutocorrectionType = .default
    var keyboardType: UIKeyboardType = .default
    let documentIdentifier = UUID()

    /// Some apps tell a keyboard nothing about the text around the cursor.
    var hidesText = false
    var documentContextBeforeInput: String? { text.isEmpty || hidesText ? nil : text }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var hasText: Bool { !text.isEmpty }

    // Like a real text field: typing replaces the marked letters.
    func insertText(_ text: String) {
        dropMarked()
        self.text += text
    }
    func deleteBackward() {
        marked = ""
        if !text.isEmpty { text.removeLast() }
    }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {
        dropMarked()
        text += markedText
        marked = markedText
    }
    func unmarkText() { marked = "" }
    private func dropMarked() {
        if !marked.isEmpty, text.hasSuffix(marked) { text.removeLast(marked.count) }
        marked = ""
    }
    /// What the app does when the user taps somewhere else mid-word: the
    /// letters stay as ordinary text and the cursor (the end, here) moves on.
    func endCompositionAsTheAppWould(thenAdd more: String = "") {
        marked = ""
        text += more
    }
}

/// The real keyboard, loaded outside the system keyboard so a test can press
/// its keys and see what it types.
@MainActor
final class KeyboardRig {
    let keyboard = KeyboardViewController()
    let field = FakeTextField()
    let folder: URL
    let window: UIWindow
    private let suite: String

    /// `isolatedSignals: false` lets the keyboard signal the real app in the same process.
    /// `configure` runs before the keyboard loads, for tests that give it a stand-in microphone.
    init(width: CGFloat = 393, dark: Bool = false, isolatedSignals: Bool = true, configure: ((KeyboardViewController) -> Void)? = nil) {
        let id = UUID().uuidString
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("saylah-kb-\(id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Bridge.overrideDirectory = folder
        Bridge.signalPrefixOverride = isolatedSignals ? "saylah-test-\(id)" : nil
        suite = "saylah-kb-\(id)"
        // The tests written before the quick tidy came first expect the recording's own
        // write-up to be what is typed; the stand-in Gemini answers well within this wait.
        // SlowGeminiTests sets the waits it is about, the real default included.
        LocalDictation.quickSeconds = 3.5
        LocalDictation.slowSeconds = 8.0
        KeyboardViewController.swapWithinSeconds = 8.0
        KeyboardViewController.forgetUnsent()

        let frame = CGRect(x: 0, y: 0, width: width, height: 266)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let w: UIWindow
        if let scene = scene {
            w = UIWindow(windowScene: scene)
            w.frame = frame
        } else {
            w = UIWindow(frame: frame)
        }
        w.overrideUserInterfaceStyle = dark ? .dark : .light
        window = w

        // Nothing is left over from a keyboard an earlier test closed mid-dictation.
        KeyboardViewController.forgetHeld()
        KeyboardViewController.forgetPaused()
        KeyboardViewController.pausedFile = folder.appendingPathComponent("paused.pcm")
        KeyboardViewController.placeNow = nil
        keyboard.defaults = UserDefaults(suiteName: suite) ?? UserDefaults.standard
        keyboard.proxyOverride = field
        keyboard.fullAccessOverride = true
        keyboard.globeOverride = true
        // Recording inside the keyboard stays off unless a test asks for it.
        keyboard.localMicAllowed = false
        // Suggestions and word choices appear at once, so a test can read them
        // straight after typing. Tests of the waiting itself switch this back on.
        keyboard.deferTypingHelp = false
        configure?(keyboard)
        keyboard.loadViewIfNeeded()
        keyboard.view.frame = frame
        w.addSubview(keyboard.view)
        keyboard.beginAppearanceTransition(true, animated: false)
        keyboard.endAppearanceTransition()
        layout()
    }

    func close() {
        // A test that ends while the keyboard listens sends nothing and keeps nothing.
        keyboard.dropDictation()
        hide()
        KeyboardViewController.forgetHeld()
        KeyboardViewController.forgetPaused()
        KeyboardViewController.forgetUnsent()
        keyboard.view.removeFromSuperview()
        Bridge.overrideDirectory = nil
        Bridge.signalPrefixOverride = nil
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    func layout() {
        keyboard.view.setNeedsLayout()
        keyboard.view.layoutIfNeeded()
    }

    var keys: [KeyButton] {
        var found: [KeyButton] = []
        var queue: [UIView] = [keyboard.view]
        while !queue.isEmpty {
            let v = queue.removeFirst()
            if let k = v as? KeyButton { found.append(k) }
            queue.append(contentsOf: v.subviews)
        }
        return found
    }

    func has(_ key: Key) -> Bool {
        keys.contains { $0.key == key }
    }

    func tap(_ key: Key, file: StaticString = #filePath, line: UInt = #line) {
        guard let button = keys.first(where: { $0.key == key }) else {
            XCTFail("there is no \(key) key on this page", file: file, line: line)
            return
        }
        if key == .backspace {
            button.sendActions(for: .touchDown)
            button.sendActions(for: .touchUpInside)
        } else {
            button.sendActions(for: .touchUpInside)
        }
    }

    /// Where the middle of a key is, in the key area's own coordinates.
    func middle(_ key: Key, file: StaticString = #filePath, line: UInt = #line) -> CGPoint {
        // Keys made a moment ago (after a change of page or language) have no place until laid out.
        layout()
        guard let button = keys.first(where: { $0.key == key }) else {
            XCTFail("there is no \(key) key on this page", file: file, line: line)
            return .zero
        }
        return button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: keyboard.rowsStack)
    }

    /// A finger lands on a key and stays there. Letters go through the key
    /// area's own touch handling, as real fingers do.
    func press(_ key: Key, file: StaticString = #filePath, line: UInt = #line) {
        guard let button = keys.first(where: { $0.key == key }) else {
            XCTFail("there is no \(key) key on this page", file: file, line: line)
            return
        }
        if case .char(let c) = key {
            keyboard.rowsStack.began(c, at: middle(key), time: ProcessInfo.processInfo.systemUptime)
        } else {
            button.sendActions(for: .touchDown)
        }
    }

    /// The finger lifts off the key it was pressing.
    func lift(_ key: Key, file: StaticString = #filePath, line: UInt = #line) {
        guard let button = keys.first(where: { $0.key == key }) else {
            XCTFail("there is no \(key) key on this page", file: file, line: line)
            return
        }
        if case .char(let c) = key {
            keyboard.rowsStack.ended(c, at: middle(key))
        } else {
            button.sendActions(for: .touchUpInside)
        }
    }

    /// Presses letter and symbol keys one by one.
    func type(_ characters: String, file: StaticString = #filePath, line: UInt = #line) {
        for c in characters {
            tap(.char(String(c)), file: file, line: line)
        }
    }

    /// The keyboard goes out of sight, as when a chat is scrolled or the text field is left.
    func hide() {
        keyboard.beginAppearanceTransition(false, animated: false)
        keyboard.endAppearanceTransition()
    }

    /// The keyboard comes back, as when the text field is tapped again.
    func show() {
        keyboard.beginAppearanceTransition(true, animated: false)
        keyboard.endAppearanceTransition()
    }

    func tapMic() {
        keyboard.micButton.sendActions(for: .touchUpInside)
    }

    var status: String {
        keyboard.statusLabel.text ?? ""
    }

    var candidates: [String] {
        keyboard.candidateStack.arrangedSubviews.compactMap { ($0 as? UIButton)?.title(for: .normal) }
    }

    func tapCandidate(_ word: String, file: StaticString = #filePath, line: UInt = #line) {
        let buttons = keyboard.candidateStack.arrangedSubviews.compactMap { $0 as? UIButton }
        guard let button = buttons.first(where: { $0.title(for: .normal) == word }) else {
            XCTFail("\(word) is not offered; offered: \(candidates.prefix(8))", file: file, line: line)
            return
        }
        button.sendActions(for: .touchUpInside)
    }

    /// A picture of the keyboard as drawn, for a person to look at.
    func picture() -> UIImage {
        layout()
        let traits = window.traitCollection
        let bounds = keyboard.view.bounds
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: UIGraphicsImageRendererFormat(for: traits))
        return renderer.image { context in
            traits.performAsCurrent {
                UIColor.systemGray5.setFill()
                context.fill(bounds)
                self.keyboard.view.layer.render(in: context.cgContext)
            }
        }
    }
}

extension XCTestCase {
    func keep(_ image: UIImage, named name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
