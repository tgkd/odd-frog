import Foundation

/// Remembers which file was opened for which query. A saved fff index has no history of its own,
/// so the boost follows fff's rule: opening the same file for the same query again and again lifts it.
struct OpenHistory {
    private struct Entry: Codable {
        var root: String
        var query: String
        var path: String
        var count: Int
        var opened: Date
    }

    private static let limit = 1000
    private let file: URL
    private var entries: [Entry]

    init(file: URL) {
        self.file = file
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))) ?? []
    }

    mutating func record(root: String, query: String, path: String, now: Date = Date()) throws {
        var entry = Entry(root: root, query: query, path: path, count: 1, opened: now)
        if let index = entries.firstIndex(where: { $0.root == root && $0.query == query }) {
            let known = entries.remove(at: index)
            if known.path == path { entry.count = known.count + 1 }
        }
        entries.append(entry)
        entries = Array(entries.suffix(Self.limit))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The file last opened for `query` inside `root`, with the score it earns.
    func boost(root: String, query: String) -> (path: String, score: Int)? {
        guard let entry = entries.last(where: { $0.root == root && $0.query == query }) else { return nil }
        return (entry.path, entry.count >= 3 ? entry.count * 100 : entry.count * 5)
    }
}
