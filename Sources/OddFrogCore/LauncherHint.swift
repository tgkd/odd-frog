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
        commands.append(RowCommand(hint: LauncherHint(["⇥"], "Fill Search Field"), effect: .complete))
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

/// What the shortcut list shows: entries ↑ and ↓ can reach, then hints that only explain other keys.
public struct ShortcutList: Sendable, Hashable {
    public let commands: [[RowCommand]]
    public let hints: [LauncherHint]

    /// `choosing` means ↑ and ↓ already move through the commands, without ⌘.
    public init(for item: LauncherItem?, opensPlugin: Bool, insidePlugin: Bool, rowCount: Int, choosing: Bool) {
        let close = choosing ? LauncherHint(["esc"], "Close This List") : LauncherHint.exit(insidePlugin: insidePlugin)
        let app = [RowCommand(hint: LauncherHint(["⌘", ","], "Odd Frog Settings"), effect: .settings),
                   RowCommand(hint: close, effect: .close)]
        commands = [RowCommand.all(for: item, opensPlugin: opensPlugin), app].filter { !$0.isEmpty }
        var hints = choosing
            ? [LauncherHint(["↑", "↓"], "Choose"), LauncherHint(["↩"], "Run Selected")]
            : [LauncherHint(["⌘", "↑", "↓"], "Choose"), LauncherHint(["⌘", "K"], "Keep This List Open")]
        if rowCount > 1 { hints.append(LauncherHint(["⌘", "1–\(min(rowCount, 9))"], "Run Row by Number")) }
        self.hints = hints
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
