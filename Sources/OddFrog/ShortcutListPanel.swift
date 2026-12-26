import AppKit
import OddFrogCore

/// Every shortcut that works now, shown next to the launcher while ⌘ is held or until a command is chosen.
/// A child window rather than an `NSPopover`: the launcher closes when it stops being key, and this never takes key.
@MainActor
final class ShortcutListPanel: NSPanel {
    private static let gap: CGFloat = 8
    private static let cornerRadius: CGFloat = 14

    private let stack = NSStackView()
    private let clip = NSView()
    private(set) var list: ShortcutList?
    private var rows: [ShortcutRow] = []
    /// The tallest size since the list opened. It keeps the top edge in place when the list gets shorter.
    private var reservedHeight: CGFloat = 0
    /// A row was clicked. Clicks land only while one is selected.
    var onPick: ((Int) -> Void)?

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
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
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

    func show(_ list: ShortcutList, selected: Int?, attachedTo parent: NSWindow) {
        if list != self.list {
            self.list = list
            rebuild(list)
        }
        ignoresMouseEvents = selected == nil
        for (index, row) in rows.enumerated() { row.isSelected = index == selected }
        clip.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        reservedHeight = max(reservedHeight, size.height)
        var origin = origin(for: NSSize(width: size.width, height: reservedHeight), below: parent)
        origin.y += reservedHeight - size.height
        setFrame(NSRect(origin: origin, size: size), display: true)
        if self.parent == nil { parent.addChildWindow(self, ordered: .above) }
    }

    func hide() {
        reservedHeight = 0
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    /// Font changes reach the list the next time it opens.
    func invalidate() { list = nil }

    /// Below the launcher, so the list covers no results; over its lower right corner when the screen ends there.
    private func origin(for size: NSSize, below parent: NSWindow) -> NSPoint {
        let frame = parent.frame
        let below = NSPoint(x: frame.minX, y: frame.minY - Self.gap - size.height)
        guard let visible = parent.screen?.visibleFrame, below.y < visible.minY else { return below }
        return NSPoint(x: frame.maxX - size.width - Self.gap, y: max(visible.minY, frame.minY) + Self.gap)
    }

    private func rebuild(_ list: ShortcutList) {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        rows = list.commands.joined().enumerated().map { index, command in
            let row = ShortcutRow(command.hint)
            row.onClick = { [weak self] in self?.onPick?(index) }
            return row
        }
        var start = 0
        for group in list.commands {
            add(Array(rows[start..<start + group.count]))
            start += group.count
        }
        add(list.hints.map { ShortcutRow($0, isHint: true) })
    }

    private func add(_ group: [ShortcutRow]) {
        if let last = stack.arrangedSubviews.last {
            let separator = NSBox()
            separator.boxType = .separator
            stack.setCustomSpacing(4, after: last)
            stack.addArrangedSubview(separator)
            stack.setCustomSpacing(4, after: separator)
        }
        for row in group { stack.addArrangedSubview(row) }
    }
}

@MainActor
private final class ShortcutRow: NSView {
    private let label: NSTextField
    private let keys: KeyCaps
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            label.textColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
            keys.isSelected = isSelected
            needsDisplay = true
        }
    }

    /// A hint only explains keys and cannot be selected, so it is smaller and dimmer, with bare keys.
    init(_ hint: LauncherHint, isHint: Bool = false) {
        label = NSTextField(labelWithString: hint.title)
        keys = KeyCaps(hint.keys, isPlain: isHint)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        label.font = ContentFont.current.font(isHint ? .subheadline : .body)
        if isHint { label.textColor = .secondaryLabelColor }
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [label, keys] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            keys.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 24),
            trailingAnchor.constraint(equalTo: keys.trailingAnchor, constant: 8),
            keys.topAnchor.constraint(equalTo: topAnchor, constant: isHint ? 1 : 3),
            bottomAnchor.constraint(equalTo: keys.bottomAnchor, constant: isHint ? 1 : 3),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.cgColor : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
