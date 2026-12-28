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
    private enum ScanResult { case changed, unchanged, failed(String) }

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
    /// Tells the current refresh from a cancelled one that is still on its way back to the actor.
    private var refreshRun = 0
    private var scanFailure: String?
    /// Rows already sent no longer match the lists, so the host has to ask again after the refresh.
    private var outdated = false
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
        var seen = Set<String>()
        let requested = (context.settings["folders"]?.array ?? []).compactMap(\.string)
            .map { ($0 as NSString).expandingTildeInPath }
            .filter { seen.insert($0).inserted }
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
        Self.removeLists(in: storage, except: Set(requested.map(Self.folderName)))
        for root in requested {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let folder = storage.appendingPathComponent(Self.folderName(root))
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
        refreshRun += 1
        scanFailure = nil
        outdated = false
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
        let scan = scan, run = refreshRun, jobs = stale.map { (root: $0.root, file: $0.file, urgent: $0.handle == nil) }
        refresh = Task { [weak self] in
            for job in jobs {
                let result = await Self.rescan(job.root, into: job.file, urgent: job.urgent, scan: scan)
                await self?.finishScan(of: job.root, result: result, run: run)
                guard !Task.isCancelled else { return }
            }
            await self?.finishRefresh(run: run)
        }
    }

    /// Writes the new list next to the old one, so an unchanged folder costs neither a swap nor new rows.
    private static func rescan(_ root: String, into file: URL, urgent: Bool, scan: FolderScan.Run) async -> ScanResult {
        let files = FileManager.default, folder = file.deletingLastPathComponent()
        let fresh = file.deletingPathExtension().appendingPathExtension("new.files")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            clean(folder, keeping: file.lastPathComponent)
            try await scan(root, fresh.path, urgent)
            try Task.checkCancellation()
            if files.contentsEqual(atPath: fresh.path, andPath: file.path) {
                try files.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                try files.removeItem(at: fresh)
                return .unchanged
            }
            guard rename(fresh.path, file.path) == 0 else {
                throw FffLibrary.LoadError(description: "Could not save the list of \(root): \(String(cString: strerror(errno)))")
            }
            return .changed
        } catch { return .failed("\(error)") }
    }

    private func finishScan(of root: String, result: ScanResult, run: Int) {
        guard run == refreshRun, let library, let position = indexes.firstIndex(where: { $0.root == root }) else { return }
        switch result {
        case .failed(let reason): scanFailure = scanFailure ?? reason
        case .unchanged where indexes[position].handle != nil: break
        case .changed, .unchanged:
            load(&indexes[position], from: library)
            outdated = true
        }
        indexes[position].checkedAt = Date()
        if indexes[position].handle != nil { loadFailure = nil }
    }

    private func finishRefresh(run: Int) async {
        guard run == refreshRun else { return }
        refresh = nil
        // Known only now: while another folder is still being read, search is not unavailable.
        if indexes.allSatisfy({ $0.handle == nil }), let scanFailure, scanFailure != loadFailure {
            loadFailure = scanFailure
            outdated = true
        }
        scanFailure = nil
        let notify = outdated
        outdated = false
        scheduleIdle()
        if notify { await emit?("queryInvalidated") }
    }

    /// Tells the host that this process may go. The host starts a new one for the next request.
    private func scheduleIdle() {
        idle?.cancel()
        guard refresh == nil else { return }
        let delay = swaps >= Self.maxSwaps ? min(idleDelay, .seconds(1)) : idleDelay
        idle = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.reportIdle()
        }
    }

    private func reportIdle() async {
        // A request may have come in between the end of the sleep and this call.
        guard !Task.isCancelled, refresh == nil else { return }
        await emit?("idle")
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
        // The "Indexing…" row has to go when the refresh ends, even if no list changes.
        if refresh != nil, hits.isEmpty, !request.root { outdated = true }
        return FilesProvider.respond(to: request, state: .ready(scanning: refresh != nil), hits: hits, home: home)
    }

    private func search(_ index: Index, for text: String, library: FffLibrary) -> [FileHit] {
        guard let handle = index.handle, let found = try? library.search(handle, query: text, limit: Self.candidates) else { return [] }
        let frequency = history?.frequency(root: index.root) ?? { _ in 0 }
        var hits = found.map {
            FileHit(root: index.root, relativePath: $0.relativePath, isDirectory: $0.isDirectory,
                    score: $0.score + $0.score * frequency($0.relativePath) / 100)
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
    private static func clean(_ folder: URL, keeping kept: String?) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        where name != kept && (name.hasSuffix(".files") || name.hasPrefix(".tmp")) {
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Drops the lists of folders that are no longer in the settings.
    private static func removeLists(in storage: URL, except kept: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: storage.path)) ?? []
        where name.hasPrefix("index-") && !kept.contains(name) {
            let folder = storage.appendingPathComponent(name)
            clean(folder, keeping: nil)
            // Unlike removeItem, leaves a folder that still holds something else.
            rmdir(folder.path)
        }
    }

    private static func folderName(_ root: String) -> String { "index-" + fingerprint(root) }

    private static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
}
