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

    static let settings = LauncherHint(["⌘", ","], "Odd Frog Settings")

    public static func exit(insidePlugin: Bool) -> LauncherHint {
        LauncherHint(["esc"], insidePlugin ? "Back" : "Close")
    }

    /// Every shortcut that works now, grouped the way the list shown while ⌘ is held separates them.
    public static func all(for item: LauncherItem?, opensPlugin: Bool, insidePlugin: Bool, rowCount: Int) -> [[LauncherHint]] {
        let row = RowCommand.all(for: item, opensPlugin: opensPlugin).map(\.hint)
        var list: [LauncherHint] = []
        if rowCount > 1 { list.append(LauncherHint(["⌘", "1–\(min(rowCount, 9))"], "Run Row by Number")) }
        if !row.isEmpty {
            list.append(LauncherHint(["⌘", "↑", "↓"], "Choose Action"))
            list.append(LauncherHint(["⌘", "K"], "Keep This List Open"))
        } else if rowCount > 1 {
            list += [LauncherHint(["⌘", "↑"], "First Row"), LauncherHint(["⌘", "↓"], "Last Row")]
        }
        let app = [settings, exit(insidePlugin: insidePlugin)]
        return [row, list, app].filter { !$0.isEmpty }
    }
}

/// An entry of the list that ↑ and ↓ move through.
public struct RowCommand: Sendable, Hashable {
    public enum Effect: Sendable, Hashable {
        case primary
        case action(PluginAction)
        case complete
        case customize
        case settings
        case close
    }
    public let hint: LauncherHint
    public let effect: Effect

    /// Everything ↑ and ↓ can reach, in groups. Empty when the row can do nothing, so there is nothing to choose.
    public static func menu(for item: LauncherItem?, opensPlugin: Bool) -> [[RowCommand]] {
        let row = all(for: item, opensPlugin: opensPlugin)
        guard !row.isEmpty else { return [] }
        return [row, [RowCommand(hint: LauncherHint.settings, effect: .settings),
                      RowCommand(hint: LauncherHint(["esc"], "Close This List"), effect: .close)]]
    }

    /// What the selected row itself can do.
    public static func all(for item: LauncherItem?, opensPlugin: Bool) -> [RowCommand] {
        let hints = LauncherHint.rowActions(for: item, opensPlugin: opensPlugin)
        guard let first = hints.first else { return [] }
        var commands = [RowCommand(hint: first, effect: .primary)]
        if !opensPlugin, let row = item?.result.item {
            if hints.count > 1, let secondary = row.secondary {
                commands.append(RowCommand(hint: hints[1], effect: .action(secondary)))
            }
            for action in row.actions ?? [] {
                guard let shortcut = action.shortcut, let hotkey = try? Hotkey.rowShortcut(shortcut) else { continue }
                commands.append(RowCommand(hint: LauncherHint(hotkey.keyCaps, action.displayTitle), effect: .action(action)))
            }
        }
        commands.append(RowCommand(hint: LauncherHint(["⇥"], "Complete"), effect: .complete))
        if item?.result.catalog == true, !opensPlugin {
            commands.append(RowCommand(hint: LauncherHint(["⌘", "I"], "Alias and Hotkey"), effect: .customize))
        }
        return commands
    }

    /// The command `offset` steps from `current`, wrapping around. Without a current one, ↓ starts at the top and ↑ at the bottom.
    public static func step(_ offset: Int, from current: RowCommand?, in commands: [RowCommand]) -> RowCommand? {
        guard !commands.isEmpty else { return nil }
        guard let current, let index = commands.firstIndex(of: current) else {
            return offset < 0 ? commands.last : commands.first
        }
        return commands[((index + offset) % commands.count + commands.count) % commands.count]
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
