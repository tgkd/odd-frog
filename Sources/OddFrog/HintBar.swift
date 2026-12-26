import AppKit
import OddFrogCore

/// The shortcuts for the selected row, along the bottom edge of the launcher.
@MainActor
final class HintBar: NSView {
    private let stack = NSStackView()
    private var hints: [LauncherHint] = []

    init() {
        super.init(frame: .zero)
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 14
        // Hints that do not fit are dropped from the end instead of widening the fixed-width panel.
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        stack.setHuggingPriority(.defaultLow - 1, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 20),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ hints: [LauncherHint]) {
        guard hints != self.hints else { return }
        self.hints = hints
        rebuild()
    }

    func applyContentFont() { rebuild() }

    private func rebuild() {
        for view in stack.views { stack.removeView(view) }
        let font = ContentFont.current.font(.subheadline)
        for (index, hint) in hints.enumerated() {
            let text = NSMutableAttributedString(string: hint.keys, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            text.append(NSAttributedString(string: " " + hint.title, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            let label = NSTextField(labelWithAttributedString: text)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addView(label, in: .leading)
            stack.setVisibilityPriority(.init(Float(900 - index)), for: label)
        }
    }
}
