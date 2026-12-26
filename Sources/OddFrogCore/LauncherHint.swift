import OddFrogPluginAPI

/// A shortcut the launcher accepts right now and what it does.
public struct LauncherHint: Sendable, Hashable {
    /// One element per key cap, such as `["⌘", "↩"]`.
    public let keys: [String]
    public let title: String
    public init(_ keys: [String], _ title: String) { self.keys = keys; self.title = title }

    /// What ↩ and ⌘↩ do to the selected row, in that order.
    public static func rowActions(for item: LauncherItem?, opensPlugin: Bool) -> [LauncherHint] {
        if opensPlugin { return [LauncherHint(["↩"], "Open")] }
        guard let row = item?.result.item, let primary = row.primary else { return [] }
        var hints = [LauncherHint(["↩"], primary.displayTitle)]
        if let secondary = row.secondary, secondary != primary {
            hints.append(LauncherHint(["⌘", "↩"], secondary.displayTitle))
        }
        return hints
    }

    public static func exit(insidePlugin: Bool) -> LauncherHint {
        LauncherHint(["esc"], insidePlugin ? "Back" : "Close")
    }

    /// Every shortcut that works now, grouped the way the list shown while ⌘ is held separates them.
    public static func all(for item: LauncherItem?, opensPlugin: Bool, insidePlugin: Bool, rowCount: Int) -> [[LauncherHint]] {
        let actions = rowActions(for: item, opensPlugin: opensPlugin)
        var row = actions
        if !actions.isEmpty {
            if !opensPlugin {
                row += (item?.result.item.actions ?? []).compactMap { action in
                    guard let shortcut = action.shortcut, let hotkey = try? Hotkey.rowShortcut(shortcut) else { return nil }
                    return LauncherHint(hotkey.keyCaps, action.displayTitle)
                }
            }
            row.append(LauncherHint(["⇥"], "Complete"))
            if item?.result.catalog == true, !opensPlugin { row.append(LauncherHint(["⌘", "I"], "Alias and Hotkey")) }
        }
        var list: [LauncherHint] = []
        if rowCount > 1 {
            list = [LauncherHint(["⌘", "1–\(min(rowCount, 9))"], "Run Row by Number"),
                    LauncherHint(["⌘", "↑"], "First Row"),
                    LauncherHint(["⌘", "↓"], "Last Row")]
        }
        let app = [LauncherHint(["⌘", ","], "Odd Frog Settings"), exit(insidePlugin: insidePlugin)]
        return [row, list, app].filter { !$0.isEmpty }
    }
}

extension PluginItem {
    /// The entry of `actions` these keys run. A row without a primary action is inert, whatever else it declares.
    public func action(keyCode: UInt32, modifiers: UInt32) -> PluginAction? {
        guard primary != nil else { return nil }
        return actions?.first { action in
            guard let shortcut = action.shortcut, let hotkey = try? Hotkey.rowShortcut(shortcut) else { return false }
            return hotkey.keyCode == keyCode && hotkey.modifiers == modifiers
        }
    }
}

extension PluginAction {
    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return switch kind {
        case .copy: "Copy"
        case .paste: "Paste"
        case .openURL, .openPath, .openApplication: "Open"
        case .quitApplication: "Quit"
        case .reveal: "Reveal in Finder"
        case .terminal: "Run in Terminal"
        case .execute, .service, .callback: "Run"
        }
    }
}
