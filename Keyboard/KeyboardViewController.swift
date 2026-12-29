import UIKit
import SayLahCore

/// The SayLah keyboard: a normal typing keyboard (English, plus basic
/// pinyin for Chinese) with a microphone bar on top.
///
/// iOS does not let keyboards use the microphone, so the mic button asks
/// the SayLah app to record. The finished text comes back through the
/// shared folder and is typed here. See Shared/Bridge.swift.
final class KeyboardViewController: UIInputViewController {
    // MARK: state

    private var page: KeyPage = .letters
    private var chinese = false
    private var shifted = false
    private var capsLock = false
    private var lastShiftTap = Date.distantPast
    private var pinyin = ""
    private var candidates: [PinyinEngine.Candidate] = []
    private lazy var engine: PinyinEngine? = {
        let e = PinyinEngine()
        e?.learned = (defaults.dictionary(forKey: "pinyinLearned") as? [String: String]) ?? [:]
        return e
    }()

    // English typing help
    private lazy var english = EnglishHelper(kept: defaults.stringArray(forKey: "keptWords") ?? [])
    private var suggestions: [EnglishHelper.Suggestion] = []
    /// The word the suggestions on show were worked out for.
    private var suggestionsWord = ""
    /// Suggestions and word choices are worked out a moment after a key, not
    /// during it, so that a letter appears the instant its key is pressed.
    /// The tests switch this off to see the result straight away.
    var deferTypingHelp = true
    private var suggestionWork: DispatchWorkItem?
    private var suggestionTicket = 0
    private var candidateWork: DispatchWorkItem?
    private var moreCandidatesWork: DispatchWorkItem?
    /// The letters `candidates` was worked out for.
    private var candidatesFor = ""
    /// How quickly the keys respond, for the app's Keyboard speed screen.
    private var typing = Bridge.Typing()
    private var typingUnsaved = false
    private var lastKeyAt = Date.distantPast
    /// Whether the keyboard may reach the shared folder and vibrate; asked once each time it appears.
    private var fullAccessNow: Bool?
    /// The last auto-correction, so one tap on delete can take it back.
    private var lastCorrection: (typed: String, changedTo: String)?
    /// A word the user just restored: leave it alone this time.
    private var leaveAlone = ""
    /// Text replacements from the iPhone's own settings (shortcut -> phrase).
    private var replacements: [String: String] = [:]
    private var config = Bridge.Config()
    private var pollCount = 0
    private var dictationActive = false
    private let tapFeedback = UIImpactFeedbackGenerator(style: .light)
    private let preview = UILabel()
    private var spaceTravel: CGFloat = 0

    private var style = "neutral"
    private var styleChosen = false
    private var waitingForApp = false
    private var waitingSince = Date.distantPast
    private var lastInsertCount = 0
    private var undoUntil = Date.distantPast
    private var shownNote = ""
    private var noteUntil = Date.distantPast

    // Learning from corrections (see `beginWatch`).
    /// The dictation just typed, followed so that a word corrected in the text field is remembered.
    private var watch: EditWatch?
    private var watchSince = Date.distantPast
    private var watchLookedAt = Date.distantPast
    /// The text field has changed since the watch last looked.
    private var watchDirty = false
    /// A dictation is followed for this long after it is typed.
    static let watchSeconds = 600.0
    /// Until then, the note is shown in place of word suggestions: it says something that must not be missed.
    private var noteFirstUntil = Date.distantPast

    private var pollTimer: Timer?
    private var deleteTimer: Timer?
    private var deleteTicks = 0
    private var changedObserver: DarwinObserver?
    var defaults = UserDefaults.standard

    // The automated tests stand in for the text field and the system here.
    var proxyOverride: UITextDocumentProxy?
    var fullAccessOverride: Bool?
    var globeOverride: Bool?

    // Recording inside the keyboard (see LocalDictation.swift).
    /// The tests switch this off, or supply their own sound and Gemini reply.
    var localMicAllowed = true
    var audioSourceOverride: KeyboardAudioSource?
    var geminiOverride: GeminiClient?
    /// The tests' stand-in for the live-text connection. Without one, a test never connects to Google.
    var liveSocketOverride: (() -> LiveSocket)?
    /// Recording here failed, so the mic button opens the app until the keyboard is next loaded.
    private(set) var localMicBroken = false
    private var local: LocalDictation?
    /// Live text typed the moment speech ended, which the tidied version may still replace.
    private var pendingEarly: String?
    /// Hold to talk: when the mic key went down, and whether that press started the recording.
    private var micDownAt = Date.distantPast
    private var startedByPress = false
    /// Holding the mic key at least this long makes letting go stop the recording.
    static let holdSeconds = 0.5
    /// The most recent dictation, for the Last button.
    private var lastDictation: Bridge.Last?

    // A dictation the keyboard closed on (see `holdDictation`).
    /// What was being heard or written up when the keyboard went out of sight.
    /// Kept in memory only, and only until the keyboard is back.
    struct HeldDictation {
        /// When its write-up began: a Last newer than this is its text.
        var at = Date()
        /// When the keyboard closed on it.
        var closedAt = Date()
        /// What sat before the cursor, to tell whether the keyboard is back in the same place.
        var before = ""
        var document: UUID?
        /// False when nothing is known about where it was being dictated.
        var placeKnown = true
        /// Why it could not be written up, if it could not.
        var problem: String?
    }
    /// A recording the keyboard closed on while it was still listening. Back in
    /// the same place soon enough, listening carries on by itself; otherwise
    /// it is written up as it stands. Kept in memory, with the sound also in a
    /// file in case iOS ends the keyboard before it is back.
    struct PausedDictation {
        var carried: LocalDictation.Carried
        var at = Date()
        var before = ""
        var document: UUID?
    }
    static var paused: PausedDictation?
    static var pausedFile = FileManager.default.temporaryDirectory.appendingPathComponent("saylah-paused.pcm")
    /// Back within this long, listening carries on without a tap.
    static let resumeSeconds = 60.0
    /// A paused recording found on disk older than this is thrown away unheard.
    static let pausedFileSeconds = 3600.0
    private var lookedForPausedFile = false
    /// A recording Gemini could not be reached for. It waits on disk for a tap on Retry.
    static var unsentFile = FileManager.default.temporaryDirectory.appendingPathComponent("saylah-unsent.pcm")
    static let unsentSeconds = 3600.0
    /// The better text replaces a quick tidy only if it comes within this long of it.
    static var swapWithinSeconds = 8.0
    /// When it was kept; nil when there is none. Read from the file once, then kept in step.
    private static var unsentAt: Date?
    private static var lookedForUnsent = false

    static var hasUnsent: Bool {
        if !lookedForUnsent {
            lookedForUnsent = true
            unsentAt = (try? FileManager.default.attributesOfItem(atPath: unsentFile.path))?[.modificationDate] as? Date
        }
        guard let at = unsentAt else { return false }
        if Date().timeIntervalSince(at) < unsentSeconds { return true }
        forgetUnsent()
        return false
    }

    static func keepUnsent(_ audio: Data) {
        do {
            try audio.write(to: unsentFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            unsentAt = Date()
            lookedForUnsent = true
        } catch {
            forgetUnsent()
        }
    }

    static func forgetUnsent() {
        try? FileManager.default.removeItem(at: unsentFile)
        unsentAt = nil
        lookedForUnsent = true
    }

    /// Sends the kept recording to Gemini again. False when there is none to send.
    private func retryUnsent() -> Bool {
        guard KeyboardViewController.hasUnsent else { return false }
        let config = Bridge.readConfig()
        guard let local = prepareLocalMic(config: config), local.phase == .idle else {
            flash("Still busy… try Retry again in a moment.")
            return true
        }
        guard let pcm = try? Data(contentsOf: KeyboardViewController.unsentFile), !pcm.isEmpty else {
            KeyboardViewController.forgetUnsent()
            refreshStatus()
            return false
        }
        // If it fails again, it is kept again.
        noteUntil = Date.distantPast
        KeyboardViewController.forgetUnsent()
        KeyboardViewController.forgetHeld()
        noteDictationPlace()
        local.writeUp(LocalDictation.Carried(pcm: pcm, style: defaults.string(forKey: "unsentStyle") ?? style), typedLater: false)
        signalFeedback()
        refreshStatus()
        return true
    }
    /// A paused recording waits for a tap on the mic: the keyboard cannot tell whether this is the same text field.
    private var pausedWaiting = false
    /// The dictation now being heard carries on a paused one.
    private var startedWithCarry = false

    /// Whether the keyboard is back where a dictation was made.
    enum Place { case same, unsure, different }
    /// Where the keyboard was a moment ago, sampled while it shows.
    static var placeNow: (before: String, document: UUID?)?
    /// Where the keyboard was before it last went out of sight.
    private var placeBefore: (before: String, document: UUID?)?
    /// The mic was tapped on this keyboard since it appeared, or the app was heard listening while it showed.
    private var askedHere = false
    private var heardListeningHere = false
    /// What Undo would take out, to check it is still there.
    private var lastInserted = ""
    /// When live text was typed early.
    private var earlyAt = Date.distantPast
    /// A tidied text that could not be swapped in because the app shows the keyboard
    /// nothing of its text field: a tap on Last swaps it in.
    private var waitingSwap: (early: String, better: String, at: Date)?
    /// Shared by every keyboard in this process: iOS may make a new one each time the keyboard shows.
    static var held: HeldDictation?
    /// Asks iOS to let the write-up finish after the keyboard has closed.
    private static var heldWork: DispatchSemaphore?
    /// Back in the same place within this long, the words are typed without asking.
    static let heldTypeSeconds = 180.0
    /// Straight after the keyboard appears, the app may not have said yet what is in its text field.
    static let settleSeconds = 0.3
    /// The held dictation is still being written up.
    private var heldWaiting = false
    /// The keyboard is on screen, and since when.
    private var showing = false
    private var shownAt = Date.distantPast
    /// Where the cursor was when the dictation began. Not read again as the keyboard
    /// closes: by then the app may already have let go of its text field.
    private var dictationBefore = ""
    private var dictationDocument: UUID?
    private var proxy: UITextDocumentProxy { proxyOverride ?? textDocumentProxy }
    private var fullAccess: Bool {
        if let override = fullAccessOverride { return override }
        if let known = fullAccessNow { return known }
        let now = hasFullAccess
        fullAccessNow = now
        return now
    }

    // MARK: views

    private let topBar = UIStackView()
    let styleButton = UIButton(type: .system)
    let statusLabel = UILabel()
    let undoButton = UIButton(type: .system)
    /// Shown while listening: throws the recording away.
    let cancelButton = UIButton(type: .system)
    /// Types the most recent dictation again.
    let lastButton = UIButton(type: .system)
    let meter = LevelMeter()
    let micButton = UIButton(type: .system)
    private let candidateScroll = UIScrollView()
    let candidateStack = UIStackView()
    /// The pinyin letters as last shown inside the text itself (see `showComposition`).
    private var markedShown = ""
    /// The text field reported those letters back, so a later mismatch means the app ended the composition.
    private var markedConfirmed = false
    let rowsStack = KeyArea()
    let touchBacking = TouchBacking(frame: .zero)
    /// Covers the keys while listening, showing the words as they are heard.
    let livePanel = UIView()
    let liveLabel = UILabel()
    private var heightConstraint: NSLayoutConstraint?

    // MARK: lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        style = defaults.string(forKey: "style") ?? Bridge.readConfig().defaultStyle
        styleChosen = defaults.string(forKey: "style") != nil
        chinese = defaults.bool(forKey: "chinese")
        loadConfig()
        // Whisper on this iPhone, if the app has downloaded it (see OnDevice.swift).
        #if !SAYLAH_TESTS
        if OnDevice.makeModel == nil { OnDevice.makeModel = { WhisperSpeechModel() } }
        #endif
        OnDevice.keyboardStarted()
        buildTouchBacking()
        buildTopBar()
        buildRows()
        buildPreview()
        rebuildKeys()
        refreshStatus()
        // Only inside a real keyboard: the iPhone's text replacements ("omw" -> "On my way!").
        if proxyOverride == nil {
            requestSupplementaryLexicon { [weak self] lexicon in
                var map: [String: String] = [:]
                for entry in lexicon.entries where entry.userInput != entry.documentText {
                    map[entry.userInput.lowercased()] = entry.documentText
                }
                DispatchQueue.main.async { self?.replacements = map }
            }
        }
    }

    func loadConfig() {
        config = Bridge.readConfig()
        forgetIfTheAppWasWiped()
        // Words learned from corrections since the app was last open.
        for word in Kit.learned().map({ $0.meant }) where !config.words.contains(word) { config.words.append(word) }
        english.setWords(config.words)
        lastDictation = Bridge.readLast()
    }

    /// "Delete all my data" in the app reaches the keyboard too: the small lists it
    /// keeps for itself (words it was told not to correct, the Chinese characters
    /// picked most, corrections seen once) are emptied the next time it loads.
    private func forgetIfTheAppWasWiped() {
        guard config.wipedAt > defaults.double(forKey: "wipeSeen") else { return }
        for key in ["undoneCorrections", "keptWords", "pinyinLearned", "correctionsSeen", "lastResultID", "lastHintShown"] {
            defaults.removeObject(forKey: key)
        }
        defaults.set(config.wipedAt, forKey: "wipeSeen")
        english.forgetKept()
        engine?.learned = [:]
        watch = nil
        KeyboardViewController.forgetHeld()
        KeyboardViewController.forgetPaused()
        KeyboardViewController.placeNow = nil
    }

    /// As tall as Apple's keyboard upright; lower on its side, where the screen is short.
    static func height(forScreen size: CGSize) -> CGFloat {
        size.width > size.height ? 196 : 266
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let wanted = KeyboardViewController.height(forScreen: UIScreen.main.bounds.size)
        if let h = heightConstraint, h.constant != wanted { h.constant = wanted }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if heightConstraint == nil, let v = view {
            let h = v.heightAnchor.constraint(equalToConstant: KeyboardViewController.height(forScreen: UIScreen.main.bounds.size))
            h.priority = UILayoutPriority(999)
            h.isActive = true
            heightConstraint = h
        }
        showing = true
        shownAt = Date()
        lookedForPausedFile = false
        pausedWaiting = false
        askedHere = false
        heardListeningHere = false
        placeBefore = KeyboardViewController.placeNow
        // Once the app has said what is in its text field, carry on or type what the keyboard closed on.
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardViewController.settleSeconds + 0.02) { [weak self] in
            self?.settlePaused()
            self?.settleHeld()
        }
        fullAccessNow = nil
        loadConfig()
        loadTypingTimes()
        updateShiftForContext()
        refreshSuggestions()
        startPolling()
        // Get the recorder ready now, so the first mic tap starts at once.
        _ = prepareLocalMic(config: config)
        poll()
        // If the app asked for it: see whether Whisper can be loaded inside the keyboard.
        Task { await OnDevice.keyboardTrialIfAsked() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        settlePaused()
        settleHeld()
        releaseEdgeTouches()
        // Load the dictionaries now, not on the first key.
        if config.keyHaptics && fullAccess { tapFeedback.prepare() }
        english.warmUp()
        if chinese {
            DispatchQueue.main.async { [weak self] in _ = self?.engine }
        }
    }

    /// iOS holds back touches near the screen edges while it decides whether
    /// they begin a system swipe, which makes the outer keys (q, a, p, l and
    /// the bottom row) feel late. Tell it to pass them on at once.
    private func releaseEdgeTouches() {
        // The recognizers that hold touches back sit on the views that iOS
        // wraps the keyboard in, all the way up to its window.
        var holder: UIView? = view
        while let wrapper = holder {
            wrapper.gestureRecognizers?.forEach { recognizer in
                if recognizer.delaysTouchesBegan { recognizer.delaysTouchesBegan = false }
            }
            holder = wrapper.superview
        }
        // iOS forgets this request when the keyboard changes size or app, so it
        // is asked again, though not on every small layout while typing.
        if Date().timeIntervalSince(edgesAskedAt) > 1 {
            edgesAskedAt = Date()
            setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        }
    }
    private var edgesAskedAt = Date.distantPast

    /// Ask iOS to let the keyboard have a touch at the screen's edges before its own edge swipes.
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        [.left, .right, .bottom]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The keyboard's window can arrive after it first appears, so do this here as well.
        releaseEdgeTouches()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        // iOS closes a keyboard that holds too much memory; Whisper can be loaded again when needed.
        if !(local?.isBusy ?? false) { Task { await OnDevice.unload() } }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Half-typed pinyin stays in the text as plain letters.
        commitPinyinRaw()
        saveTypingTimes()
        stopPolling()
        deleteTimer?.invalidate()
        deleteTimer = nil
        preview.isHidden = true
        showing = false
        startedByPress = false
        // What was last seen of the text field is how the dictation was left.
        endWatch()
        // The microphone never stays on once the keyboard is out of sight. What
        // was said up to now is not thrown away, though: scrolling a chat closes
        // the keyboard, and losing a dictation to that is worse than typing it late.
        if let local = local {
            switch local.phase {
            case .starting, .listening:
                // Too short a recording is dropped by `pause` itself. One that was
                // being carried on is handed back whole, even if the microphone had not restarted yet.
                if let carried = local.pause() { pauseDictation(carried) }
            case .writing:
                local.keyboardGone = true
                holdDictation()
            case .idle:
                break
            }
        }
    }

    /// Stops listening and drops what was heard, with nothing sent or kept.
    func dropDictation() {
        local?.cancel()
        KeyboardViewController.forgetHeld()
        KeyboardViewController.forgetPaused()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if watch != nil { watchDirty = true }
        dropCompositionIfTheAppEndedIt()
        updateShiftForContext()
        updateEnterTitle()
        scheduleSuggestions()
    }

    // MARK: building

    /// Without this, taps in the gaps between keys never reach the keyboard (see `TouchBacking`).
    private func buildTouchBacking() {
        guard let root = view else { return }
        touchBacking.translatesAutoresizingMaskIntoConstraints = false
        root.insertSubview(touchBacking, at: 0)
        NSLayoutConstraint.activate([
            touchBacking.topAnchor.constraint(equalTo: root.topAnchor),
            touchBacking.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            touchBacking.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            touchBacking.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        ])
    }

    private func buildTopBar() {
        guard let root = view else { return }
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 8
        topBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(topBar)

        styleButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        styleButton.tintColor = .systemBlue
        undoButton.tintColor = .systemBlue
        styleButton.addTarget(self, action: #selector(cycleStyle), for: .touchUpInside)
        styleButton.setContentHuggingPriority(.required, for: .horizontal)
        styleButton.accessibilityHint = "Changes the writing style used for dictation"

        statusLabel.font = .systemFont(ofSize: 14)
        statusLabel.textColor = .secondaryLabel
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.75
        statusLabel.numberOfLines = 2
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        undoButton.setTitle("Undo", for: .normal)
        undoButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        undoButton.addTarget(self, action: #selector(undoInsert), for: .touchUpInside)
        undoButton.isHidden = true
        undoButton.setContentHuggingPriority(.required, for: .horizontal)

        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        cancelButton.tintColor = .systemBlue
        cancelButton.addTarget(self, action: #selector(cancelDictation), for: .touchUpInside)
        cancelButton.isHidden = true
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)
        cancelButton.accessibilityHint = "While listening, throws the recording away. While writing, stops waiting for it."

        lastButton.setTitle("Last", for: .normal)
        lastButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        lastButton.tintColor = .systemBlue
        lastButton.addTarget(self, action: #selector(typeLastAgain), for: .touchUpInside)
        lastButton.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(typeLastExact(_:))))
        lastButton.isHidden = true
        lastButton.setContentHuggingPriority(.required, for: .horizontal)
        lastButton.accessibilityLabel = "Type the last dictation again"
        lastButton.accessibilityHint = "Touch and hold to type your exact words instead"

        meter.isHidden = true
        meter.setContentHuggingPriority(.required, for: .horizontal)

        micButton.setImage(UIImage(systemName: "mic.fill"), for: .normal)
        micButton.tintColor = .white
        micButton.backgroundColor = .systemBlue
        micButton.layer.cornerRadius = 20
        micButton.addTarget(self, action: #selector(micDown), for: .touchDown)
        micButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        micButton.addTarget(self, action: #selector(micSlidOff), for: [.touchUpOutside, .touchCancel])
        micButton.accessibilityLabel = "Dictate"
        micButton.accessibilityHint = "Tap to start and tap again to stop, or hold while you speak"
        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.widthAnchor.constraint(equalToConstant: 64).isActive = true
        micButton.heightAnchor.constraint(equalToConstant: 40).isActive = true

        candidateStack.axis = .horizontal
        candidateStack.spacing = 14
        candidateStack.alignment = .center
        candidateStack.translatesAutoresizingMaskIntoConstraints = false
        candidateScroll.showsHorizontalScrollIndicator = false
        candidateScroll.addSubview(candidateStack)
        candidateScroll.isHidden = true
        candidateScroll.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            candidateStack.leadingAnchor.constraint(equalTo: candidateScroll.contentLayoutGuide.leadingAnchor),
            candidateStack.trailingAnchor.constraint(equalTo: candidateScroll.contentLayoutGuide.trailingAnchor),
            candidateStack.topAnchor.constraint(equalTo: candidateScroll.contentLayoutGuide.topAnchor),
            candidateStack.bottomAnchor.constraint(equalTo: candidateScroll.contentLayoutGuide.bottomAnchor),
            candidateStack.heightAnchor.constraint(equalTo: candidateScroll.frameLayoutGuide.heightAnchor)
        ])

        for v in [styleButton, candidateScroll, statusLabel, meter, lastButton, undoButton, cancelButton, micButton] as [UIView] {
            topBar.addArrangedSubview(v)
        }
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 2),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            topBar.heightAnchor.constraint(equalToConstant: 44),
            candidateScroll.heightAnchor.constraint(equalToConstant: 44),
            styleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            undoButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            lastButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    /// The enlarged letter shown above a key while it is pressed.
    private func buildPreview() {
        guard let root = view else { return }
        preview.textAlignment = .center
        preview.font = .systemFont(ofSize: 30)
        preview.textColor = .label
        preview.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.55, alpha: 1) : UIColor.white }
        preview.layer.cornerRadius = 8
        preview.layer.masksToBounds = true
        preview.layer.borderWidth = 0.5
        preview.layer.borderColor = UIColor.separator.cgColor
        preview.isHidden = true
        preview.isUserInteractionEnabled = false
        preview.isAccessibilityElement = false
        root.addSubview(preview)
    }

    private func buildRows() {
        guard let root = view else { return }
        rowsStack.axis = .vertical
        rowsStack.distribution = .fillEqually
        rowsStack.spacing = 10
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        // Two thumbs: the letters need every finger, not only the first.
        rowsStack.isMultipleTouchEnabled = true
        rowsStack.onPress = { [weak self] key, landed in self?.letterPressed(key, landed: landed) }
        rowsStack.onType = { [weak self] key in
            if case .char(let c) = key.key { self?.typeCharacter(c) }
        }
        rowsStack.onIdle = { [weak self] in self?.preview.isHidden = true }
        rowsStack.onNote = { [weak self] note in self?.count(note) }
        root.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 4),
            rowsStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 3),
            rowsStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -3),
            rowsStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4)
        ])

        // Live text: the newest words sit at the bottom, and older lines slide up out of sight.
        livePanel.translatesAutoresizingMaskIntoConstraints = false
        livePanel.clipsToBounds = true
        livePanel.isHidden = true
        livePanel.isUserInteractionEnabled = false
        liveLabel.translatesAutoresizingMaskIntoConstraints = false
        liveLabel.numberOfLines = 0
        liveLabel.font = .systemFont(ofSize: 18)
        liveLabel.adjustsFontForContentSizeCategory = false
        liveLabel.accessibilityIdentifier = "live-text"
        livePanel.addSubview(liveLabel)
        root.addSubview(livePanel)
        NSLayoutConstraint.activate([
            livePanel.topAnchor.constraint(equalTo: rowsStack.topAnchor),
            livePanel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            livePanel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            livePanel.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            liveLabel.leadingAnchor.constraint(equalTo: livePanel.leadingAnchor, constant: 16),
            liveLabel.trailingAnchor.constraint(equalTo: livePanel.trailingAnchor, constant: -16),
            liveLabel.bottomAnchor.constraint(equalTo: livePanel.bottomAnchor, constant: -14)
        ])
    }

    /// Shows the words heard so far, or a hint before the first ones arrive.
    private func updateLive() {
        let heard = local?.liveText ?? ""
        if heard.isEmpty {
            liveLabel.textColor = .secondaryLabel
            liveLabel.text = local?.phase == .writing ? "" : "Speak now. Your words appear here as you talk."
        } else {
            liveLabel.textColor = .label
            liveLabel.text = heard
        }
    }

    /// Updates letters and the shift key for the current shift state. Keys are
    /// not replaced, so a second finger already resting on a key keeps working.
    private func refreshKeyLabels() {
        for case let row as UIStackView in rowsStack.arrangedSubviews {
            for case let b as KeyButton in row.arrangedSubviews {
                switch b.key {
                case .char(let c):
                    let shown = (page == .letters && (shifted || capsLock) && !chinese) ? c.uppercased() : c
                    b.setTitle(shown, for: .normal)
                    b.accessibilityLabel = shown
                case .shift:
                    let name = capsLock ? "capslock.fill" : (shifted ? "shift.fill" : "shift")
                    b.setImage(UIImage(systemName: name), for: .normal)
                default:
                    break
                }
            }
        }
    }

    private func rebuildKeys() {
        rowsStack.forgetPresses()
        preview.isHidden = true
        for v in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let rows = KeyLayouts.rows(page: page, chinese: chinese, showGlobe: globeOverride ?? needsInputModeSwitchKey)
        for keys in rows {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fill
            row.spacing = 6
            // Every key's width is its weight times the row's unit width, so
            // rows stay centred and no key is squeezed on narrow phones.
            var reference: UIView?
            var referenceWeight: CGFloat = 1
            for key in keys {
                let piece: UIView
                if case .gap(let w) = key {
                    piece = GapView(weight: w)
                } else {
                    let b = KeyButton(key: key)
                    configure(b)
                    piece = b
                }
                row.addArrangedSubview(piece)
                if let first = reference {
                    piece.widthAnchor.constraint(equalTo: first.widthAnchor, multiplier: key.weight / referenceWeight).isActive = true
                } else {
                    reference = piece
                    referenceWeight = key.weight
                }
            }
            rowsStack.addArrangedSubview(row)
        }
        updateEnterTitle()
    }

    private func configure(_ b: KeyButton) {
        switch b.key {
        case .char(let c):
            let shown = (page == .letters && (shifted || capsLock) && !chinese) ? c.uppercased() : c
            b.setTitle(shown, for: .normal)
            b.accessibilityLabel = shown
            // Fingers on letters are handled by `KeyArea`, never by the button.
            // This is for VoiceOver and the tests, which press a key directly.
            b.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
        case .shift:
            let name = capsLock ? "capslock.fill" : (shifted ? "shift.fill" : "shift")
            b.setImage(UIImage(systemName: name), for: .normal)
            b.accessibilityLabel = "Shift"
            b.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
            b.addTarget(self, action: #selector(otherKeyDown), for: .touchDown)
        case .backspace:
            b.setImage(UIImage(systemName: "delete.left"), for: .normal)
            b.accessibilityLabel = "Delete"
            b.addTarget(self, action: #selector(deleteDown), for: .touchDown)
            b.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        case .numbers:
            titleKey(b, "123", "Numbers")
        case .symbols:
            titleKey(b, "#+=", "Symbols")
        case .letters:
            titleKey(b, chinese ? "拼音" : "ABC", "Letters")
        case .language:
            titleKey(b, chinese ? "EN" : "中", chinese ? "Switch to English" : "Switch to Chinese pinyin")
        case .globe:
            b.setImage(UIImage(systemName: "globe"), for: .normal)
            b.accessibilityLabel = "Next keyboard"
            b.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        case .space:
            titleKey(b, chinese ? "空格" : "space", "Space")
            b.titleLabel?.font = .systemFont(ofSize: 15)
            b.accessibilityHint = "Touch and hold, then slide, to move the cursor"
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(spaceHeld(_:)))
            hold.minimumPressDuration = 0.35
            b.addGestureRecognizer(hold)
        case .enter:
            titleKey(b, "return", "Return")
            b.titleLabel?.font = .systemFont(ofSize: 15)
        case .gap:
            break
        }
    }

    private func titleKey(_ b: KeyButton, _ title: String, _ label: String) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 15)
        b.accessibilityLabel = label
        b.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
        b.addTarget(self, action: #selector(otherKeyDown), for: .touchDown)
    }

    @objc private func feedback() {
        if config.keyHaptics && fullAccess {
            tapFeedback.impactOccurred()
            tapFeedback.prepare()
        }
    }

    /// A key other than a letter was touched: letters still held are typed first.
    @objc private func otherKeyDown() {
        rowsStack.typePending()
        feedback()
    }

    /// A finger is on a letter: show it enlarged above the key.
    private func letterPressed(_ sender: KeyButton, landed: Bool) {
        if landed { feedback() }
        guard let root = view, let title = sender.title(for: .normal) else { return }
        let key = sender.convert(sender.bounds, to: root)
        let width = max(key.width + 14, 44)
        var x = key.midX - width / 2
        x = min(max(2, x), root.bounds.width - width - 2)
        preview.text = title
        preview.frame = CGRect(x: x, y: max(0, key.minY - key.height - 6), width: width, height: key.height + 4)
        preview.isHidden = false
        root.bringSubviewToFront(preview)
    }

    /// Holding the space bar turns it into a cursor control, as on the Apple keyboard.
    @objc private func spaceHeld(_ gesture: UILongPressGestureRecognizer) {
        let x = gesture.location(in: view).x
        switch gesture.state {
        case .began:
            commitPinyinRaw()
            spaceTravel = x
            feedback()
            rowsStack.alpha = 0.45
        case .changed:
            let step: CGFloat = 9
            while x - spaceTravel >= step {
                proxy.adjustTextPosition(byCharacterOffset: 1)
                spaceTravel += step
            }
            while spaceTravel - x >= step {
                proxy.adjustTextPosition(byCharacterOffset: -1)
                spaceTravel -= step
            }
        default:
            rowsStack.alpha = 1
            lastCorrection = nil
            updateShiftForContext()
            refreshSuggestions()
        }
    }

    private func updateEnterTitle() {
        let title: String
        switch proxy.returnKeyType ?? .default {
        case .send: title = "send"
        case .search, .google, .yahoo: title = "search"
        case .go: title = "go"
        case .done: title = "done"
        case .next: title = "next"
        case .join: title = "join"
        default: title = "return"
        }
        for case let row as UIStackView in rowsStack.arrangedSubviews {
            for case let b as KeyButton in row.arrangedSubviews where b.key == .enter {
                b.setTitle(!pinyin.isEmpty ? "confirm" : title, for: .normal)
            }
        }
    }

    // MARK: typing

    @objc private func keyTapped(_ sender: KeyButton) {
        preview.isHidden = true
        switch sender.key {
        case .char(let c):
            typeCharacter(c)
        case .shift:
            let now = Date()
            if capsLock {
                capsLock = false
                shifted = false
                lastShiftTap = Date.distantPast
            } else if now.timeIntervalSince(lastShiftTap) < 0.35 {
                capsLock = true
                shifted = true
                lastShiftTap = now
            } else {
                shifted.toggle()
                lastShiftTap = now
            }
            refreshKeyLabels()
        case .numbers:
            commitPinyinRaw()
            page = .numbers
            rebuildKeys()
            scheduleSuggestions()
        case .symbols:
            page = .symbols
            rebuildKeys()
            scheduleSuggestions()
        case .letters:
            page = .letters
            rebuildKeys()
            scheduleSuggestions()
        case .language:
            commitPinyinRaw()
            chinese.toggle()
            defaults.set(chinese, forKey: "chinese")
            if chinese && engine == nil { flash("Chinese typing is not available in this build.") }
            page = .letters
            rebuildKeys()
            scheduleSuggestions()
        case .space:
            typeSpace()
        case .enter:
            if !pinyin.isEmpty {
                commitPinyinRaw()
            } else {
                autocorrectWord()
                proxy.insertText("\n")
            }
            updateShiftForContext()
            scheduleSuggestions()
        default:
            break
        }
    }

    // MARK: how quickly the keys respond

    /// Starts from what is saved, so the count carries on between apps. The
    /// app's "Start again" removes the file, which starts the count afresh.
    func loadTypingTimes() {
        guard fullAccess else { return }
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        if let saved = Bridge.readTyping(), saved.build == build {
            if !typingUnsaved { typing = saved }
        } else {
            typing = Bridge.Typing()
            typing.build = build
            typing.since = Date().timeIntervalSince1970
        }
    }

    /// Written when the typing pauses or the keyboard goes away, never during a key press.
    func saveTypingTimes() {
        guard typingUnsaved, fullAccess else { return }
        typingUnsaved = false
        let snapshot = typing
        if Bridge.overrideDirectory != nil {
            Bridge.writeTyping(snapshot)
        } else {
            DispatchQueue.global(qos: .utility).async { Bridge.writeTyping(snapshot) }
        }
    }

    private func count(_ note: KeyArea.Note) {
        switch note {
        case .landed(let delay, let betweenKeys):
            if let reach = delay {
                typing.timed += 1
                typing.reachTotal += reach
                typing.reachWorst = max(typing.reachWorst, reach)
                if reach > Bridge.Typing.slowReach { typing.reachSlow += 1 }
            }
            if betweenKeys { typing.betweenKeys += 1 }
        case .slid:
            typing.slid += 1
        case .takenAway(let typed):
            typing.takenAway += 1
            if typed { typing.rescued += 1 }
        case .rolledOver:
            typing.rolledOver += 1
        }
        typingUnsaved = true
    }

    private func typeCharacter(_ c: String) {
        // Typing brings the word suggestions back at once.
        noteFirstUntil = Date.distantPast
        if watch != nil { watchDirty = true }
        let started = ProcessInfo.processInfo.systemUptime
        typeCharacterNow(c)
        let took = (ProcessInfo.processInfo.systemUptime - started) * 1000
        typing.keys += 1
        typing.typeTotal += took
        typing.typeWorst = max(typing.typeWorst, took)
        if took > Bridge.Typing.slowType { typing.typeSlow += 1 }
        typingUnsaved = true
        lastKeyAt = Date()
    }

    private func typeCharacterNow(_ c: String) {
        let isLetter = c.count == 1 && (c >= "a" && c <= "z")
        if chinese && page == .letters && isLetter && engine != nil {
            pinyin += c
            showComposition()
            scheduleCandidates()
            return
        }
        commitPinyinRaw()
        let upper = page == .letters && (shifted || capsLock)
        // Punctuation ends the word, so fix it first. An apostrophe is part of a word.
        if KeyboardViewController.wordEnders.contains(c) { autocorrectWord() }
        if isLetter || c == "'" { lastCorrection = nil }
        proxy.insertText(upper ? c.uppercased() : c)
        if shifted && !capsLock {
            shifted = false
            refreshKeyLabels()
        }
        if page != .letters && (c == "'" ) {
            page = .letters
            rebuildKeys()
        }
        scheduleSuggestions()
    }

    // MARK: English suggestions and auto-correction

    /// Punctuation that ends a word in a sentence (not @ / - and the like, which sit inside addresses).
    private static let wordEnders: Set<String> = [".", ",", "?", "!", ";", ":", ")", "\""]

    /// Whether words may be changed by themselves here. A field that asks for
    /// no auto-correction (a search box, a user name, a code) is respected.
    private var fieldAllowsCorrection: Bool {
        if (proxy.autocorrectionType ?? .default) == .no { return false }
        switch proxy.keyboardType ?? .default {
        case .emailAddress, .URL, .numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad:
            return false
        default:
            return true
        }
    }

    /// Whether words may be offered above the keys here. They are, even where
    /// nothing is changed automatically: a suggestion only acts when tapped.
    private var fieldAllowsSuggestions: Bool {
        switch proxy.keyboardType ?? .default {
        case .emailAddress, .numberPad, .phonePad, .decimalPad, .numbersAndPunctuation, .asciiCapableNumberPad:
            return false
        default:
            return true
        }
    }

    private var correctionOn: Bool {
        !chinese && pinyin.isEmpty && fieldAllowsCorrection
    }

    private var suggestionsOn: Bool {
        !chinese && pinyin.isEmpty && fieldAllowsSuggestions
    }

    /// Fixes the word before the cursor as the user moves on from it.
    private func autocorrectWord() {
        lastCorrection = nil
        guard correctionOn else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        let word = EnglishHelper.currentWord(in: before)
        if word.isEmpty { return }
        if word == leaveAlone {
            leaveAlone = ""
            return
        }
        leaveAlone = ""
        // Part of an address or a tag, such as name@mail.com or #topic.
        let lead = before.dropLast(word.count)
        if let joint = lead.last, "@./_-#:".contains(joint) { return }
        var fixed: String?
        if let phrase = replacements[word.lowercased()] {
            fixed = phrase
        } else if config.autocorrect {
            fixed = english.correction(for: word, startsSentence: EnglishHelper.startsSentence(after: String(lead)))
        }
        guard let replacement = fixed, replacement != word else { return }
        for _ in 0..<word.count { proxy.deleteBackward() }
        proxy.insertText(replacement)
        lastCorrection = (word, replacement)
    }

    /// One tap on delete straight after a correction puts back what was typed.
    /// A correction undone twice was not a slip: the word is kept from then on.
    private func noteUndone(_ word: String) {
        let key = word.lowercased()
        var undone = (defaults.dictionary(forKey: "undoneCorrections") as? [String: Int]) ?? [:]
        let times = (undone[key] ?? 0) + 1
        if times >= 2 {
            undone[key] = nil
            english.keep(word)
            defaults.set(Array(english.kept), forKey: "keptWords")
        } else {
            if undone.count > 200 { undone.removeAll() }
            undone[key] = times
        }
        defaults.set(undone, forKey: "undoneCorrections")
    }

    private func undoCorrection() -> Bool {
        guard let last = lastCorrection else { return false }
        lastCorrection = nil
        let before = proxy.documentContextBeforeInput ?? ""
        // The correction may have been set off by a space, a comma or a full stop, which now follows it.
        var tails = [" ", ""]
        if let mark = before.last, !mark.isLetter, !mark.isNumber, mark != " " { tails.insert(String(mark), at: 0) }
        if before.hasSuffix(" "), let mark = before.dropLast().last, !mark.isLetter, !mark.isNumber, mark != " " {
            tails.insert(String(mark) + " ", at: 0)
        }
        for tail in tails where before.hasSuffix(last.changedTo + tail) {
            for _ in 0..<(last.changedTo.count + tail.count) { proxy.deleteBackward() }
            proxy.insertText(last.typed)
            leaveAlone = last.typed
            noteUndone(last.typed)
            return true
        }
        return false
    }

    /// Works the suggestions out now. Used where the wait does not matter;
    /// while typing, `scheduleSuggestions` keeps this off the key press.
    private func refreshSuggestions() {
        suggestionWork?.cancel()
        suggestionTicket += 1
        var next: [EnglishHelper.Suggestion] = []
        var forWord = ""
        if suggestionsOn && page == .letters {
            let before = proxy.documentContextBeforeInput ?? ""
            let word = EnglishHelper.currentWord(in: before)
            if !word.isEmpty {
                let lead = String(before.dropLast(word.count))
                forWord = word
                next = english.suggestions(for: word, startsSentence: EnglishHelper.startsSentence(after: lead),
                                           correct: config.autocorrect && word != leaveAlone,
                                           automatic: fieldAllowsCorrection)
            }
        }
        showSuggestions(next, for: forWord)
    }

    private func showSuggestions(_ next: [EnglishHelper.Suggestion], for word: String) {
        suggestionsWord = word
        if next != suggestions {
            suggestions = next
            refreshCandidates()
        }
    }

    /// Suggestions a moment after the last key: nothing is looked up while
    /// keys are still arriving, and the dictionary is read off the main thread.
    private func scheduleSuggestions() {
        guard deferTypingHelp else {
            refreshSuggestions()
            return
        }
        suggestionWork?.cancel()
        suggestionTicket += 1
        let ticket = suggestionTicket
        let work = DispatchWorkItem { [weak self] in self?.suggestInBackground(ticket) }
        suggestionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func suggestInBackground(_ ticket: Int) {
        guard ticket == suggestionTicket else { return }
        guard suggestionsOn && page == .letters else {
            showSuggestions([], for: "")
            return
        }
        let before = proxy.documentContextBeforeInput ?? ""
        let word = EnglishHelper.currentWord(in: before)
        if word.isEmpty {
            showSuggestions([], for: "")
            return
        }
        let lead = String(before.dropLast(word.count))
        english.suggestions(for: word, startsSentence: EnglishHelper.startsSentence(after: lead),
                            correct: config.autocorrect && word != leaveAlone,
                            automatic: fieldAllowsCorrection) { [weak self] found in
            guard let self = self, ticket == self.suggestionTicket else { return }
            self.showSuggestions(found, for: word)
        }
    }

    private func choose(_ suggestion: EnglishHelper.Suggestion) {
        let before = proxy.documentContextBeforeInput ?? ""
        let word = EnglishHelper.currentWord(in: before)
        // The bar can be a moment behind the typing. A suggestion made for
        // an earlier word must not replace the one being typed now.
        if word.isEmpty || !word.lowercased().hasPrefix(suggestionsWord.lowercased()) {
            refreshSuggestions()
            return
        }
        if suggestion.asTyped {
            // "Keep it as I typed it": remember the word so it is never corrected again.
            english.keep(word)
            defaults.set(Array(english.kept), forKey: "keptWords")
        } else {
            for _ in 0..<word.count { proxy.deleteBackward() }
            proxy.insertText(suggestion.text)
        }
        proxy.insertText(" ")
        lastCorrection = nil
        leaveAlone = ""
        updateShiftForContext()
        refreshSuggestions()
    }

    private func typeSpace() {
        if !pinyin.isEmpty {
            if candidatesFor != pinyin { refreshCandidates() }
            if let first = candidates.first {
                choose(first)
            } else {
                commitPinyinRaw()
            }
            return
        }
        autocorrectWord()
        let corrected = lastCorrection
        let before = proxy.documentContextBeforeInput ?? ""
        // Double space types a full stop, as on the Apple keyboard.
        if !chinese, before.hasSuffix(" "), let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
            proxy.deleteBackward()
            proxy.insertText(". ")
        } else {
            proxy.insertText(" ")
        }
        lastCorrection = corrected
        if page != .letters {
            page = .letters
            rebuildKeys()
        }
        updateShiftForContext()
        scheduleSuggestions()
    }

    @objc private func deleteDown() {
        rowsStack.typePending()
        feedback()
        deleteOnce()
        deleteTimer?.invalidate()
        deleteTicks = 0
        deleteTimer = Timer.scheduledTimer(timeInterval: 0.09, target: self, selector: #selector(deleteTick), userInfo: nil, repeats: true)
    }

    /// Holding delete: wait a moment, then keep deleting.
    @objc private func deleteTick() {
        deleteTicks += 1
        if deleteTicks > 28 {
            // Held for a while: go a word at a time.
            if deleteTicks % 3 == 0 { deleteWord() }
        } else if deleteTicks > 4 {
            deleteOnce()
        }
    }

    private func deleteWord() {
        if !pinyin.isEmpty {
            pinyin = ""
            showComposition()
            refreshCandidates()
            return
        }
        let before = Array(proxy.documentContextBeforeInput ?? "")
        if before.isEmpty {
            proxy.deleteBackward()
            return
        }
        var count = 0
        var i = before.count - 1
        while i >= 0 && before[i].isWhitespace {
            count += 1
            i -= 1
        }
        while i >= 0 && !before[i].isWhitespace {
            count += 1
            i -= 1
        }
        for _ in 0..<max(count, 1) { proxy.deleteBackward() }
    }

    @objc private func deleteUp() {
        deleteTimer?.invalidate()
        deleteTimer = nil
        updateShiftForContext()
        scheduleSuggestions()
    }

    private func deleteOnce() {
        if !pinyin.isEmpty {
            pinyin.removeLast()
            showComposition()
            scheduleCandidates()
        } else if !undoCorrection() {
            proxy.deleteBackward()
        }
    }

    /// Capital letter at the start of a sentence, like the Apple keyboard.
    private func updateShiftForContext() {
        if capsLock || chinese || page != .letters { return }
        let type = proxy.autocapitalizationType ?? .sentences
        var want = false
        if type != .none {
            let before = proxy.documentContextBeforeInput ?? ""
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if before.isEmpty || before.hasSuffix("\n") {
                want = true
            } else if before.hasSuffix(" "), let last = trimmed.last, ".?!".contains(last) {
                want = true
            } else if type == .allCharacters {
                want = true
            }
        }
        if want != shifted {
            shifted = want
            refreshKeyLabels()
        }
    }

    // MARK: pinyin

    /// Word choices a moment after the last pinyin letter, so a burst of
    /// letters is looked up once, not once per letter.
    private func scheduleCandidates() {
        guard deferTypingHelp else {
            refreshCandidates()
            return
        }
        candidateWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshCandidates() }
        candidateWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: work)
    }

    private func addCandidateButtons(_ range: Range<Int>) {
        for i in range where candidates.indices.contains(i) {
            let b = UIButton(type: .system)
            b.setTitle(candidates[i].word, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 20)
            b.setTitleColor(.label, for: .normal)
            b.tag = i
            b.addTarget(self, action: #selector(candidateTapped(_:)), for: .touchUpInside)
            candidateStack.addArrangedSubview(b)
        }
    }

    private func refreshCandidates() {
        candidateWork?.cancel()
        moreCandidatesWork?.cancel()
        candidates = pinyin.isEmpty ? [] : (engine?.candidates(for: pinyin) ?? [])
        candidatesFor = pinyin
        for v in candidateStack.arrangedSubviews {
            candidateStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let composing = !pinyin.isEmpty
        // While dictating, the status line matters more than word suggestions.
        let suggesting = !composing && !suggestions.isEmpty && !dictationActive
        let showing = composing || suggesting
        candidateScroll.isHidden = !showing
        statusLabel.isHidden = showing
        styleButton.isHidden = showing
        undoButton.isHidden = showing || Date() > undoUntil
        if showing {
            meter.isHidden = true
            cancelButton.isHidden = true
            lastButton.isHidden = true
        }
        if composing {
            // The first screenful now; the rest once the typing pauses.
            let first = deferTypingHelp ? min(candidates.count, 10) : candidates.count
            addCandidateButtons(0..<first)
            if first < candidates.count {
                let letters = pinyin
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.candidatesFor == letters, self.pinyin == letters else { return }
                    self.addCandidateButtons(first..<self.candidates.count)
                }
                moreCandidatesWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
        } else if suggesting {
            for (i, s) in suggestions.enumerated() {
                let b = UIButton(type: .system)
                b.setTitle(s.asTyped ? "\u{201C}\(s.text)\u{201D}" : s.text, for: .normal)
                b.titleLabel?.font = .systemFont(ofSize: 17, weight: s.correction ? .semibold : .regular)
                b.setTitleColor(.label, for: .normal)
                b.tag = i
                b.accessibilityHint = s.asTyped ? "Keeps the word as you typed it" : (s.correction ? "Auto-correction" : nil)
                b.addTarget(self, action: #selector(candidateTapped(_:)), for: .touchUpInside)
                candidateStack.addArrangedSubview(b)
            }
        }
        candidateScroll.setContentOffset(.zero, animated: false)
        updateEnterTitle()
    }

    @objc private func candidateTapped(_ sender: UIButton) {
        rowsStack.typePending()
        feedback()
        if !pinyin.isEmpty && candidatesFor != pinyin {
            // The bar was a moment behind the letters: show the right choices, and let the user tap again.
            refreshCandidates()
            return
        }
        if pinyin.isEmpty {
            guard suggestions.indices.contains(sender.tag) else { return }
            choose(suggestions[sender.tag])
            return
        }
        guard candidates.indices.contains(sender.tag) else { return }
        choose(candidates[sender.tag])
    }

    /// Shows the pinyin letters inside the text itself, marked as unfinished,
    /// the way the Apple keyboard does. The word bar is then free for the
    /// choices, starting from its left edge.
    private func showComposition() {
        if pinyin.isEmpty {
            if !markedShown.isEmpty {
                proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
                proxy.unmarkText()
            }
            markedShown = ""
            markedConfirmed = false
            return
        }
        proxy.setMarkedText(pinyin, selectedRange: NSRange(location: pinyin.utf16.count, length: 0))
        markedShown = pinyin
        markedConfirmed = (proxy.documentContextBeforeInput ?? "").hasSuffix(pinyin)
    }

    /// The app can end a composition by itself: the cursor was moved, or the
    /// field was cleared. The letters are then ordinary text (or gone), so
    /// stop offering words for them.
    private func dropCompositionIfTheAppEndedIt() {
        guard !pinyin.isEmpty, markedConfirmed else { return }
        if (proxy.documentContextBeforeInput ?? "").hasSuffix(markedShown) { return }
        pinyin = ""
        markedShown = ""
        markedConfirmed = false
        refreshCandidates()
    }

    private func choose(_ c: PinyinEngine.Candidate) {
        // Typing the word replaces the marked letters.
        proxy.insertText(c.word)
        markedShown = ""
        // Remember single words the user picks; a whole-sentence guess teaches nothing.
        if c.word.count <= 4, let engine = engine {
            engine.learn(String(pinyin.prefix(c.consumed)), c.word)
            defaults.set(engine.learned, forKey: "pinyinLearned")
        }
        pinyin = String(pinyin.dropFirst(min(c.consumed, pinyin.count)))
        showComposition()
        refreshCandidates()
    }

    /// Types the letters as they are (for English words while in Chinese mode).
    private func commitPinyinRaw() {
        if pinyin.isEmpty { return }
        // Replaces the marked letters with the same letters as ordinary text.
        proxy.insertText(pinyin)
        pinyin = ""
        markedShown = ""
        markedConfirmed = false
        refreshCandidates()
    }

    // MARK: dictation

    private var styleTitle: String {
        switch style {
        case "casual": return "Chat"
        case "work": return "Work"
        default: return "As said"
        }
    }

    @objc private func cycleStyle() {
        let order = ["casual", "work", "neutral"]
        let i = order.firstIndex(of: style) ?? 2
        style = order[(i + 1) % order.count]
        styleChosen = true
        defaults.set(style, forKey: "style")
        refreshStatus()
    }

    /// Hold to talk: the recording starts as the finger lands, so a held key
    /// can be let go to stop. A quick tap leaves it listening until the next tap.
    @objc private func micDown() {
        rowsStack.typePending()
        startedByPress = false
        micDownAt = Date()
        let config = Bridge.readConfig()
        guard config.holdToTalk, config.ready, config.hasKey, !(local?.isBusy ?? false) else { return }
        let state = Bridge.readState()
        guard !(state.isAlive && state.micReady), let local = prepareLocalMic(config: config) else { return }
        commitPinyinRaw()
        noteUntil = Date.distantPast
        if !styleChosen { style = config.defaultStyle }
        waitingForApp = false
        askedHere = true
        beginLocal(local)
        startedByPress = true
        signalFeedback()
        refreshStatus()
    }

    /// The finger slid off the mic key, or iOS took the touch away. That is not
    /// a tap, so a recording this touch started is not left running.
    @objc private func micSlidOff() {
        guard startedByPress else { return }
        if Date().timeIntervalSince(micDownAt) >= KeyboardViewController.holdSeconds || startedWithCarry {
            // A hold ends as usual; a carried-on dictation is never thrown away by a stray touch.
            micLetGo()
            return
        }
        startedByPress = false
        if let local = local, local.phase == .starting || local.phase == .listening {
            local.cancel()
            flash("Cancelled")
        }
        refreshStatus()
    }

    /// The finger left the mic key. After a hold, that ends the recording.
    @objc private func micLetGo() {
        guard startedByPress else { return }
        startedByPress = false
        guard Date().timeIntervalSince(micDownAt) >= KeyboardViewController.holdSeconds, let local = local else { return }
        switch local.phase {
        case .listening:
            local.stop()
            signalFeedback()
        case .starting:
            local.cancel()
            flash("The microphone was still starting. Try again.")
        case .idle, .writing:
            break
        }
        refreshStatus()
    }

    @objc private func micTapped() {
        if startedByPress {
            micLetGo()
            return
        }
        commitPinyinRaw()
        noteUntil = Date.distantPast
        askedHere = true
        let config = Bridge.readConfig()
        if Bridge.container == nil || (!config.ready && !fullAccess) {
            flash("To dictate: Settings > SayLah > Keyboards > Allow Full Access.", seconds: 6)
            return
        }
        if !config.ready {
            flash("Open SayLah and finish the setup first.", seconds: 5)
            openApp(path: "open")
            return
        }
        if !config.hasKey {
            flash("Add your Gemini key in the SayLah app first.", seconds: 5)
            openApp(path: "open")
            return
        }
        if !styleChosen { style = config.defaultStyle }
        if let local = local, local.isBusy {
            if local.phase == .writing {
                flash("Still writing… hold on.")
            } else {
                local.stop()
                signalFeedback()
            }
            refreshStatus()
            return
        }
        let state = Bridge.readState()
        if !(state.isAlive && state.micReady), let local = prepareLocalMic(config: config) {
            // Record right here, without leaving the app the user is typing in.
            waitingForApp = false
            beginLocal(local)
            signalFeedback()
            refreshStatus()
            return
        }
        if state.isAlive && state.micReady {
            switch state.phase {
            case .listening:
                Signal.post(Bridge.signal(Bridge.stopSignal))
            case .transcribing:
                flash("Still writing… hold on.")
            case .idle, .error:
                Signal.post(Bridge.signal("start.\(style)"))
                waitingForApp = true
                waitingSince = Date()
            }
        } else {
            // The app is not running with a live microphone: iOS only lets
            // it start one while it is on screen, so open it.
            waitingForApp = true
            waitingSince = Date()
            if !openApp(path: "dictate?style=\(style)") {
                waitingForApp = false
                flash("Open the SayLah app, tap Start dictating, then come back.", seconds: 6)
            }
        }
        poll()
    }

    /// The recorder that works inside the keyboard, or nil when the app has to
    /// record instead: the setting is off, Full Access is off, or it failed.
    private func prepareLocalMic(config: Bridge.Config) -> LocalDictation? {
        guard localMicAllowed, config.localMic, config.ready, config.hasKey, fullAccess, !localMicBroken,
              Bridge.container != nil, let root = view else { return nil }
        // Whisper is to hear every dictation, and it cannot run in this keyboard. With live text
        // on, the words are there already (the sound went to Gemini's streaming model as it was
        // spoken), so the keyboard stays put and has those words tidied; the recording itself is
        // still not sent. Only with live text off is there nothing to go on: then the app, where
        // Whisper can run, records instead.
        let liveWords = Kit.read()?.settings.liveText ?? false
        if config.soundStaysHere && !OnDevice.usableInKeyboard && !liveWords && !(local?.isBusy ?? false) { return nil }
        if let local = local { return local }
        let source = audioSourceOverride ?? WebAudioCapture()
        let made = LocalDictation(source: source)
        made.client = geminiOverride
        // Live text connects to Google for real only in the real keyboard, never in a test with stand-ins.
        var makeSocket = liveSocketOverride
        if makeSocket == nil, geminiOverride == nil, audioSourceOverride == nil {
            makeSocket = { WebLiveSocket() }
        }
        made.makeLiveSocket = makeSocket
        // Also shows or hides the panel: live text can stop working mid-recording.
        made.onLive = { [weak self] in self?.refreshStatus() }
        made.onEarlyText = { [weak self] text in
            KeyboardViewController.forgetUnsent()
            self?.typeDictation(text, early: true)
        }
        made.onBetterText = { [weak self] early, better, quiet in self?.replaceEarly(early, with: better, quiet: quiet) }
        made.onSettledText = { [weak self] early, settled in self?.settleEarly(early, with: settled) ?? false }
        made.onNote = { [weak self] message in self?.flash(message, seconds: 6) }
        made.onChange = { [weak self] in self?.refreshStatus() }
        made.onAudioAtRisk = { audio in KeyboardViewController.keepOnDisk(audio) }
        made.onUnsent = { [weak self] audio, style in
            KeyboardViewController.keepUnsent(audio)
            self?.defaults.set(style, forKey: "unsentStyle")
        }
        made.onLevel = { [weak self, weak made] in self?.meter.level = made?.level ?? 0 }
        made.onText = { [weak self] text in
            KeyboardViewController.heldWorkEnded()
            self?.dictationFinished(text)
        }
        made.onProblem = { [weak self] message, micUnavailable in
            KeyboardViewController.heldWorkEnded()
            if KeyboardViewController.held != nil {
                // The keyboard closed on this dictation: say so when it is back.
                KeyboardViewController.held?.problem = message
                self?.settleHeld()
                return
            }
            guard let self = self else { return }
            if micUnavailable {
                self.localMicBroken = true
                self.flash(message + " Tap the mic again to record in the SayLah app.", seconds: 7)
            } else {
                self.flash(message, seconds: message.count > 70 ? 8 : 5)
            }
        }
        source.attach(to: root)
        local = made
        return made
    }

    /// Starts listening inside the keyboard.
    private func beginLocal(_ local: LocalDictation) {
        // An older dictation the keyboard closed on stays under Last; this one comes first now.
        KeyboardViewController.forgetHeld()
        heldWaiting = false
        noteDictationPlace()
        // A tap on the mic carries on a recording that is waiting, wherever the keyboard now is:
        // the tap says this is the place.
        let waiting = KeyboardViewController.paused
        pausedWaiting = false
        startedWithCarry = waiting != nil
        if waiting != nil {
            // Its copy on disk stays until the microphone is running and the recording is safely written up.
            KeyboardViewController.paused = nil
        } else {
            KeyboardViewController.forgetPaused()
        }
        local.start(style: style, carrying: waiting?.carried)
    }

    private func noteDictationPlace() {
        dictationBefore = proxy.documentContextBeforeInput ?? ""
        dictationDocument = proxy.documentIdentifier
    }

    // MARK: a dictation the keyboard closed on

    /// The keyboard is going out of sight with a dictation unfinished. It is
    /// written up all the same and typed when the keyboard is back.
    private func holdDictation() {
        KeyboardViewController.forgetHeld()
        KeyboardViewController.held = HeldDictation(before: dictationBefore, document: dictationDocument)
        // iOS may pause a keyboard that is out of sight; ask for the time to finish.
        let done = DispatchSemaphore(value: 0)
        KeyboardViewController.heldWork = done
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Writing up a dictation") { expired in
            if !expired { _ = done.wait(timeout: .now() + 28) }
        }
    }

    /// The keyboard is going out of sight while it listens. The microphone
    /// stops, and the recording waits to be carried on.
    private func pauseDictation(_ carried: LocalDictation.Carried) {
        KeyboardViewController.forgetHeld()
        KeyboardViewController.paused = PausedDictation(carried: carried, before: dictationBefore, document: dictationDocument)
        try? carried.pcm.write(to: KeyboardViewController.pausedFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func forgetPaused() {
        paused = nil
        try? FileManager.default.removeItem(at: pausedFile)
    }

    /// Keeps a copy of a recording that is being written up, so that it is not
    /// lost if iOS ends the keyboard first; nil removes the copy.
    static func keepOnDisk(_ audio: Data?) {
        if let audio = audio {
            try? audio.write(to: pausedFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else if paused == nil {
            try? FileManager.default.removeItem(at: pausedFile)
        }
    }

    /// Is the keyboard back in the text field a dictation was made in?
    private func place(before: String, document: UUID?) -> Place {
        if let document = document, document == proxy.documentIdentifier { return .same }
        if (proxy.documentContextBeforeInput ?? "") != before { return .different }
        // Two empty text fields look exactly alike. Without the app's word for
        // it, this may be another chat: nothing is typed or recorded here unasked.
        return before.isEmpty ? .unsure : .same
    }

    /// The keyboard is back after closing on a recording: carry on listening,
    /// or write up what there is.
    private func settlePaused() {
        guard showing, Date().timeIntervalSince(shownAt) >= KeyboardViewController.settleSeconds else { return }
        if let paused = KeyboardViewController.paused {
            guard let local = prepareLocalMic(config: config) else {
                // Recording inside the keyboard has been switched off since: nothing can be done with it here.
                KeyboardViewController.forgetPaused()
                return
            }
            guard local.phase == .idle else { return }
            lookedForPausedFile = true
            let age = Date().timeIntervalSince(paused.at)
            // With the app's own microphone ready, the mic button belongs to the app: do not start a second recorder.
            let state = Bridge.readState()
            let appHasMic = state.isAlive && state.micReady
            let here = place(before: paused.before, document: paused.document)
            if age <= KeyboardViewController.resumeSeconds, !appHasMic, here == .same {
                // The copy on disk stays until the microphone is running and the recording is written up.
                KeyboardViewController.paused = nil
                pausedWaiting = false
                startedWithCarry = true
                KeyboardViewController.forgetHeld()
                heldWaiting = false
                noteUntil = Date.distantPast
                waitingForApp = false
                commitPinyinRaw()
                noteDictationPlace()
                local.start(style: paused.carried.style, carrying: paused.carried)
                signalFeedback()
                refreshStatus()
            } else if age <= KeyboardViewController.resumeSeconds, !appHasMic, here == .unsure {
                // It may be the same empty message box, or another chat's. The microphone
                // does not come on by itself; one tap on the mic carries on.
                if !pausedWaiting {
                    pausedWaiting = true
                    refreshStatus()
                }
            } else {
                KeyboardViewController.forgetPaused()
                pausedWaiting = false
                writeUpPaused(paused.carried, closedAt: paused.at, before: paused.before, document: paused.document, placeKnown: true, with: local)
            }
            return
        }
        pausedWaiting = false
        // iOS ended the keyboard while a recording waited or was being written up: its sound is still on disk.
        guard !lookedForPausedFile else { return }
        lookedForPausedFile = true
        // Not while this keyboard, or one before it in this process, is still writing something up: that is its copy.
        guard LocalDictation.writeUpsUnderWay == 0, !(local?.isBusy ?? false) else { return }
        let url = KeyboardViewController.pausedFile
        guard let made = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return }
        let pcm = (try? Data(contentsOf: url)) ?? Data()
        KeyboardViewController.forgetPaused()
        let carried = LocalDictation.Carried(pcm: pcm, style: style)
        guard Date().timeIntervalSince(made) < KeyboardViewController.pausedFileSeconds, carried.seconds >= 0.4,
              let local = prepareLocalMic(config: config), local.phase == .idle else { return }
        writeUpPaused(carried, closedAt: made, before: "", document: nil, placeKnown: false, with: local)
    }

    /// Too late, or somewhere else, to carry on: the recording is written up as it stands.
    private func writeUpPaused(_ carried: LocalDictation.Carried, closedAt: Date, before: String, document: UUID?, placeKnown: Bool, with local: LocalDictation) {
        KeyboardViewController.forgetHeld()
        KeyboardViewController.held = HeldDictation(at: Date(), closedAt: closedAt, before: before, document: document, placeKnown: placeKnown)
        local.writeUp(carried, typedLater: true)
        heldWaiting = true
        refreshStatus()
    }

    private static func heldWorkEnded() {
        heldWork?.signal()
        heldWork = nil
    }

    static func forgetHeld() {
        held = nil
        heldWorkEnded()
    }

    /// A dictation made inside the keyboard is ready to type.
    private func dictationFinished(_ text: String) {
        if KeyboardViewController.held != nil {
            // The keyboard closed on it: it is typed by `settleHeld`, now or when the keyboard is back.
            settleHeld()
        } else {
            // Something was said and typed since: an older recording that could not be sent is let go.
            KeyboardViewController.forgetUnsent()
            typeDictation(text)
        }
    }

    /// Types the dictation the keyboard closed on, once it is written up and
    /// the keyboard is showing again.
    private func settleHeld() {
        guard showing, let held = KeyboardViewController.held else {
            if KeyboardViewController.held == nil { heldWaiting = false }
            return
        }
        let age = Date().timeIntervalSince(held.closedAt)
        if let problem = held.problem {
            KeyboardViewController.forgetHeld()
            heldWaiting = false
            flash("What you said before the keyboard closed could not be written up. " + problem, seconds: 7, first: true)
            return
        }
        guard let last = Bridge.readLast(), last.at >= held.at.timeIntervalSince1970 else {
            // Still being written up. A write-up never takes this long, so stop waiting.
            if Date().timeIntervalSince(held.at) > 120 && local?.phase != .writing {
                KeyboardViewController.forgetHeld()
                heldWaiting = false
            } else if !heldWaiting {
                heldWaiting = true
                refreshStatus()
            }
            return
        }
        guard Date().timeIntervalSince(shownAt) >= KeyboardViewController.settleSeconds else {
            heldWaiting = true
            return
        }
        KeyboardViewController.forgetHeld()
        heldWaiting = false
        lastDictation = last
        let samePlace = held.placeKnown && place(before: held.before, document: held.document) == .same
        if age <= KeyboardViewController.heldTypeSeconds && samePlace {
            typeDictation(last.text)
            flash("Typed what you said before the keyboard closed.", seconds: 4)
        } else {
            // Somewhere else, or long after: never type into a place the words were not meant for.
            flash("What you said before the keyboard closed is under Last.", seconds: 7, first: true)
        }
    }

    /// A firmer tap than a key press, when listening starts or stops.
    private func signalFeedback() {
        if config.sounds && fullAccess { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    }

    /// Stops listening and throws the recording away: nothing is sent or typed.
    @objc private func cancelDictation() {
        if let local = local, local.phase == .starting || local.phase == .listening {
            local.cancel()
            flash("Cancelled")
        } else if let local = local, local.phase == .writing {
            // Gemini is slow or out of reach. Stop waiting; the keyboard is free again.
            local.stopWaiting()
            KeyboardViewController.forgetHeld()
            heldWaiting = false
            flash("Stopped waiting. If it is written up after all, it will be under Last.", seconds: 6)
        } else if heldWaiting {
            KeyboardViewController.forgetHeld()
            heldWaiting = false
            flash("Stopped waiting. If it is written up after all, it will be under Last.", seconds: 6)
        } else if Bridge.readState().isAlive {
            Signal.post(Bridge.signal(Bridge.cancelSignal))
            waitingForApp = false
        }
        signalFeedback()
        poll()
    }

    /// Types the most recent dictation again.
    @objc private func typeLastAgain() {
        // A recording that could not be sent comes first: the button reads Retry while there is one.
        if retryUnsent() { return }
        guard let last = Bridge.readLast() else { return }
        if let swap = waitingSwap {
            waitingSwap = nil
            // Asked for by a tap, soon after, with nothing typed in between: the live text gives way to the tidied text.
            if Date().timeIntervalSince(swap.at) < 90, lastKeyAt <= earlyAt, (proxy.documentContextBeforeInput ?? "").isEmpty {
                for _ in 0..<swap.early.count { proxy.deleteBackward() }
                proxy.insertText(swap.better)
                lastInserted = swap.better
                lastInsertCount = swap.better.count
                undoUntil = Date().addingTimeInterval(8)
                Bridge.noteOutcome("The tidied text was swapped in by a tap on Last.")
                refreshStatus()
                return
            }
        }
        typeDictation(last.text)
        let shown = defaults.integer(forKey: "lastHintShown")
        if shown < 3 && !last.exact.isEmpty && last.exact.trimmingCharacters(in: .whitespaces) != last.text.trimmingCharacters(in: .whitespaces) {
            defaults.set(shown + 1, forKey: "lastHintShown")
            flash("Typed again. Hold Last for your exact words.", seconds: 4)
        }
    }

    /// Touch and hold: types the exact words of the most recent dictation.
    @objc private func typeLastExact(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, let last = Bridge.readLast() else { return }
        let words = last.exact.isEmpty ? last.text : last.exact
        typeDictation(config.trailingSpace && !words.hasSuffix(" ") && !words.hasSuffix("\n") ? words + " " : words)
    }

    /// Types a finished dictation and offers Undo for a few seconds.
    /// `early` marks live text that the tidied version may replace in a moment.
    private func typeDictation(_ text: String, early: Bool = false) {
        lastDictation = Bridge.readLast()
        commitPinyinRaw()
        // The dictation before this one is finished with: learn from how it was left.
        if watch != nil {
            watchDirty = true
            lookAtWatch()
            endWatch()
        }
        let before = proxy.documentContextBeforeInput ?? ""
        pendingEarly = early ? text : nil
        proxy.insertText(text)
        // Live text typed early is swapped for the tidied text; that is the one to follow.
        // A quick tidy typed early is proper text too, and may well be the one that stays.
        if !early || local?.earlyIsTidy == true { beginWatch(typed: text, before: before) }
        if early { earlyAt = Date() }
        waitingSwap = nil
        lastInserted = text
        lastInsertCount = text.count
        undoUntil = Date().addingTimeInterval(8)
        waitingForApp = false
        lastCorrection = nil
        updateShiftForContext()
        refreshSuggestions()
        refreshStatus()
    }

    /// Swaps live text that was typed a moment ago for its tidied version,
    /// but only if it is still exactly what sits before the cursor. If the
    /// person has typed, deleted, sent or moved on, their text is left alone
    /// (the tidied version is still under Last).
    /// The words typed the moment the speaker stopped ended in Google's guess; a fraction of a
    /// second later it has settled them (a full stop, a corrected last word). They are put right
    /// where they stand, if nothing has been touched; the tidied text still follows.
    private func settleEarly(_ early: String, with settled: String) -> Bool {
        let before = proxy.documentContextBeforeInput ?? ""
        guard pendingEarly == early, lastKeyAt <= earlyAt, before.hasSuffix(early) else { return false }
        for _ in 0..<early.count { proxy.deleteBackward() }
        proxy.insertText(settled)
        pendingEarly = settled
        lastInserted = settled
        lastInsertCount = settled.count
        updateShiftForContext()
        refreshSuggestions()
        return true
    }

    /// `quiet`: the text typed early was a quick tidy, proper text already. The better text
    /// takes its place only when nothing at all has been touched, and without a word otherwise.
    private func replaceEarly(_ early: String, with better: String, quiet: Bool = false) {
        if quiet {
            lastDictation = Bridge.readLast()
            let before = proxy.documentContextBeforeInput ?? ""
            let untouched = pendingEarly == early && lastKeyAt <= earlyAt
                && KeyboardViewController.lengthOfEarlyText(early, in: before) != nil
            // Text that changes long after it was typed is being read by then: it is left as it is.
            let late = Date().timeIntervalSince(earlyAt) > KeyboardViewController.swapWithinSeconds
            guard untouched, !late else {
                if pendingEarly == early { pendingEarly = nil }
                Bridge.noteOutcome(untouched ? "The quick tidy stays: the better text came more than \(Int(KeyboardViewController.swapWithinSeconds)) s after it. It is under Last."
                                             : "The quick tidy stays: the text had been sent, moved or edited by then. The better text is under Last.")
                refreshStatus()
                return
            }
        }
        replaceEarlyNow(early, with: better, quiet: quiet)
    }

    /// How many characters before the cursor are the live text that was typed
    /// early, or nil when it is no longer there to be replaced.
    static func lengthOfEarlyText(_ early: String, in before: String) -> Int? {
        if early.isEmpty || before.isEmpty { return nil }
        if before.hasSuffix(early) { return early.count }
        // The end must still be ours, exactly.
        let tail = min(24, early.count, before.count)
        guard tail >= min(early.count, 12), before.suffix(tail) == early.suffix(tail) else { return nil }
        // Some apps only show the last part of a long text: then all that is shown is ours.
        if before.count < early.count { return early.hasSuffix(before) ? early.count : nil }
        // All of it is shown, but the app changed something inside it (its own quote
        // marks, say): find where it starts, so that exactly it is replaced.
        let head = String(early.prefix(min(16, early.count)))
        guard let start = before.range(of: head, options: .backwards) else { return nil }
        let length = before.distance(from: start.lowerBound, to: before.endIndex)
        return abs(length - early.count) <= max(4, early.count / 20) ? length : nil
    }

    private func replaceEarlyNow(_ early: String, with better: String, quiet: Bool = false) {
        lastDictation = Bridge.readLast()
        guard pendingEarly == early else {
            Bridge.noteOutcome("Live text was typed. The tidied text was NOT put in: something else had been typed since.")
            refreshStatus()
            return
        }
        pendingEarly = nil
        let before = proxy.documentContextBeforeInput ?? ""
        if before.isEmpty && proxy.hasText && lastKeyAt <= earlyAt {
            // The app shows the keyboard nothing of its text field, so the keyboard cannot
            // check that the live text is still there. It does not guess: a tap on Last swaps it in.
            waitingSwap = (early, better, Date())
            Bridge.noteOutcome("Live text was typed. The tidied text was NOT put in: the app showed no text before the cursor.")
            flash("Tap Last to swap in the tidied text.", seconds: 8, first: true)
            return
        }
        let found = KeyboardViewController.lengthOfEarlyText(early, in: before)
        // With only the end of the text to go by, an edit further up cannot be seen:
        // if a key was pressed since the live text went in, it is left as it is.
        let onlyTheEnd = before.count < early.count
        let keyPressed = lastKeyAt > earlyAt
        guard let length = found, !(onlyTheEnd && keyPressed) else {
            // Never leave the untidied text there without a word: say where the tidied text is.
            Bridge.noteOutcome("Live text was typed. The tidied text was NOT put in: "
                + (found != nil ? "a key had been pressed." : before.isEmpty ? "the text field was empty." : "the text before the cursor no longer matched."))
            flash(found != nil ? "Kept your edit. The tidied text is under Last."
                               : "The text changed, so the tidied text was not put in. It is under Last.", seconds: 6, first: true)
            return
        }
        Bridge.noteOutcome(quiet ? "The quick tidy was swapped for the better text." : "Live text was typed, then swapped for the tidied text.")
        for _ in 0..<length { proxy.deleteBackward() }
        proxy.insertText(better)
        beginWatch(typed: better, before: before.hasSuffix(early) ? String(before.dropLast(early.count)) : "")
        lastInserted = better
        lastInsertCount = better.count
        undoUntil = Date().addingTimeInterval(8)
        lastCorrection = nil
        updateShiftForContext()
        refreshSuggestions()
        refreshStatus()
    }

    /// Stands in for opening the app, in tests that must not really start it.
    var openAppOverride: ((String) -> Bool)?

    /// Opens the SayLah app. Keyboards have no official way to open another
    /// app, so this walks up to the host application object, the approach
    /// other dictation keyboards use.
    @discardableResult
    private func openApp(path: String) -> Bool {
        if let override = openAppOverride { return override(path) }
        guard let url = URL(string: "\(Bridge.urlScheme)://\(path)") else { return false }
        var responder: UIResponder? = self
        while let r = responder {
            if let app = r as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = r.next
        }
        return false
    }

    private func startPolling() {
        if pollTimer != nil { return }
        pollTimer = Timer.scheduledTimer(timeInterval: 0.35, target: self, selector: #selector(pollTick), userInfo: nil, repeats: true)
        if changedObserver == nil {
            changedObserver = DarwinObserver(name: Bridge.signal(Bridge.changedSignal)) { [weak self] in
                self?.loadConfig()
                self?.poll()
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        changedObserver = nil
    }

    @objc private func pollTick() {
        poll()
    }

    /// A dictation the app has finished is typed here only when the keyboard
    /// can tell it was meant for here: the mic was tapped on this keyboard, the
    /// app was heard listening while this keyboard showed, or the keyboard is
    /// back in the text field it was in before.
    private func appDictationBelongsHere() -> Bool {
        if askedHere || heardListeningHere { return true }
        guard let before = placeBefore else { return false }
        return place(before: before.before, document: before.document) == .same
    }

    /// Looks for finished text from the app and types it, once.
    func poll() {
        pollCount += 1
        if typingUnsaved && Date().timeIntervalSince(lastKeyAt) > 1.5 { saveTypingTimes() }
        if pollCount % 8 == 0 { loadConfig() }
        if let result = Bridge.readResult(), result.isFresh, result.id != defaults.string(forKey: "lastResultID") {
            if askedHere || heardListeningHere {
                // Asked for on this keyboard, or made while it was showing: it belongs here.
                defaults.set(result.id, forKey: "lastResultID")
                typeDictation(result.text)
            } else if Date().timeIntervalSince(shownAt) >= KeyboardViewController.settleSeconds {
                defaults.set(result.id, forKey: "lastResultID")
                if appDictationBelongsHere() {
                    typeDictation(result.text)
                } else {
                    // Made in the app, or asked for somewhere else: it is not typed into whatever
                    // text field happens to open next. One tap on Last types it here.
                    lastDictation = Bridge.readLast()
                    flash("Your dictation is ready. Tap Last to type it here.", seconds: 8, first: true)
                }
            }
        }
        // Where the keyboard is, for telling later whether it came back to the same place.
        if showing, pollCount % 3 == 0, Date().timeIntervalSince(shownAt) > 1 {
            KeyboardViewController.placeNow = (proxy.documentContextBeforeInput ?? "", proxy.documentIdentifier)
        }
        if watch != nil { lookAtWatch() }
        if KeyboardViewController.paused != nil || !lookedForPausedFile { settlePaused() }
        if KeyboardViewController.held != nil || heldWaiting { settleHeld() }
        refreshStatus()
    }

    @objc private func undoInsert() {
        guard lastInsertCount > 0 else { return }
        // Undo takes out the dictation, and only the dictation: if something was typed after
        // it or the cursor has moved, counting back from the cursor would delete the wrong text.
        let before = proxy.documentContextBeforeInput ?? ""
        let stillThere = before.hasSuffix(lastInserted)
            || (!before.isEmpty && lastInserted.hasSuffix(before) && before.count >= min(lastInserted.count, 12))
        guard stillThere else {
            lastInsertCount = 0
            undoUntil = Date.distantPast
            flash("The text has changed since, so Undo left it alone.", seconds: 4)
            return
        }
        for _ in 0..<lastInsertCount { proxy.deleteBackward() }
        lastInsertCount = 0
        pendingEarly = nil
        undoUntil = Date.distantPast
        // The dictation is gone: there is nothing to learn from it.
        watch = nil
        refreshStatus()
    }

    // MARK: learning from corrections

    /// Follows a dictation that was just typed. When the user then corrects a
    /// word of it in the text field, to one that sounds like it, the word was
    /// misheard: SayLah remembers the right one for next time.
    private func beginWatch(typed: String, before: String) {
        watch = nil
        watchDirty = false
        guard config.learnFixes, fullAccess, Bridge.container != nil else { return }
        watch = EditWatch(typed: typed, before: before)
        watchSince = Date()
        watchLookedAt = Date()
    }

    /// Looks at the text field again if it has changed (a few times a second at most, never per key).
    private func lookAtWatch() {
        guard watch != nil else { return }
        if Date().timeIntervalSince(watchSince) > KeyboardViewController.watchSeconds {
            endWatch()
            return
        }
        // Not every app says when it changes its text field (clearing it after Send, say): look now and then regardless.
        guard watchDirty || Date().timeIntervalSince(watchLookedAt) > 2 else { return }
        watchDirty = false
        watchLookedAt = Date()
        let shown = (proxy.documentContextBeforeInput ?? "") + (proxy.selectedText ?? "") + (proxy.documentContextAfterInput ?? "")
        if shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Sent, or cleared: what was last seen is how the user left it.
            endWatch()
        } else {
            watch?.see(shown)
        }
    }

    /// Stops following the dictation and remembers the words that were corrected in it.
    private func endWatch() {
        guard let watched = watch else { return }
        watch = nil
        watchDirty = false
        guard watched.changed else { return }
        var learned: [EditWatch.Fix] = []
        for fix in watched.fixes() {
            switch EditWatch.verdict(fix, isCommon: { (EnglishHelper.everyday[$0] ?? Int.max) <= 5000 }) {
            case .learn:
                if remember(fix) { learned.append(fix) }
            case .ifRepeated:
                // Two everyday words: remembered only once the same correction has been made twice.
                if correctedBefore(fix), remember(fix) { learned.append(fix) }
            case .no:
                break
            }
        }
        guard let first = learned.first else { return }
        flash(learned.count == 1 ? "Learned “\(first.meant)” for “\(first.heard)”."
                                 : "Learned “\(first.meant)” and \(learned.count - 1) more.", seconds: 5, first: true)
    }

    /// Saves a correction for the dictations to come. False when it is already known.
    private func remember(_ fix: EditWatch.Fix) -> Bool {
        // A Singlish word keeps its usual spelling, even when it was typed at the start of a sentence.
        var meant = fix.meant
        if let term = Singlish.terms.first(where: { $0.spelling.lowercased() == meant.lowercased() }) { meant = term.spelling }
        let made = Correction(heard: fix.heard, meant: meant)
        if Kit.read()?.corrections.contains(where: { Kit.same($0, made) }) == true { return false }
        guard Kit.learn(made) else { return false }
        // The keyboard's own typing help knows the word from now on, too.
        if !config.words.contains(meant) {
            config.words.append(meant)
            english.setWords(config.words)
        }
        return true
    }

    /// Counts a correction between two everyday words; true from the second time it is made.
    private func correctedBefore(_ fix: EditWatch.Fix) -> Bool {
        var seen = defaults.dictionary(forKey: "correctionsSeen") as? [String: Int] ?? [:]
        if seen.count > 200 { seen = [:] }
        let key = fix.heard.lowercased() + "\u{2192}" + fix.meant.lowercased()
        let times = (seen[key] ?? 0) + 1
        seen[key] = times
        defaults.set(seen, forKey: "correctionsSeen")
        return times >= 2
    }

    /// `first` puts the note in place of the word suggestions for as long as it shows.
    private func flash(_ text: String, seconds: Double = 3, first: Bool = false) {
        shownNote = text
        noteUntil = Date().addingTimeInterval(seconds)
        noteFirstUntil = first ? noteUntil : Date.distantPast
        refreshStatus()
    }

    private func refreshStatus() {
        let state = Bridge.readState()
        let alive = state.isAlive
        if waitingForApp && Date().timeIntervalSince(waitingSince) > 20 { waitingForApp = false }
        if waitingForApp && alive && state.phase != .idle { waitingForApp = false }

        var text = ""
        var listening = false
        var busy = false
        let here = local?.phase ?? .idle
        var listeningSince: Date?
        var loudness: Float = 0
        if here == .listening {
            listening = true
            listeningSince = local?.startedAt
            loudness = local?.level ?? 0
        } else if here == .writing || heldWaiting {
            text = "Writing…"
            busy = true
        } else if here == .starting {
            text = "Starting…"
            busy = true
        } else if alive && state.phase == .listening {
            listening = true
            if showing { heardListeningHere = true }
            if state.since > 0 { listeningSince = Date(timeIntervalSince1970: state.since) }
            loudness = state.level
        } else if alive && state.phase == .transcribing {
            text = "Writing…"
            busy = true
        } else if Date() < noteUntil {
            text = shownNote
        } else if pausedWaiting && KeyboardViewController.paused != nil {
            text = "Paused. Tap the mic to carry on."
        } else if local?.tidying == true {
            text = local?.earlyIsTidy == true ? "Typed. Checking the recording…" : "Typed. Tidying…"
        } else if alive && state.phase == .error && !state.message.isEmpty {
            text = state.message
        } else if waitingForApp {
            text = "Starting…"
            busy = true
        } else if Date() < undoUntil {
            text = "Typed"
        } else if alive && state.micReady {
            text = "Mic ready"
        } else {
            text = "Tap the mic to dictate"
        }
        if listening {
            // A running timer, so it is plain that SayLah is still hearing you.
            let seconds = max(0, Int(Date().timeIntervalSince(listeningSince ?? Date())))
            text = String(format: "Listening %d:%02d", seconds / 60, seconds % 60)
        }
        statusLabel.text = text
        meter.level = listening ? loudness : 0
        styleButton.setTitle(styleTitle, for: .normal)
        micButton.backgroundColor = listening ? .systemRed : (busy ? .systemGray : .systemBlue)
        micButton.setImage(UIImage(systemName: listening ? "stop.fill" : "mic.fill"), for: .normal)
        micButton.accessibilityLabel = listening ? "Stop dictation" : "Dictate"
        let active = listening || busy
        // The status line comes before word suggestions while dictating, and for a note that must be seen.
        let now = Date()
        let statusFirst = active || (now < noteFirstUntil && now < noteUntil)
        if statusFirst != dictationActive {
            dictationActive = statusFirst
            refreshCandidates()
        }
        if pinyin.isEmpty && (suggestions.isEmpty || dictationActive) {
            undoButton.isHidden = Date() > undoUntil
        }
        // What sits beside the mic: the meter and Cancel while listening,
        // otherwise Undo for a few seconds, otherwise Last.
        let barFree = candidateScroll.isHidden
        // The style cannot change mid-recording, and the timer needs the room.
        styleButton.isHidden = !barFree || listening || here == .starting
        meter.isHidden = !(listening && barFree)
        // While it writes, Cancel stops the wait: Gemini can take a long time when it is busy or out of reach.
        cancelButton.isHidden = !((listening || busy) && barFree)
        let unsent = KeyboardViewController.hasUnsent
        let lastTitle = unsent ? "Retry" : "Last"
        if lastButton.title(for: .normal) != lastTitle {
            lastButton.setTitle(lastTitle, for: .normal)
            lastButton.accessibilityLabel = unsent ? "Send the kept recording to Gemini again" : "Type the last dictation again"
        }
        lastButton.isHidden = !(barFree && !active && undoButton.isHidden && (lastDictation != nil || unsent) && fullAccess)
        // Live text takes the place of the keys while the keyboard is listening.
        let showLive = (here == .listening || here == .writing) && (local?.liveActive ?? false)
        if livePanel.isHidden == showLive {
            livePanel.isHidden = !showLive
            if showLive { rowsStack.forgetPresses() }
            rowsStack.alpha = showLive ? 0 : 1
            rowsStack.isUserInteractionEnabled = !showLive
        }
        if showLive { updateLive() }
    }
}

/// A small sound-level meter for the top of the keyboard: five bars that
/// light up as the microphone hears more.
final class LevelMeter: UIView {
    var level: Float = 0 {
        didSet { if Int(level * 5 + 0.99) != Int(oldValue * 5 + 0.99) { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: 27, height: 20)
    }

    /// How many of the five bars are lit.
    var litBars: Int {
        min(5, max(0, Int(level * 5 + 0.99)))
    }

    override func draw(_ rect: CGRect) {
        let heights: [CGFloat] = [6, 10, 14, 17, 20]
        let midY = bounds.midY
        for (i, h) in heights.enumerated() {
            let bar = CGRect(x: CGFloat(i) * 6, y: midY - h / 2, width: 3, height: h)
            (i < litBars ? UIColor.systemRed : UIColor.tertiaryLabel).setFill()
            UIBezierPath(roundedRect: bar, cornerRadius: 1.5).fill()
        }
    }
}

/// Empty space inside a key row, sized like a fraction of a key.
final class GapView: UIView {
    private let weight: CGFloat

    init(weight: CGFloat) {
        self.weight = weight
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: weight * 30, height: 42)
    }
}
