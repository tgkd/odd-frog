import Darwin
import Foundation

/// Short text a script shows next to the menu bar icon.
public struct StatusNote: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var detail: String?
    public var until: Date?
    public var pid: Int32?
    /// Tells the process from a later one that got the same `pid`.
    public var processStart: Date?

    public init(id: String, text: String, detail: String? = nil, until: Date? = nil, pid: Int32? = nil, processStart: Date? = nil) {
        self.id = id
        self.text = text
        self.detail = detail
        self.until = until
        self.pid = pid
        self.processStart = processStart
    }

    /// The `id` names the script: `awake` belongs to `awake.sh`.
    public func belongs(toScriptAt path: String) -> Bool {
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.lowercased() == id
    }
}

/// `odd-frog://status?id=…&text=…&detail=…&until=<Unix seconds>&pid=…`. Without `text` it clears the note with that `id`.
public enum StatusURL: Equatable, Sendable {
    case show(StatusNote)
    case clear(id: String)

    public static let maxLength = 100
    public static let maxDuration: TimeInterval = 366 * 86_400
    /// For a note with neither `until` nor `pid`, so that a crashed script cannot leave its text for good.
    public static let defaultDuration: TimeInterval = 3600

    public init?(_ url: URL, now: Date = Date()) {
        guard url.scheme?.lowercased() == NotifyURL.scheme, url.host?.lowercased() == "status",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            guard let raw = items.first(where: { $0.name == name })?.value else { return nil }
            return String(raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Self.maxLength))
        }
        guard let id = value("id"), id.wholeMatch(of: /[a-z0-9._-]{1,64}/) != nil else { return nil }
        guard let text = value("text"), !text.isEmpty else {
            self = .clear(id: id)
            return
        }
        var note = StatusNote(id: id, text: text, detail: value("detail").flatMap { $0.isEmpty ? nil : $0 })
        if let pid = value("pid") {
            guard let number = Int32(pid), number > 0 else { return nil }
            note.pid = number
        }
        if let until = value("until") {
            guard let seconds = Int(until) else { return nil }
            let date = Date(timeIntervalSince1970: TimeInterval(seconds))
            guard date.timeIntervalSince(now) <= Self.maxDuration else { return nil }
            guard date > now else {
                self = .clear(id: id)
                return
            }
            note.until = date
        }
        if note.until == nil, note.pid == nil {
            note.until = now.addingTimeInterval(Self.defaultDuration)
        }
        self = .show(note)
    }
}

/// Notes in order of appearance. An update keeps the place, so two busy scripts do not take turns in the menu bar.
public struct StatusBoard: Codable, Equatable, Sendable {
    public static let limit = 10

    public private(set) var notes: [StatusNote]

    public init(notes: [StatusNote] = []) {
        self.notes = notes
    }

    public mutating func show(_ note: StatusNote) {
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            notes[index] = note
        } else {
            notes.append(note)
            notes.removeFirst(max(0, notes.count - Self.limit))
        }
    }

    public mutating func remove(id: String) {
        notes.removeAll { $0.id == id }
    }

    public mutating func remove(pid: Int32) {
        notes.removeAll { $0.pid == pid }
    }

    public mutating func removeAll() {
        notes = []
    }

    public mutating func removeExpired(now: Date) {
        notes.removeAll { $0.until.map { $0 <= now } ?? false }
    }

    public mutating func removeEndedProcesses(start: (Int32) -> Date?) {
        notes.removeAll { note in
            note.pid.map { start($0) == nil || start($0) != note.processStart } ?? false
        }
    }

    /// The newest text cut to `width`, and how many more there are.
    public func title(width: Double, measure: (String) -> Double) -> String {
        guard let newest = notes.last else { return "" }
        var title = newest.text
        if measure(title) > width {
            var kept = title
            while !kept.isEmpty, measure(kept + "…") > width { kept.removeLast() }
            title = kept.trimmingCharacters(in: .whitespaces) + "…"
        }
        return notes.count > 1 ? "\(title) +\(notes.count - 1)" : title
    }
}

public struct StatusBoardStore: Sendable {
    public static var defaultURL: URL { StoragePaths.support.appendingPathComponent("status-notes.json") }

    private let url: URL

    public init(url: URL = Self.defaultURL) {
        self.url = url
    }

    public func load() -> StatusBoard {
        guard let data = try? Data(contentsOf: url) else { return StatusBoard() }
        return (try? JSONDecoder().decode(StatusBoard.self, from: data)) ?? StatusBoard()
    }

    /// Never creates the folder: a status URL can arrive before migration, which must find no v2 folder.
    public func save(_ board: StatusBoard) {
        guard !board.notes.isEmpty, let data = try? JSONEncoder().encode(board) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}

public enum ProcessStart {
    /// Nil when there is no such process.
    public static func of(_ pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}
