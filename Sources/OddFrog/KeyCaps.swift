import AppKit

/// A shortcut drawn as one filled cap per key, or as bare dimmed keys when it only explains something.
@MainActor
final class KeyCaps: NSStackView {
    /// On the accent-colored background of a selected row.
    var isSelected = false {
        didSet { for case let cap as KeyCap in arrangedSubviews { cap.isSelected = isSelected } }
    }

    init(_ keys: [String], isPlain: Bool = false) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = isPlain ? 0 : 3
        setHuggingPriority(.required, for: .horizontal)
        for key in keys { addArrangedSubview(KeyCap(key, isPlain: isPlain)) }
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
private final class KeyCap: NSView {
    private let label: NSTextField
    private let isPlain: Bool
    /// The font draws ↩ as an emoji that ignores the text color, so it is a symbol instead.
    private let symbol = NSImageView()
    var isSelected = false {
        didSet {
            setColor(isSelected ? .alternateSelectedControlTextColor : .labelColor)
            needsDisplay = true
        }
    }

    init(_ key: String, isPlain: Bool) {
        self.isPlain = isPlain
        label = NSTextField(labelWithString: key == "↩" ? "" : key)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        let font = ContentFont.current.font(.subheadline)
        label.font = font
        setColor(isPlain ? .secondaryLabelColor : .labelColor)
        label.alignment = .center
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        if key == "↩" {
            symbol.image = NSImage(systemSymbolName: "return", accessibilityDescription: "Return")?
                .withSymbolConfiguration(.init(pointSize: font.pointSize * 0.85, weight: .medium))
            symbol.translatesAutoresizingMaskIntoConstraints = false
            addSubview(symbol)
            NSLayoutConstraint.activate([
                symbol.centerXAnchor.constraint(equalTo: centerXAnchor),
                symbol.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        let side = (font.pointSize * 1.65).rounded()
        let snug = widthAnchor.constraint(equalToConstant: side)
        snug.priority = .defaultLow
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: side),
            widthAnchor.constraint(greaterThanOrEqualToConstant: side),
            snug,
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 3),
            trailingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 3),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private func setColor(_ color: NSColor) {
        label.textColor = color
        symbol.contentTintColor = color
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard !isPlain else { return }
        layer?.backgroundColor = isSelected
            ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.2).cgColor
            : NSColor.secondarySystemFill.cgColor
    }
}
