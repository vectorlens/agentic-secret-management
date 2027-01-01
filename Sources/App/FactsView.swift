import AppKit
import Broker

/// One line of an approval window: what it is about on the left, the answer on the right.
struct Fact {
    enum Weight { case strong, normal, quiet, warning }
    let label: String
    let content: NSView

    init(_ label: String, _ text: String, _ weight: Weight = .normal) { self.init(label, Self.text(text, weight)) }

    static func text(_ text: String, _ weight: Weight) -> NSView {
        let field = NSTextField(wrappingLabelWithString: text)
        field.isSelectable = false
        field.preferredMaxLayoutWidth = FactsView.contentWidth
        field.font = .systemFont(ofSize: 13, weight: weight == .strong || weight == .warning ? .semibold : .regular)
        field.textColor = weight == .quiet ? .secondaryLabelColor : weight == .warning ? .systemRed : .labelColor
        return field
    }

    init(_ label: String, _ content: NSView) { (self.label, self.content) = (label, content) }
}

/// Something set apart from the facts, on a tinted background.
private final class Card: NSView {
    private let tint: NSColor

    init(_ content: NSView, tint: NSColor) {
        self.tint = tint
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: FactsView.fullWidth),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.margin),
            content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.margin),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        tint.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    static let margin: CGFloat = 12

    /// A symbol and words next to it.
    static func row(_ symbol: NSImageView, _ words: NSTextField) -> NSView {
        symbol.widthAnchor.constraint(equalToConstant: 20).isActive = true
        words.isSelectable = false
        words.lineBreakMode = .byWordWrapping
        words.maximumNumberOfLines = 0
        words.preferredMaxLayoutWidth = FactsView.fullWidth - 2 * margin - 20 - 8
        let row = NSStackView(views: [symbol, words])
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }
}

/// What the request is about: an item, a page.
struct Subject {
    /// Name of a system symbol.
    let symbol: String
    let title: String
    var place: String?
    /// On one line, for a long list.
    var isShort = false

    fileprivate var view: NSView {
        let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        image.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        image.contentTintColor = .secondaryLabelColor
        let words = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
        if let place {
            words.append(NSAttributedString(string: (isShort ? "  " : "\n") + place, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return Card.row(image, NSTextField(labelWithAttributedString: words))
    }
}

/// Says so when something is wrong with the request, or when nobody could look at it.
private func check(_ review: Review?, _ caller: Caller) -> NSView? {
    switch review {
    case nil, .fits: return nil
    case .unavailable:
        let why = Integration.checkers(of: [caller.agent]).map { t("%@ did not answer, so nobody checked this", $0) } ?? t("%@ has no model for this, so nobody checked it", caller.agent)
        let words = NSTextField(wrappingLabelWithString: why)
        words.isSelectable = false
        words.font = .systemFont(ofSize: 11)
        words.textColor = .secondaryLabelColor
        words.preferredMaxLayoutWidth = FactsView.fullWidth
        return words
    case .doubt(let why):
        let sign = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: t("Warning"))!)
        sign.symbolConfiguration = .init(pointSize: 16, weight: .semibold).applying(.init(paletteColors: [.black, .systemYellow]))
        let words = NSTextField(wrappingLabelWithString: why.isEmpty ? t("This may not fit the task") : why)
        words.font = .systemFont(ofSize: 13, weight: .semibold)
        return Card(Card.row(sign, words), tint: .systemYellow.withAlphaComponent(0.2))
    }
}

/// What it is about and then groups of facts with a line between them, sized to be an alert's accessory view.
final class FactsView: NSStackView {
    static let labelWidth: CGFloat = 84
    static let contentWidth: CGFloat = 312
    static let fullWidth = labelWidth + 10 + contentWidth

    convenience init(_ subjects: [Subject], _ review: Review?, _ caller: Caller, _ groups: [[Fact]]) {
        self.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        // In line with the alert's own text.
        edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        if let check = check(review, caller) { addArrangedSubview(check) }
        let list = NSStackView(views: subjects.map(\.view))
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        addArrangedSubview(Card(list, tint: .quaternarySystemFill))
        for (index, facts) in groups.filter({ !$0.isEmpty }).enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                line.widthAnchor.constraint(equalToConstant: Self.fullWidth).isActive = true
                addArrangedSubview(line)
            }
            addArrangedSubview(Self.grid(facts))
        }
        // An alert does not resize its accessory view by itself.
        layoutSubtreeIfNeeded()
        setFrameSize(fittingSize)
    }

    private static func grid(_ facts: [Fact]) -> NSGridView {
        let grid = NSGridView(views: facts.map { fact in
            let label = NSTextField(labelWithString: fact.label)
            label.font = .systemFont(ofSize: 13)
            label.textColor = .secondaryLabelColor
            return [label, fact.content]
        })
        grid.rowSpacing = 6
        grid.columnSpacing = 10
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).width = labelWidth
        grid.column(at: 1).width = contentWidth
        return grid
    }
}
