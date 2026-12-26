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
    /// This press was already typed, because another key was touched before the finger lifted.
    var typedEarly = false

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
    /// counts as on the key when the finger lifts.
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

/// The rows of keys. On the Apple keyboard there are no dead spots: a tap in
/// the gap between two keys, or at the very edge of the screen, types the
/// nearest key. Without this, such taps would land on nothing and the letter
/// would be lost.
final class KeyArea: UIStackView {
    /// How far beyond the rows a touch still belongs to the keys: out to the
    /// screen's edges at the sides and bottom, but not up into the bar above.
    private static let reach = UIEdgeInsets(top: -2, left: -10, bottom: -10, right: -10)

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: KeyArea.reach).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
        return nearestKey(to: point)
    }

    func nearestKey(to point: CGPoint) -> KeyButton? {
        var best: KeyButton?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for case let row as UIStackView in arrangedSubviews {
            for case let key as KeyButton in row.arrangedSubviews where !key.isHidden {
                let frame = key.convert(key.bounds, to: self)
                let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
                let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
                let distance = dx * dx + dy * dy
                if distance < bestDistance {
                    bestDistance = distance
                    best = key
                }
            }
        }
        return best
    }
}
