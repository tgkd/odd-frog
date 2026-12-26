import OddFrogPluginAPI

/// A shortcut the launcher accepts right now and what it does to the selected row.
public struct LauncherHint: Sendable, Hashable {
    public let keys: String
    public let title: String
    public init(_ keys: String, _ title: String) { self.keys = keys; self.title = title }

    /// Ordered by importance: a narrow launcher drops hints from the end.
    public static func hints(for item: LauncherItem?, opensPlugin: Bool, insidePlugin: Bool, rowCount: Int) -> [LauncherHint] {
        var hints: [LauncherHint] = []
        if opensPlugin {
            hints.append(LauncherHint("↩", "Open"))
        } else if let row = item?.result, let primary = row.item.primary {
            hints.append(LauncherHint("↩", primary.displayTitle))
            if let secondary = row.item.secondary, secondary != primary {
                hints.append(LauncherHint("⌘↩", secondary.displayTitle))
            }
        }
        hints.append(LauncherHint("esc", insidePlugin ? "Back" : "Close"))
        if opensPlugin || item?.result.item.primary != nil {
            if rowCount > 1 { hints.append(LauncherHint("⌘1–\(min(rowCount, 9))", "Run Row")) }
            hints.append(LauncherHint("⇥", "Complete"))
            if item?.result.catalog == true { hints.append(LauncherHint("⌘I", "Settings")) }
        }
        return hints
    }
}

extension PluginAction {
    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return switch kind {
        case .copy: "Copy"
        case .paste: "Paste"
        case .openURL, .openPath, .openApplication: "Open"
        case .reveal: "Reveal in Finder"
        case .terminal: "Run in Terminal"
        case .execute, .service, .callback: "Run"
        }
    }
}
