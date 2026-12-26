import AppKit
import OddFrogCore

/// Every shortcut that works now, shown next to the launcher while ⌘ is held.
/// A child window rather than an `NSPopover`: the launcher closes when it stops being key, and this never takes key.
@MainActor
final class ShortcutListPanel: NSPanel {
    private static let gap: CGFloat = 8
    private static let cornerRadius: CGFloat = 14

    private let stack = NSStackView()
    private let clip = NSView()
    private(set) var groups: [[LauncherHint]] = []

    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let glass = NSGlassEffectView()
        glass.cornerRadius = Self.cornerRadius
        glass.contentView = stack
        glass.translatesAutoresizingMaskIntoConstraints = false
        clip.wantsLayer = true
        clip.layer?.cornerRadius = Self.cornerRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        clip.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            glass.topAnchor.constraint(equalTo: clip.topAnchor),
            glass.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
        ])
        contentView = clip
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ groups: [[LauncherHint]], attachedTo parent: NSWindow) {
        if groups != self.groups || stack.arrangedSubviews.isEmpty {
            self.groups = groups
            rebuild()
        }
        clip.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        setFrame(NSRect(origin: origin(for: size, below: parent), size: size), display: true)
        if self.parent == nil { parent.addChildWindow(self, ordered: .above) }
    }

    func hide() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    /// Font changes reach the list the next time it opens.
    func invalidate() { groups = [] }

    /// Below the launcher, so the list covers no results; over its lower right corner when the screen ends there.
    private func origin(for size: NSSize, below parent: NSWindow) -> NSPoint {
        let frame = parent.frame
        let below = NSPoint(x: frame.minX, y: frame.minY - Self.gap - size.height)
        guard let visible = parent.screen?.visibleFrame, below.y < visible.minY else { return below }
        return NSPoint(x: frame.maxX - size.width - Self.gap, y: max(visible.minY, frame.minY) + Self.gap)
    }

    private func rebuild() {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        for (index, group) in groups.enumerated() {
            if index > 0 {
                let separator = NSBox()
                separator.boxType = .separator
                stack.addArrangedSubview(separator)
            }
            for hint in group { stack.addArrangedSubview(row(hint)) }
        }
    }

    private func row(_ hint: LauncherHint) -> NSView {
        let label = NSTextField(labelWithString: hint.title)
        label.font = ContentFont.current.font(.body)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let keys = KeyCaps(hint.keys)
        let row = NSView()
        for view in [label, keys] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            keys.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 24),
            keys.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            keys.topAnchor.constraint(equalTo: row.topAnchor),
            keys.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }
}
