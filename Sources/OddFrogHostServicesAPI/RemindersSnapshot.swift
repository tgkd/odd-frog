import Foundation

public struct RemindersScope: Codable, Sendable, Equatable {
    public var limit: Int

    public init(limit: Int) {
        self.limit = limit
    }

    public func isValid() -> Bool {
        (1...2000).contains(limit)
    }
}

public struct ReminderItem: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var due: Date?
    public var allDay: Bool
    public var listName: String
    public var priority: Int
    public var url: String?

    public init(id: String, title: String, due: Date? = nil, allDay: Bool = false,
                listName: String = "", priority: Int = 0, url: String? = nil) {
        self.id = id
        self.title = title
        self.due = due
        self.allDay = allDay
        self.listName = listName
        self.priority = priority
        self.url = url
    }
}

public struct RemindersSnapshot: Codable, Sendable, Equatable {
    public enum Access: String, Codable, Sendable { case notDetermined, fullAccess, denied, restricted, writeOnly }
    public var access: Access
    public var reminders: [ReminderItem]
    public var truncated: Bool
    public var defaultListName: String?

    public init(access: Access, reminders: [ReminderItem] = [], truncated: Bool = false,
                defaultListName: String? = nil) {
        self.access = access
        self.reminders = reminders
        self.truncated = truncated
        self.defaultListName = defaultListName
    }
}

public struct ReminderReschedule: Codable, Sendable, Equatable {
    public var id: String
    public var due: Date
    public var allDay: Bool

    public init(id: String, due: Date, allDay: Bool) {
        self.id = id
        self.due = due
        self.allDay = allDay
    }
}

public struct ReminderDraft: Codable, Sendable, Equatable {
    public var title: String
    public var due: Date?
    public var allDay: Bool

    public init(title: String, due: Date? = nil, allDay: Bool = false) {
        self.title = title
        self.due = due
        self.allDay = allDay
    }

    enum CodingKeys: String, CodingKey { case title, due, allDay }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        due = try container.decodeIfPresent(Date.self, forKey: .due)
        allDay = try container.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
    }

    public var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func isValid() -> Bool {
        (1...500).contains(trimmedTitle.count)
    }
}
