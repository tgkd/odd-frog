import Foundation

/// Remembers which files were opened. A saved fff index has no history of its own, so both boosts follow
/// fff's rules: opening the same file for the same query again and again lifts it for that query, and
/// a file opened often gains a little for every query.
struct OpenHistory {
    private struct Choice: Codable {
        var root: String
        var query: String
        var path: String
        var count: Int
    }
    private struct Use: Codable {
        /// Opens at the time of the last one; each open fades with a half-life of ten days.
        var weight: Double
        var opened: Date

        func weight(at now: Date) -> Double { weight * pow(0.5, max(0, now.timeIntervalSince(opened)) / 864_000) }
    }
    private struct Stored: Codable {
        var choices: [Choice] = []
        var files: [String: [String: Use]] = [:]
    }

    private static let limit = 1000
    /// About a month after a single open.
    private static let forgotten = 0.125
    private let file: URL
    private var stored: Stored

    init(file: URL) {
        self.file = file
        stored = (try? JSONDecoder().decode(Stored.self, from: Data(contentsOf: file))) ?? Stored()
    }

    mutating func record(root: String, query: String, path: String, now: Date = Date()) throws {
        var choice = Choice(root: root, query: query, path: path, count: 1)
        if let index = stored.choices.firstIndex(where: { $0.root == root && $0.query == query }) {
            let known = stored.choices.remove(at: index)
            if known.path == path { choice.count = known.count + 1 }
        }
        stored.choices = (stored.choices + [choice]).suffix(Self.limit)

        var uses = (stored.files[root] ?? [:]).filter { $0.value.weight(at: now) >= Self.forgotten }
        uses[path] = Use(weight: (uses[path]?.weight(at: now) ?? 0) + 1, opened: now)
        if uses.count > Self.limit, let oldest = uses.min(by: { $0.value.opened < $1.value.opened }) { uses[oldest.key] = nil }
        stored.files[root] = uses

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(stored).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The file last opened for `query` inside `root`, with the score it earns.
    func boost(root: String, query: String) -> (path: String, score: Int)? {
        guard let choice = stored.choices.last(where: { $0.root == root && $0.query == query }) else { return nil }
        return (choice.path, choice.count >= 3 ? choice.count * 100 : choice.count * 5)
    }

    /// How much opening files often adds to their score, in percent. Slows down after ten opens.
    func frequency(root: String, now: Date = Date()) -> (String) -> Int {
        guard let uses = stored.files[root] else { return { _ in 0 } }
        return { path in
            guard let weight = uses[path]?.weight(at: now) else { return 0 }
            return Int((weight <= 10 ? weight : 10 + (weight - 10).squareRoot()).rounded())
        }
    }
}
