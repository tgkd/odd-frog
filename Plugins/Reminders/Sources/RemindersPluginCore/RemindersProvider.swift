import Foundation
import OddFrogPluginAPI
import OddFrogHostServicesAPI

public enum RemindersProvider {
    public static func respond(to request: PluginQuery, snapshot: RemindersSnapshot) -> [PluginItem] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: request.timeZoneIdentifier) ?? .gmt
        let day = calendar.startOfDay(for: request.now)
        let words = request.query.split(whereSeparator: { $0.isWhitespace })
        let word = words.first?.lowercased() ?? ""
        let explicitDays = dayCount(word)
        let adding = ["add", "new"].contains(word)
        let hasRange = words.isEmpty || explicitDays != nil || ["today", "tomorrow", "week", "all"].contains(word)
        let filter = (hasRange ? words.dropFirst() : words[...]).joined(separator: " ")
        let days = explicitDays ?? (word == "week" ? 7 : 1)
        let unbounded = words.isEmpty || word == "all" || !hasRange
        let start = calendar.date(byAdding: .day, value: 1, to: day)!
        let end = calendar.date(byAdding: .day, value: word == "tomorrow" ? 2 : days, to: day)!
        switch snapshot.access {
        case .notDetermined, .writeOnly:
            return response(request, title: "Allow Reminders access", subtitle: "Press Return to let Odd Frog read your reminders.",
                            action: PluginAction(.service, "reminders.access@1", title: "Allow Access"))
        case .denied:
            return response(request, title: "Reminders access is off", subtitle: "Press Return to open Reminders privacy settings.",
                            action: PluginAction(.openURL, "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders"))
        case .restricted:
            return response(request, title: "Reminders access is restricted", subtitle: "Your Mac's restrictions prevent reading reminders.")
        case .fullAccess: break
        }
        if adding {
            let title = words.dropFirst().joined(separator: " ")
            guard !title.isEmpty else {
                return response(request, title: "Add a reminder", subtitle: "Type a title after \(request.keyword) add.")
            }
            return [addItem(title, list: snapshot.defaultListName, prefix: "")]
        }
        let matches = snapshot.reminders.filter { item in
            guard filter.isEmpty || [item.title, item.listName].contains(where: { $0.localizedStandardContains(filter) }) else {
                return false
            }
            if unbounded { return true }
            guard let due = item.due else { return false }
            if word == "tomorrow" { return due >= start && due < end }
            return due < end
        }.sorted(by: precedes)
        let openReminders = PluginAction(.openApplication, "com.apple.reminders")
        let items = matches.prefix(max(1, min(request.maxResults, 50))).map { item in
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let details = [dateLabel(item, calendar: calendar, now: request.now), item.listName,
                           (1...4).contains(item.priority) ? "High priority" : ""].filter { !$0.isEmpty }
            return PluginItem(id: item.id, title: title.isEmpty ? "Untitled reminder" : title,
                              subtitle: details.joined(separator: " · "), kind: "Reminder",
                              symbol: "checklist", primary: openReminders,
                              secondary: PluginAction(.service, "reminders.complete@1", payload: .object(["id": .string(item.id)]), title: "Mark as Done"),
                              actions: postpone(item, to: start, calendar: calendar).map { [$0] })
        }
        if items.isEmpty {
            if !hasRange, !filter.isEmpty {
                return [addItem(filter, list: snapshot.defaultListName, prefix: "No matches · ")]
            }
            let period = word == "tomorrow" ? "due tomorrow"
                : (unbounded ? "" : (days == 1 ? "due today" : "due in the next \(days) days"))
            let subject = filter.isEmpty ? "No reminders" : "No matching reminders"
            let title = period.isEmpty ? subject : "\(subject) \(period)"
            return response(request, title: title + (snapshot.truncated ? " (list truncated)" : ""),
                            subtitle: "Press Return to open Reminders.", action: openReminders)
        }
        return items
    }

    /// Keeps the time of day. A reminder already due that day has nothing to move.
    private static func postpone(_ item: ReminderItem, to day: Date, calendar: Calendar) -> PluginAction? {
        if let due = item.due, calendar.isDate(due, inSameDayAs: day) { return nil }
        let allDay = item.allDay || item.due == nil
        var target = day
        if !allDay, let due = item.due {
            let time = calendar.dateComponents([.hour, .minute], from: due)
            target = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? day
        }
        return PluginAction(.service, "reminders.reschedule@1",
                            payload: .object(["id": .string(item.id), "due": .number(target.timeIntervalSince1970), "allDay": .bool(allDay)]),
                            title: "Move to Tomorrow", shortcut: "alt+cmd+t", staysOpen: true)
    }

    private static func addItem(_ title: String, list: String?, prefix: String) -> PluginItem {
        let destination = list.map { "Press Return to add to \($0)" } ?? "Press Return to add a reminder"
        return PluginItem(id: "add", title: title, subtitle: prefix + destination, kind: "Reminder",
                          symbol: "plus.circle", primary: PluginAction(.service, "reminders.create@1", payload: .object(["title": .string(title)]), title: "Create"))
    }

    private static func precedes(_ lhs: ReminderItem, _ rhs: ReminderItem) -> Bool {
        switch (lhs.due, rhs.due) {
        case let (left?, right?) where left != right: return left < right
        case (nil, .some): return false
        case (.some, nil): return true
        default: break
        }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        return lhs.id < rhs.id
    }

    private static func dayCount(_ word: String) -> Int? {
        guard word.hasSuffix("d"), let value = Int(word.dropLast()), value > 0 else { return nil }
        return min(value, 30)
    }

    private static func response(_ request: PluginQuery, title: String, subtitle: String,
                                 action: PluginAction? = nil) -> [PluginItem] {
        [PluginItem(id: "status", title: title, subtitle: subtitle,
                                                          kind: "Reminder", symbol: "checklist", primary: action)]
    }

    private static func dateLabel(_ item: ReminderItem, calendar: Calendar, now: Date) -> String {
        guard let due = item.due else { return "No date" }
        let date = DateFormatter()
        date.timeZone = calendar.timeZone
        date.dateFormat = "EEE d MMM"
        let time = DateFormatter()
        time.timeZone = calendar.timeZone
        time.dateStyle = .none
        time.timeStyle = .short
        let stamp = item.allDay ? date.string(from: due) : "\(date.string(from: due)) \(time.string(from: due))"
        let limit = item.allDay ? calendar.startOfDay(for: now) : now
        return due < limit ? "Overdue · \(stamp)" : stamp
    }
}
