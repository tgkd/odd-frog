import Foundation
import Testing
@testable import OddFrogCore

struct StatusNoteTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func parse(_ string: String) throws -> StatusURL? {
        StatusURL(try #require(URL(string: string)), now: now)
    }

    private func store() throws -> (StatusNoteStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("odd-frog-status-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (StatusNoteStore(url: folder.appendingPathComponent("note.json")), folder)
    }

    @Test func readsTextAndEndTime() throws {
        #expect(try parse("odd-frog://status?text=%E2%98%95%EF%B8%8F%2016:39&until=1800003600")
            == .show(StatusNote(text: "☕️ 16:39", until: now.addingTimeInterval(3600))))
        #expect(try parse("odd-frog://status?text=Building") == .show(StatusNote(text: "Building")))
    }

    @Test func missingTextOrPastEndTimeClears() throws {
        for string in ["odd-frog://status", "odd-frog://status?text=%20", "odd-frog://status?text=x&until=1800000000"] {
            #expect(try parse(string) == .clear)
        }
    }

    @Test func rejectsOtherURLsAndBadEndTimes() throws {
        for string in ["odd-frog://notify?body=x", "https://status?text=x", "odd-frog://status?text=x&until=soon",
                       "odd-frog://status?text=x&until=", "odd-frog://status?text=x&until=1800003600000"] {
            #expect(try parse(string) == nil)
        }
    }

    @Test func textIsOneShortLine() throws {
        #expect(try parse("odd-frog://status?text=a%0Ab%09c") == .show(StatusNote(text: "a b c")))
        let long = String(repeating: "a", count: 500)
        #expect(try parse("odd-frog://status?text=\(long)")
            == .show(StatusNote(text: String(repeating: "a", count: StatusURL.maxLength))))
    }

    @Test func storeKeepsANoteUntilItEnds() throws {
        let (store, folder) = try store()
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = StatusNote(text: "☕️ 16:39", until: now.addingTimeInterval(60))
        store.save(note)
        #expect(store.load(now: now) == note)
        #expect(store.load(now: now.addingTimeInterval(60)) == nil)
        store.save(nil)
        #expect(store.load(now: now) == nil)
    }

    @Test func storeDropsANoteWithoutAnEndTime() throws {
        let (store, folder) = try store()
        defer { try? FileManager.default.removeItem(at: folder) }
        store.save(StatusNote(text: "Old", until: now.addingTimeInterval(60)))
        store.save(StatusNote(text: "Building"))
        #expect(store.load(now: now) == nil)
    }

    @Test func storeDoesNotCreateItsFolder() throws {
        let (_, folder) = try store()
        try FileManager.default.removeItem(at: folder)
        StatusNoteStore(url: folder.appendingPathComponent("note.json")).save(StatusNote(text: "x", until: now))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
