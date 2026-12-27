import Foundation
import OddFrogPluginAPI

/// Searches saved lists of files. The lists stay on disk and are mapped on demand, so the provider can
/// leave as soon as nobody searches and come back within one keystroke.
public actor FilesHandler: ProviderHandler {
    private struct Index {
        var root: String
        var file: URL
        var handle: FffLibrary.Handle?
        /// The last scan, or the last failed attempt: a folder that cannot be read must not be retried on every query.
        var checkedAt: Date?
        var size = 0

        /// Re-reading a big tree costs seconds of CPU, a small one next to nothing, so big trees may lag behind more.
        var tolerance: TimeInterval { min(600, max(30, Double(size) / 1_000_000 * 15)) }
    }

    /// Enough candidates to survive deleted files and a boost that reorders them.
    private static let candidates = 200
    private static let explicitTolerance: TimeInterval = 30
    /// fff keeps part of a closed index in memory, so after this many swaps the process should be replaced.
    private static let maxSwaps = 4

    private let loader: @Sendable () throws -> FffLibrary
    private let scan: FolderScan.Run
    private let idleDelay: Duration
    private let home: String
    private var library: FffLibrary?
    private var loadFailure: String?
    private var indexes: [Index] = []
    private var folders: [String]?
    private var history: OpenHistory?
    private var emit: (@Sendable (String) async -> Void)?
    private var refresh: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var swaps = 0

    public init(loader: @escaping @Sendable () throws -> FffLibrary = { try FffLibrary.load() },
                scan: @escaping FolderScan.Run = FolderScan.inProcess,
                idleDelay: Duration = .seconds(60),
                home: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.loader = loader
        self.scan = scan
        self.idleDelay = idleDelay
        self.home = home
    }

    public func start(emit: @escaping @Sendable (String) async -> Void) async {
        self.emit = emit
    }

    public func handle(_ method: String, params: JSONValue, operation: ProviderOperation) async throws -> JSONValue {
        defer { scheduleIdle() }
        switch method {
        case "initialize", "settings":
            let context = try params["context"].decode(PluginContext.self)
            configure(context)
            return method == "initialize" ? .object(["apiVersion": .number(2)]) : .object([:])
        case "query":
            let input = try params["input"].decode(PluginQuery.self)
            return try .encode(query(input))
        case "activate":
            let activation = try params["input"].decode(PluginActivation.self)
            try track(activation)
            return try .encode(PluginEffects())
        default:
            throw RPCError("method", "Unsupported method: \(method)")
        }
    }

    public func shutdown() async {
        idle?.cancel()
        closeIndexes()
    }

    // No suspension points between closing and reopening: actor reentrancy would otherwise let a second
    // configure run in between and leave duplicate or twice-closed handles.
    private func configure(_ context: PluginContext) {
        let requested = (context.settings["folders"]?.array ?? []).compactMap(\.string)
            .map { ($0 as NSString).expandingTildeInPath }
        guard requested != folders else { return }
        closeIndexes()
        folders = requested
        loadFailure = nil
        if library == nil {
            do { library = try loader() } catch { loadFailure = "\(error)" }
        }
        guard let library else { return }
        let storage = URL(fileURLWithPath: context.storagePath)
        history = OpenHistory(file: storage.appendingPathComponent("opened.json"))
        for root in requested {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let folder = storage.appendingPathComponent("index-" + Self.fingerprint(root))
            var index = Index(root: root, file: folder.appendingPathComponent(library.identity + ".files"))
            load(&index, from: library)
            indexes.append(index)
        }
        refreshIndexes(explicit: false)
    }

    private func load(_ index: inout Index, from library: FffLibrary) {
        // A list that does not open is treated as missing: the next scan replaces it.
        guard let handle = try? library.open(root: index.root, index: index.file.path) else { return }
        if let old = index.handle {
            library.close(old)
            swaps += 1
        }
        index.handle = handle
        let attributes = try? FileManager.default.attributesOfItem(atPath: index.file.path)
        index.size = attributes?[.size] as? Int ?? 0
        index.checkedAt = attributes?[.modificationDate] as? Date
    }

    private func closeIndexes() {
        refresh?.cancel()
        refresh = nil
        if let library {
            for handle in indexes.compactMap(\.handle) { library.close(handle) }
        }
        indexes = []
    }

    private func refreshIndexes(explicit: Bool) {
        guard refresh == nil else { return }
        let stale = indexes.filter { index in
            guard let checkedAt = index.checkedAt else { return true }
            let tolerance = explicit ? min(Self.explicitTolerance, index.tolerance) : index.tolerance
            return abs(checkedAt.timeIntervalSinceNow) > tolerance
        }
        guard !stale.isEmpty else { return }
        let scan = scan, jobs = stale.map { (root: $0.root, file: $0.file, urgent: $0.handle == nil) }
        refresh = Task { [weak self] in
            for job in jobs {
                Self.prepare(job.file)
                let failure: String?
                do {
                    try await scan(job.root, job.file.path, job.urgent)
                    failure = nil
                } catch { failure = "\(error)" }
                guard !Task.isCancelled else { return }
                await self?.finishScan(of: job.root, failure: failure)
            }
            guard !Task.isCancelled else { return }
            await self?.finishRefresh()
        }
    }

    private func finishScan(of root: String, failure: String?) {
        guard let library, let position = indexes.firstIndex(where: { $0.root == root }) else { return }
        if failure == nil { load(&indexes[position], from: library) }
        if failure != nil || indexes[position].handle == nil { indexes[position].checkedAt = Date() }
        loadFailure = indexes.allSatisfy { $0.handle == nil } ? failure ?? loadFailure : nil
    }

    private func finishRefresh() async {
        refresh = nil
        scheduleIdle()
        await emit?("queryInvalidated")
    }

    /// Tells the host that this process may go. The host starts a new one for the next request.
    private func scheduleIdle() {
        idle?.cancel()
        guard refresh == nil else { return }
        let delay = swaps >= Self.maxSwaps ? min(idleDelay, .seconds(1)) : idleDelay
        idle = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.emit?("idle")
        }
    }

    private func track(_ activation: PluginActivation) throws {
        guard activation.actionID == "track",
              let root = activation.payload["root"].string, let path = activation.payload["path"].string,
              indexes.contains(where: { $0.root == root }) else { return }
        try history?.record(root: root, query: activation.payload["query"].string ?? "", path: path)
    }

    private func query(_ request: PluginQuery) throws -> [PluginItem] {
        refreshIndexes(explicit: !request.root)
        if let loadFailure {
            return FilesProvider.respond(to: request, state: .unavailable(loadFailure), hits: [], home: home)
        }
        guard let library, !indexes.isEmpty else {
            return FilesProvider.respond(to: request, state: .noFolders, hits: [], home: home)
        }
        let text = request.query.trimmingCharacters(in: .whitespaces)
        var hits: [FileHit] = []
        if !text.isEmpty {
            let limit = max(1, min(request.maxResults, 50))
            let groups = indexes.map { search($0, for: text, library: library) }
            // The lists may be minutes old, so a file can be gone by now.
            hits = Array(FilesProvider.merge(groups).lazy.filter { Self.exists($0.path) }.prefix(limit))
        }
        return FilesProvider.respond(to: request, state: .ready(scanning: refresh != nil), hits: hits, home: home)
    }

    private func search(_ index: Index, for text: String, library: FffLibrary) -> [FileHit] {
        guard let handle = index.handle, let found = try? library.search(handle, query: text, limit: Self.candidates) else { return [] }
        var hits = found.map {
            FileHit(root: index.root, relativePath: $0.relativePath, isDirectory: $0.isDirectory, score: $0.score)
        }
        guard let boost = history?.boost(root: index.root, query: text) else { return hits }
        if let position = hits.firstIndex(where: { $0.relativePath == boost.path }) {
            hits[position].score += boost.score
        } else {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: index.root + "/" + boost.path, isDirectory: &isDirectory) else { return hits }
            hits.append(FileHit(root: index.root, relativePath: boost.path, isDirectory: isDirectory.boolValue,
                                score: (hits.last?.score ?? 0) + boost.score))
        }
        return hits
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Drops lists written by another library build and leftovers of an interrupted scan.
    private static func prepare(_ file: URL) {
        let folder = file.deletingLastPathComponent(), files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        where name != file.lastPathComponent && (name.hasSuffix(".files") || name.hasPrefix(".tmp")) {
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
}
