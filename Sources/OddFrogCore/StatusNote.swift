import Foundation

/// Short text next to the menu bar icon.
public struct StatusNote: Codable, Equatable, Sendable {
    public var text: String
    public var until: Date?

    public init(text: String, until: Date? = nil) {
        self.text = text
        self.until = until
    }
}

/// `odd-frog://status?text=…&until=<Unix seconds>`. Without `text` it clears the note.
public enum StatusURL: Equatable, Sendable {
    case show(StatusNote)
    case clear

    public static let maxLength = 40
    public static let maxDuration: TimeInterval = 366 * 86_400

    public init?(_ url: URL, now: Date = Date()) {
        guard url.scheme?.lowercased() == NotifyURL.scheme, url.host?.lowercased() == "status",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String {
            let words = items.first { $0.name == name }?.value?.split(whereSeparator: \.isWhitespace) ?? []
            return words.joined(separator: " ")
        }
        let text = value("text")
        guard !text.isEmpty else {
            self = .clear
            return
        }
        var note = StatusNote(text: String(text.prefix(Self.maxLength)))
        if items.contains(where: { $0.name == "until" }) {
            guard let seconds = Int(value("until")) else { return nil }
            let until = Date(timeIntervalSince1970: TimeInterval(seconds))
            guard until.timeIntervalSince(now) <= Self.maxDuration else { return nil }
            guard until > now else {
                self = .clear
                return
            }
            note.until = until
        }
        self = .show(note)
    }
}

/// Keeps a note with an end time across restarts. One without an end time could outlive its script for good.
public struct StatusNoteStore: Sendable {
    public static var defaultURL: URL { StoragePaths.support.appendingPathComponent("status-note.json") }

    private let url: URL

    public init(url: URL = Self.defaultURL) {
        self.url = url
    }

    public func load(now: Date = Date()) -> StatusNote? {
        guard let data = try? Data(contentsOf: url),
              let note = try? JSONDecoder().decode(StatusNote.self, from: data),
              let until = note.until, until > now else { return nil }
        return note
    }

    /// Never creates the folder: a status URL can arrive before migration, which must find no v2 folder.
    public func save(_ note: StatusNote?) {
        guard let note, note.until != nil, let data = try? JSONEncoder().encode(note) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}
