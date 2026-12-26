import AppKit
import OddFrogCore

/// The bottom edge of the launcher: ways out and to more shortcuts on the left, what ↩ and ⌘↩ do on the right.
@MainActor
final class HintBar: NSView {
    private struct Content: Equatable {
        var actions: [LauncherHint]
        var exit: LauncherHint
    }

    private let stack = NSStackView()
    private var content: Content?

    init() {
        super.init(frame: .zero)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 14
        // Hints that do not fit are dropped instead of widening the fixed-width panel.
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

    func show(actions: [LauncherHint], exit: LauncherHint) {
        let updated = Content(actions: actions, exit: exit)
        guard updated != content else { return }
        content = updated
        rebuild()
    }

    func applyContentFont() { rebuild() }

    private func rebuild() {
        for view in stack.views { stack.removeView(view) }
        guard let content else { return }
        add(hint(content.exit, keysFirst: true), in: .leading, priority: 700)
        add(hint(LauncherHint(["⌘"], "Hold for more"), keysFirst: true), in: .leading, priority: 800)
        guard let primary = content.actions.first else { return }
        for secondary in content.actions.dropFirst() {
            let divider = NSBox()
            divider.boxType = .separator
            divider.heightAnchor.constraint(equalToConstant: 14).isActive = true
            divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
            let group = NSStackView(views: [hint(secondary, keysFirst: false), divider])
            group.spacing = stack.spacing
            add(group, in: .trailing, priority: 850)
        }
        add(hint(primary, keysFirst: false, emphasized: true), in: .trailing, priority: 900)
    }

    private func add(_ view: NSView, in gravity: NSStackView.Gravity, priority: Float) {
        stack.addView(view, in: gravity)
        stack.setVisibilityPriority(.init(priority), for: view)
    }

    private func hint(_ hint: LauncherHint, keysFirst: Bool, emphasized: Bool = false) -> NSView {
        let label = NSTextField(labelWithString: hint.title)
        label.font = ContentFont.current.font(.subheadline)
        label.textColor = emphasized ? .labelColor : .secondaryLabelColor
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let keys = KeyCaps(hint.keys)
        let view = NSStackView(views: keysFirst ? [keys, label] : [label, keys])
        view.spacing = 6
        return view
    }
}
