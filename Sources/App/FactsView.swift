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

    /// Says so when something is wrong with the request, or when nobody could look at it.
    static func check(_ review: Review?, _ caller: Caller) -> [Fact] {
        switch review {
        case nil, .fits: []
        case .unavailable: [Fact(t("Check"), Integration.checkers(of: [caller.agent]).map { t("%@ did not answer, so nobody checked this", $0) } ?? t("%@ has no model for this, so nobody checked it", caller.agent), .quiet)]
        case .doubt(let why): [Fact(t("Check"), warning(why.isEmpty ? t("This may not fit the task") : why))]
        }
    }

    private static func warning(_ why: String) -> NSView {
        let sign = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: t("Warning"))!)
        sign.symbolConfiguration = .init(pointSize: 18, weight: .semibold).applying(.init(paletteColors: [.black, .systemYellow]))
        sign.setContentHuggingPriority(.required, for: .horizontal)
        let words = NSTextField(wrappingLabelWithString: why)
        words.isSelectable = false
        words.font = .systemFont(ofSize: 13, weight: .semibold)
        words.preferredMaxLayoutWidth = FactsView.contentWidth - 32
        let row = NSStackView(views: [sign, words])
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }

    init(_ label: String, _ content: NSView) { (self.label, self.content) = (label, content) }
}

/// Groups of facts with a line between them, sized to be an alert's accessory view.
final class FactsView: NSStackView {
    static let labelWidth: CGFloat = 84
    static let contentWidth: CGFloat = 312

    convenience init(_ groups: [[Fact]]) {
        self.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        for (index, facts) in groups.filter({ !$0.isEmpty }).enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                line.widthAnchor.constraint(equalToConstant: Self.labelWidth + 10 + Self.contentWidth).isActive = true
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
