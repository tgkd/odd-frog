import Foundation

public struct PluginAction: Codable, Sendable, Hashable {
    /// `paste` puts `value` on the clipboard and presses ⌘V in the app that was active before the
    /// launcher opened; `payload.png` names a PNG file to paste instead of text.
    public enum Kind: String, Codable, Sendable {
        case copy, paste, openURL, openPath, openApplication, quitApplication, reveal, execute, terminal, service, callback
    }
    public var kind: Kind
    public var value: String
    public var payload: JSONValue?
    public var argv: [String]?
    public var cwd: String?
    public var output: String?
    /// Callback the host sends to the owning plugin once it has started this action without an
    /// immediate error. Fire-and-forget: the plugin's reply is ignored.
    public var after: PluginAfter?
    /// Name shown next to the action's shortcut in the launcher. Without it the host names the action by its kind.
    public var title: String?
    /// Keys that run an entry of `PluginItem.actions`, such as `alt+cmd+c`. Unused on `primary` and `secondary`.
    public var shortcut: String?
    /// Keeps the launcher open, for an action that changes the list, such as deleting a row.
    public var staysOpen: Bool?
    public init(_ kind: Kind, _ value: String = "", payload: JSONValue? = nil,
                argv: [String]? = nil, cwd: String? = nil, output: String? = nil, after: PluginAfter? = nil,
                title: String? = nil, shortcut: String? = nil, staysOpen: Bool? = nil) {
        self.kind = kind; self.value = value; self.payload = payload
        self.argv = argv; self.cwd = cwd; self.output = output; self.after = after; self.title = title; self.shortcut = shortcut
        self.staysOpen = staysOpen
    }

    /// Whether running the action needs the argument typed after the row's name.
    public var usesArgument: Bool {
        if kind == .callback || kind == .service { return true }
        return ([value] + (argv ?? [])).contains { $0.contains("{argument}") || $0.contains("{query}") }
    }
}
/// Names the plugin `activate` action the host calls after a host-run action (open, reveal, paste, …).
public struct PluginAfter: Codable, Sendable, Hashable {
    public var callback: String
    public var payload: JSONValue?
    public init(_ callback: String, payload: JSONValue? = nil) {
        self.callback = callback; self.payload = payload
    }
}
public struct PluginArgument: Codable, Sendable, Hashable {
    public var placeholder: String
    public var optional: Bool
    public init(placeholder: String = "Argument", optional: Bool = false) {
        self.placeholder = placeholder; self.optional = optional
    }
}
public struct PluginItem: Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var kind: String?
    public var symbol: String?
    public var icon: String?
    public var aliases: [String]?
    public var argument: PluginArgument?
    public var completion: String?
    public var primary: PluginAction?
    public var secondary: PluginAction?
    /// Further actions, each with its own `shortcut`. The launcher lists them while ⌘ is held.
    public var actions: [PluginAction]?
    public var history: Bool?
    /// The row answers the typed query outright (a calculation, a conversion), so the host drops
    /// other plugins' `root_results` rows next to it.
    public var answer: Bool?
    public var multiline: Bool?
    public init(id: String, title: String, subtitle: String? = nil, kind: String? = nil,
                symbol: String? = nil, icon: String? = nil, aliases: [String]? = nil,
                argument: PluginArgument? = nil, completion: String? = nil,
                primary: PluginAction? = nil, secondary: PluginAction? = nil, history: Bool? = nil, answer: Bool? = nil,
                multiline: Bool? = nil, actions: [PluginAction]? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.kind = kind
        self.symbol = symbol; self.icon = icon; self.aliases = aliases; self.argument = argument
        self.completion = completion; self.primary = primary; self.secondary = secondary; self.history = history
        self.answer = answer; self.multiline = multiline; self.actions = actions
    }
}

public extension PluginItem {
    static let glyphIconPrefix = "glyph:"
    static let inlinePNGPrefix = "png:"

    /// `icon` value that makes the launcher draw `character` large in the icon slot.
    static func glyphIcon(_ character: String) -> String { glyphIconPrefix + character }

    /// The character when `icon` was made with `glyphIcon(_:)`.
    var glyph: String? {
        guard let icon, icon.hasPrefix(Self.glyphIconPrefix) else { return nil }
        return String(icon.dropFirst(Self.glyphIconPrefix.count))
    }
}
