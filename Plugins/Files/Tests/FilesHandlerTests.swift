import Foundation
import Testing
import OddFrogPluginAPI
@testable import FilesPluginCore

struct FilesHandlerTests {
    private static let library = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("vendor/fff/libfff_c.dylib").path

    private static let load: @Sendable () throws -> FffLibrary = { try FffLibrary.load(candidates: [library]) }
    private static let scan: FolderScan.Run = { root, output, _ in try load().scan(root: root, output: output) }

    private actor Log {
        private(set) var entries: [String] = []
        func add(_ entry: String) { entries.append(entry) }
    }

    private func folders(_ files: [String]) throws -> (base: URL, root: URL, storage: URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fff-\(UUID().uuidString)")
        let root = base.appendingPathComponent("root"), storage = base.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in files { try Data("x".utf8).write(to: root.appendingPathComponent(name)) }
        return (base, root, storage)
    }

    private func titles(_ handler: FilesHandler, _ root: URL, _ storage: URL, _ query: String) async throws -> [String] {
        try await handler.handle("query", params: params(folders: [root.path], storage: storage.path, query: query),
                                 operation: operation()).decode([PluginItem].self).map(\.title)
    }

    private func settle(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<250 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Condition timed out.")
    }

    private func operation() -> ProviderOperation {
        ProviderOperation(id: "t", service: { _, _ in .null }, emit: { _, _ in })
    }

    private func params(folders: [String], storage: String, query: String? = nil) -> JSONValue {
        var value: [String: JSONValue] = [
            "context": .object([
                "settings": .object(["folders": .array(folders.map(JSONValue.string))]),
                "storagePath": .string(storage), "configPath": .string(""),
            ]),
        ]
        if let query {
            value["input"] = try! .encode(PluginQuery(query: query, fullQuery: "f " + query, maxResults: 8))
        }
        return .object(value)
    }

    @Test func missingLibraryShowsSetupRow() async throws {
        let handler = FilesHandler(loader: { try FffLibrary.load(candidates: ["/nonexistent/libfff_c.dylib"]) })
        _ = try await handler.handle("initialize", params: params(folders: ["/tmp"], storage: NSTemporaryDirectory()), operation: operation())
        let rows = try await handler.handle("query", params: params(folders: ["/tmp"], storage: NSTemporaryDirectory(), query: "x"),
                                            operation: operation()).decode([PluginItem].self)
        #expect(rows.first?.title == "File search is unavailable")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: FilesHandlerTests.library)))
    func findsFilesAndFoldersWithRealLibrary() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fff-test-\(UUID().uuidString)")
        let root = base.appendingPathComponent("root")
        let storage = base.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("notes/archive"), withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("notes/quarterly-report.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("unrelated.md"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: base) }

        let handler = FilesHandler(loader: Self.load, scan: Self.scan)
        _ = try await handler.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        var titles: [String] = []
        for _ in 0..<100 {
            let rows = try await handler.handle("query", params: params(folders: [root.path], storage: storage.path, query: "quarterly"),
                                                operation: operation()).decode([PluginItem].self)
            titles = rows.map(\.title)
            if titles.contains("quarterly-report.txt") { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(titles.first == "quarterly-report.txt")
        await handler.shutdown()
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: FilesHandlerTests.library)))
    func trackedFileRanksFirstForTheSameQuery() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fff-track-\(UUID().uuidString)")
        let root = base.appendingPathComponent("root")
        let storage = base.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["budget-alpha.txt", "budget-beta.txt"] {
            try "x".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        defer { try? FileManager.default.removeItem(at: base) }

        let handler = FilesHandler(loader: Self.load, scan: Self.scan)
        _ = try await handler.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        func titles() async throws -> [String] {
            var found: [PluginItem] = []
            for _ in 0..<100 {
                found = try await handler.handle("query", params: params(folders: [root.path], storage: storage.path, query: "budget"),
                                                 operation: operation()).decode([PluginItem].self)
                if found.count == 2 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            return found.map(\.title)
        }
        let before = try await titles()
        let loser = try #require(before.last)
        let item = try await handler.handle("query", params: params(folders: [root.path], storage: storage.path, query: "budget"),
                                            operation: operation()).decode([PluginItem].self).first { $0.title == loser }
        let after = try #require(item?.primary?.after)
        for _ in 0..<3 {
            let activation = PluginActivation(actionID: after.callback, payload: after.payload ?? .null, item: try #require(item), argument: nil)
            var input = params(folders: [root.path], storage: storage.path)
            if case .object(var fields) = input { fields["input"] = try .encode(activation); input = .object(fields) }
            _ = try await handler.handle("activate", params: input, operation: operation())
        }
        #expect(try await titles().first == loser)
        await handler.shutdown()
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: FilesHandlerTests.library)))
    func savedListAnswersTheFirstQueryWithoutAnotherScan() async throws {
        let (base, root, storage) = try folders(["invoice.txt"])
        defer { try? FileManager.default.removeItem(at: base) }
        let first = FilesHandler(loader: Self.load, scan: Self.scan)
        _ = try await first.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        try await settle { try await titles(first, root, storage, "invoice") == ["invoice.txt"] }
        await first.shutdown()

        let log = Log()
        let second = FilesHandler(loader: Self.load, scan: { root, _, _ in await log.add(root) })
        _ = try await second.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        #expect(try await titles(second, root, storage, "invoice") == ["invoice.txt"])
        #expect(await log.entries.isEmpty)
        await second.shutdown()
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: FilesHandlerTests.library)))
    func oldListIsRefreshedAndDeletedFilesAreHidden() async throws {
        let (base, root, storage) = try folders(["draft-one.txt", "draft-two.txt"])
        defer { try? FileManager.default.removeItem(at: base) }
        let handler = FilesHandler(loader: Self.load, scan: Self.scan)
        _ = try await handler.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        try await settle { try await titles(handler, root, storage, "draft").count == 2 }
        await handler.shutdown()

        try FileManager.default.removeItem(at: root.appendingPathComponent("draft-one.txt"))
        try Data("x".utf8).write(to: root.appendingPathComponent("draft-three.txt"))
        let folder = try #require(FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("index-") })
        let list = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: list.path)

        let held = Log()
        let later = FilesHandler(loader: Self.load, scan: { root, output, urgent in
            #expect(!urgent)
            while await held.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            try await Self.scan(root, output, urgent)
        })
        _ = try await later.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        #expect(try await titles(later, root, storage, "draft") == ["draft-two.txt"])
        await held.add("go")
        try await settle { try await Set(titles(later, root, storage, "draft")) == ["draft-two.txt", "draft-three.txt"] }
        await later.shutdown()
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: FilesHandlerTests.library)))
    func failedScanIsReportedAndNotRepeatedOnEveryQuery() async throws {
        let (base, root, storage) = try folders([])
        defer { try? FileManager.default.removeItem(at: base) }
        let log = Log()
        let handler = FilesHandler(loader: Self.load, scan: { root, _, _ in
            await log.add(root)
            throw FffLibrary.LoadError(description: "No access.")
        })
        _ = try await handler.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        try await settle { try await titles(handler, root, storage, "x") == ["File search is unavailable"] }
        for _ in 0..<5 { _ = try await titles(handler, root, storage, "x") }
        #expect(await log.entries.count == 1)
        await handler.shutdown()
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: FilesHandlerTests.library)))
    func reportsIdleOnlyAfterTheScanAndTheLastRequest() async throws {
        let (base, root, storage) = try folders(["a.txt"])
        defer { try? FileManager.default.removeItem(at: base) }
        let log = Log(), held = Log()
        let handler = FilesHandler(loader: Self.load, scan: { root, output, urgent in
            while await held.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            try await Self.scan(root, output, urgent)
        }, idleDelay: .milliseconds(100))
        await handler.start { await log.add($0) }
        _ = try await handler.handle("initialize", params: params(folders: [root.path], storage: storage.path), operation: operation())
        try await Task.sleep(for: .milliseconds(300))
        #expect(await log.entries.isEmpty)
        await held.add("go")
        try await settle { await log.entries == ["queryInvalidated", "idle"] }
        await handler.shutdown()
    }

    @Test func historyCountsRepeatedOpensOfTheSameFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("opened-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        var history = OpenHistory(file: file)
        for _ in 0..<3 { try history.record(root: "/r", query: "plan", path: "a.txt") }
        let saved = OpenHistory(file: file)
        #expect(saved.boost(root: "/r", query: "plan")?.path == "a.txt")
        #expect(saved.boost(root: "/r", query: "plan")?.score == 300)
        #expect(saved.boost(root: "/other", query: "plan") == nil)
        try history.record(root: "/r", query: "plan", path: "b.txt")
        #expect(history.boost(root: "/r", query: "plan")?.path == "b.txt")
        #expect(history.boost(root: "/r", query: "plan")?.score == 5)
    }
}
