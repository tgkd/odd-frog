import Foundation
import OddFrogPluginAPI

public enum ClipboardProvider {
    public enum Access: Sendable {
        case allowed
        case setup
        case denied
    }

    public static func respond(to request: PluginQuery, access: Access, entries: [ClipboardEntry],
                               icons: [String: String], storage: URL?, failure: String?) -> [PluginItem] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: request.timeZoneIdentifier) ?? .gmt
        switch access {
        case .setup:
            return [PluginItem(id: "access", title: "Turn on clipboard history",
                               subtitle: "Copy some text in another app, then press Return here.",
                               kind: "Clipboard", symbol: "doc.on.clipboard",
                               primary: PluginAction(.callback, "authorize", payload: .object([:]), title: "Turn On"),
                               secondary: PluginAction(.openURL, "x-apple.systempreferences:com.apple.preference.security",
                                                       title: "Open Privacy & Security"))]
        case .denied:
            return [PluginItem(id: "access", title: "Clipboard access is off",
                               subtitle: "Press Return to open Privacy & Security and choose Always Allow for Odd Frog.",
                               kind: "Clipboard", symbol: "doc.on.clipboard",
                               primary: PluginAction(.openURL, "x-apple.systempreferences:com.apple.preference.security"))]
        case .allowed:
            break
        }
        if entries.isEmpty {
            if let failure {
                return [failureRow(failure)]
            }
            return [PluginItem(id: "empty", title: "Clipboard history is empty",
                               subtitle: "Copied text and images will appear here.",
                               kind: "Clipboard", symbol: "doc.on.clipboard")]
        }
        let filter = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = filter.isEmpty ? entries : entries.filter {
            switch $0.kind {
            case .text:
                return ($0.text ?? "").localizedStandardContains(filter)
            case .image:
                return ClipboardEntry.title(for: $0).localizedStandardContains(filter)
            }
        }
        let cap = max(1, request.maxResults)
        var rows: [PluginItem] = []
        if let failure {
            rows.append(failureRow(failure))
        }
        let available = max(0, cap - rows.count)
        guard available > 0 else {
            return rows
        }
        if filter.isEmpty && available > 1 {
            let removable = entries.count { !$0.isPinned }
            let room = removable > 0 ? available - 1 : available
            rows += pinnedAfterNewest(matches).prefix(room).map { entryRow($0, now: request.now, calendar: calendar, icon: icons[$0.id]) }
            if removable > 0 {
                rows.append(clearRow(count: removable, storage: storage))
            }
        } else {
            rows += matches.prefix(available).map { entryRow($0, now: request.now, calendar: calendar, icon: icons[$0.id]) }
        }
        return rows
    }

    /// The newest copy keeps the first row, so opening the history and pressing Return still pastes it.
    private static func pinnedAfterNewest(_ entries: [ClipboardEntry]) -> [ClipboardEntry] {
        guard let newest = entries.first else {
            return []
        }
        let rest = entries.dropFirst()
        return [newest] + rest.filter(\.isPinned) + rest.filter { !$0.isPinned }
    }

    private static func failureRow(_ failure: String) -> PluginItem {
        PluginItem(id: "failure", title: "Clipboard history is not being saved",
                   subtitle: failure, kind: "Clipboard", symbol: "exclamationmark.triangle")
    }

    private static func entryRow(_ entry: ClipboardEntry, now: Date, calendar: Calendar, icon: String?) -> PluginItem {
        let isImage = entry.kind == .image
        let id = JSONValue.object(["id": .string(entry.id)])
        let paste = isImage
            ? PluginAction(.callback, "paste-image", payload: id, title: "Paste")
            : PluginAction(.paste, entry.text ?? "")
        let copy = isImage
            ? PluginAction(.callback, "copy-image", payload: id, title: "Copy")
            : PluginAction(.copy, entry.text ?? "")
        var actions = [PluginAction(.callback, entry.isPinned ? "unpin" : "pin", payload: id,
                                    title: entry.isPinned ? "Unpin" : "Pin", shortcut: "alt+cmd+p", staysOpen: true)]
        if !isImage {
            actions.append(PluginAction(.callback, "save-note", payload: id,
                                        title: "Save to Notes", shortcut: "alt+cmd+n"))
        }
        actions.append(PluginAction(.callback, "delete", payload: id, title: "Delete", shortcut: "alt+cmd+delete", staysOpen: true))
        let date = dateLabel(entry.copied, calendar: calendar, now: now)
        return PluginItem(id: entry.id, title: ClipboardEntry.title(for: entry),
                          subtitle: entry.isPinned ? "Pinned · \(date)" : date,
                          kind: "Clipboard",
                          symbol: isImage ? "photo" : (entry.isPinned ? "pin" : "doc.on.clipboard"),
                          icon: isImage ? icon : nil,
                          primary: paste,
                          secondary: copy, actions: actions)
    }

    private static func clearRow(count: Int, storage: URL?) -> PluginItem {
        let place = storage.map { "saved unencrypted in \($0.path)" } ?? "kept in memory only"
        return PluginItem(id: "clear", title: "Clear clipboard history",
                          subtitle: "Removes \(count) entries \(place). Pinned entries and what is on the clipboard now stay.",
                          kind: "Clipboard", symbol: "trash",
                          primary: PluginAction(.callback, "clear", payload: .object([:]), title: "Clear History"))
    }

    private static func dateLabel(_ modified: Date, calendar: Calendar, now: Date) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: modified),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 || days == 1 {
            let time = DateFormatter()
            time.timeZone = calendar.timeZone
            time.dateStyle = .none
            time.timeStyle = .short
            return "\(days == 0 ? "Today" : "Yesterday") \(time.string(from: modified))"
        }
        let date = DateFormatter()
        date.timeZone = calendar.timeZone
        date.dateFormat = "EEE d MMM"
        return date.string(from: modified)
    }
}
