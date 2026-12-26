import UIKit

enum Key: Equatable {
    case char(String)
    case shift
    case backspace
    case numbers
    case symbols
    case letters
    case globe
    case language
    case space
    case enter
    case gap(CGFloat)

    /// Relative width; a letter key is 1.
    var weight: CGFloat {
        switch self {
        case .char: return 1
        case .shift, .backspace: return 1.4
        case .numbers, .symbols, .letters: return 1.4
        case .globe, .language: return 1.2
        case .space: return 4.4
        case .enter: return 2.2
        case .gap(let w): return w
        }
    }

    var isSpecial: Bool {
        switch self {
        case .char, .space, .gap: return false
        default: return true
        }
    }
}

enum KeyPage {
    case letters
    case numbers
    case symbols
}

enum KeyLayouts {
    private static func chars(_ s: String) -> [Key] {
        s.split(separator: " ").map { Key.char(String($0)) }
    }

    static func rows(page: KeyPage, chinese: Bool, showGlobe: Bool) -> [[Key]] {
        var bottom: [Key] = [page == .letters ? .numbers : .letters]
        if showGlobe { bottom.append(.globe) }
        bottom.append(.language)
        bottom.append(.space)
        bottom.append(.enter)
        let punct = chinese ? "。 ， ？ ！ 、" : ". , ? ! '"
        switch page {
        case .letters:
            return [
                chars("q w e r t y u i o p"),
                [.gap(0.5)] + chars("a s d f g h j k l") + [.gap(0.5)],
                [.shift, .gap(0.2)] + chars("z x c v b n m") + [.gap(0.2), .backspace],
                bottom
            ]
        case .numbers:
            return [
                chars("1 2 3 4 5 6 7 8 9 0"),
                chars(chinese ? "- / ： ； （ ） ¥ & @ “" : "- / : ; ( ) $ & @ \""),
                [.symbols, .gap(0.2)] + chars(punct) + [.gap(0.2), .backspace],
                bottom
            ]
        case .symbols:
            return [
                chars("[ ] { } # % ^ * + ="),
                chars(chinese ? "_ \\ | ~ 《 》 € £ ” •" : "_ \\ | ~ < > € £ ¥ •"),
                [.numbers, .gap(0.2)] + chars(punct) + [.gap(0.2), .backspace],
                bottom
            ]
        }
    }
}

/// A single key. Its width comes from `weight` through the row's
/// proportional layout.
final class KeyButton: UIButton {
    let key: Key

    init(key: Key) {
        self.key = key
        super.init(frame: .zero)
        layer.cornerRadius = 6
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 0
        layer.shadowOffset = CGSize(width: 0, height: 1)
        titleLabel?.font = .systemFont(ofSize: 22)
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.6
        setTitleColor(.label, for: .normal)
        tintColor = .label
        isAccessibilityElement = true
        accessibilityTraits = [.keyboardKey]
        applyBaseColor()
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: key.weight * 30, height: 42)
    }

    /// A touch that `KeyArea` gave to this key from the gap beside it still
    /// counts as on the key when the finger lifts. (For the keys that are
    /// buttons; `KeyArea` handles the letters itself.)
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -12, dy: -14).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Telling the system the shadow's shape saves it working the shape out on every redraw.
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    private static let normalColor = UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : UIColor.white
    }

    private static let specialColor = UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(white: 0.27, alpha: 1) : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1)
    }

    var baseColor: UIColor {
        key.isSpecial ? KeyButton.specialColor : KeyButton.normalColor
    }

    func applyBaseColor() {
        backgroundColor = baseColor
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? UIColor.systemGray2 : baseColor
        }
    }
}

/// Sits behind the whole keyboard so that every spot on it can be touched.
///
/// iOS does not pass a third-party keyboard the touches that land on its
/// see-through parts: they fall through to the app behind and are lost. The
/// key caps are solid, but the gaps between and around them are not, so
/// without this a fast typist's taps in the gaps simply vanish. A view with
/// contents of its own, even contents too faint to see, makes the whole area
/// count as keyboard.
final class TouchBacking: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        // Too faint to see over the system's keyboard background, in light or dark.
        backgroundColor = UIColor(white: 0.5, alpha: 0.02)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    /// Drawing, even drawing nothing, gives the view real contents. That is
    /// what iOS goes by when it decides whether a touch belongs to the keyboard.
    override func draw(_ rect: CGRect) {}
}

/// The rows of keys.
///
/// The letter keys are not ordinary buttons. A button drops its letter when
/// iOS cancels the touch or decides the finger lifted off the button, and it
/// cannot follow a finger that slides to the next key. So this view takes the
/// touches on letters itself, as purpose-built keyboards do:
///
/// - there are no dead spots: a touch in the gap between two keys, or at the
///   very edge of the screen, belongs to the nearest key;
/// - a key is typed when its finger lifts, or sooner if another key is
///   touched first, so fast two-thumb typing comes out in the order touched;
/// - a finger that slides clearly onto another key types that key;
/// - a quick tap that iOS takes away (it sometimes does at the screen edges)
///   is still typed.
///
/// The other keys (shift, delete, space, return and so on) stay buttons.
final class KeyArea: UIStackView {
    /// Something for the Keyboard speed screen to count.
    enum Note: Equatable {
        /// A finger landed on a letter: how long the touch took to arrive, and whether it was between keys.
        case landed(delay: Double?, betweenKeys: Bool)
        /// A finger slid from one letter to another.
        case slid
        /// iOS took a touch away; `typed` when the letter was typed all the same.
        case takenAway(typed: Bool)
        /// A letter was typed because the next key was touched before its finger lifted.
        case rolledOver
    }

    /// A finger is on this letter. `landed` is false when it slid there from another key.
    var onPress: ((KeyButton, Bool) -> Void)?
    /// This letter is to be typed now.
    var onType: ((KeyButton) -> Void)?
    /// No finger is on a letter any more.
    var onIdle: (() -> Void)?
    var onNote: ((Note) -> Void)?

    private struct Press {
        let id: AnyHashable
        var key: KeyButton
        let start: CGPoint
        let began: TimeInterval
    }

    /// Fingers now on letters, oldest first.
    private var presses: [Press] = []

    /// How far beyond the rows a touch still belongs to the keys: out to the
    /// screen's edges at the sides and bottom, but not up into the bar above.
    private static let reach = UIEdgeInsets(top: -4, left: -10, bottom: -10, right: -10)
    /// A finger must move this far off its key before the touch passes to the next key.
    private static let slideAfter: CGFloat = 8
    /// A touch iOS takes away is typed anyway if it was this short and moved this little.
    private static let tapSeconds: TimeInterval = 0.5
    private static let tapTravel: CGFloat = 14

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: KeyArea.reach).contains(point)
    }

    /// Letters come to this view; every other key gets its own touches.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
        // Keys made a moment ago (after a change of page) have no place until laid out.
        layoutIfNeeded()
        guard let key = nearestKey(to: point) else { return nil }
        if case .char = key.key { return self }
        return key
    }

    private func distance(from point: CGPoint, to key: KeyButton) -> CGFloat {
        let frame = key.convert(key.bounds, to: self)
        let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    func nearestKey(to point: CGPoint, lettersOnly: Bool = false) -> KeyButton? {
        var best: KeyButton?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for case let row as UIStackView in arrangedSubviews {
            for case let key as KeyButton in row.arrangedSubviews where !key.isHidden {
                if lettersOnly {
                    guard case .char = key.key else { continue }
                }
                let d = distance(from: point, to: key)
                if d < bestDistance {
                    bestDistance = d
                    best = key
                }
            }
        }
        return best
    }

    // MARK: what the fingers do (also driven directly by the tests)

    func began(_ id: AnyHashable, at point: CGPoint, time: TimeInterval, delay: Double? = nil) {
        // Another key was still held: it is typed first.
        if !presses.isEmpty { onNote?(.rolledOver) }
        typePending()
        layoutIfNeeded()
        guard let key = nearestKey(to: point, lettersOnly: true) else { return }
        presses.append(Press(id: id, key: key, start: point, began: time))
        key.isHighlighted = true
        onNote?(.landed(delay: delay, betweenKeys: distance(from: point, to: key) > 0))
        onPress?(key, true)
    }

    func moved(_ id: AnyHashable, to point: CGPoint) {
        guard let i = presses.firstIndex(where: { $0.id == id }) else { return }
        let current = presses[i].key
        if distance(from: point, to: current) <= KeyArea.slideAfter { return }
        guard let key = nearestKey(to: point, lettersOnly: true), key !== current else { return }
        current.isHighlighted = false
        key.isHighlighted = true
        presses[i].key = key
        onNote?(.slid)
        onPress?(key, false)
    }

    func ended(_ id: AnyHashable, at point: CGPoint) {
        moved(id, to: point)
        // Not found: it was typed already, when the next key was touched.
        guard let i = presses.firstIndex(where: { $0.id == id }) else { return }
        let press = presses.remove(at: i)
        press.key.isHighlighted = false
        onType?(press.key)
        if presses.isEmpty { onIdle?() }
    }

    func cancelled(_ id: AnyHashable, at point: CGPoint, time: TimeInterval) {
        guard let i = presses.firstIndex(where: { $0.id == id }) else { return }
        let press = presses.remove(at: i)
        press.key.isHighlighted = false
        let travel = ((point.x - press.start.x) * (point.x - press.start.x) + (point.y - press.start.y) * (point.y - press.start.y)).squareRoot()
        let wasATap = time - press.began < KeyArea.tapSeconds && travel < KeyArea.tapTravel
        onNote?(.takenAway(typed: wasATap))
        if wasATap { onType?(press.key) }
        if presses.isEmpty { onIdle?() }
    }

    /// Types the letters still held. Called when any other key is touched.
    func typePending() {
        if presses.isEmpty { return }
        let waiting = presses
        presses.removeAll()
        for press in waiting {
            press.key.isHighlighted = false
            onType?(press.key)
        }
        onIdle?()
    }

    /// Forgets the fingers without typing, because the keys are being replaced or covered.
    func forgetPresses() {
        for press in presses { press.key.isHighlighted = false }
        presses.removeAll()
        onIdle?()
    }

    // MARK: touches from iOS

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = ProcessInfo.processInfo.systemUptime
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            began(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp,
                  delay: max(0, (now - touch.timestamp) * 1000))
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            moved(ObjectIdentifier(touch), to: touch.location(in: self))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            ended(ObjectIdentifier(touch), at: touch.location(in: self))
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            cancelled(ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
        }
    }
}
