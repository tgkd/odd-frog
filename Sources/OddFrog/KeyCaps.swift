import AppKit

/// A shortcut drawn as one filled cap per key.
@MainActor
final class KeyCaps: NSStackView {
    init(_ keys: [String]) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 3
        setHuggingPriority(.required, for: .horizontal)
        for key in keys { addArrangedSubview(KeyCap(key)) }
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
private final class KeyCap: NSView {
    init(_ key: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        let font = ContentFont.current.font(.subheadline)
        let label = NSTextField(labelWithString: key)
        label.font = font
        label.textColor = .labelColor
        label.alignment = .center
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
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

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.secondarySystemFill.cgColor
    }
}
