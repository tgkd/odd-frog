import Foundation
import Testing
@testable import OddFrogCore

struct StatusNoteTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func parse(_ query: String) throws -> StatusURL? {
        StatusURL(try #require(URL(string: "odd-frog://status?\(query)")), now: now)
    }

    private func board(_ ids: String...) -> StatusBoard {
        StatusBoard(notes: ids.map { StatusNote(id: $0, text: $0) })
    }

    private func title(_ board: StatusBoard, width: Double) -> String {
        board.title(width: width) { Double($0.count) }
    }

    @Test func readsEveryField() throws {
        #expect(try parse("id=awake&text=%E2%98%95%EF%B8%8F%2016:39&detail=Awake%20until%2016:39&until=1800003600&pid=42")
            == .show(StatusNote(id: "awake", text: "☕️ 16:39", detail: "Awake until 16:39", until: now.addingTimeInterval(3600), pid: 42)))
    }

    @Test func aTextAlwaysHasAnEnd() throws {
        #expect(try parse("id=a&text=x") == .show(StatusNote(id: "a", text: "x", until: now.addingTimeInterval(StatusURL.defaultDuration))))
        #expect(try parse("id=a&text=x&pid=42") == .show(StatusNote(id: "a", text: "x", pid: 42)))
    }

    @Test func theIDNamesTheScript() throws {
        let note = StatusNote(id: "awake", text: "x")
        #expect(note.belongs(toScriptAt: "/scripts/awake.sh"))
        #expect(note.belongs(toScriptAt: "/scripts/Awake"))
        #expect(!note.belongs(toScriptAt: "/awake/other.sh"))
        #expect(try parse("id=my_script") == .clear(id: "my_script"))
    }

    @Test func missingTextOrPastEndTimeClearsThatID() throws {
        for query in ["id=a", "id=a&text=%20", "id=a&text=x&until=1800000000"] {
            #expect(try parse(query) == .clear(id: "a"))
        }
    }

    @Test func rejectsBadFieldsAndOtherURLs() throws {
        for query in ["text=x", "id=&text=x", "id=A%20b&text=x", "id=a&text=x&until=soon", "id=a&text=x&until=",
                      "id=a&text=x&until=1800003600000", "id=a&text=x&pid=0", "id=a&text=x&pid=-5", "id=a&text=x&pid=99999999999"] {
            #expect(try parse(query) == nil, "\(query)")
        }
        #expect(StatusURL(try #require(URL(string: "odd-frog://notify?id=a&body=x"))) == nil)
        #expect(StatusURL(try #require(URL(string: "https://status?id=a&text=x"))) == nil)
    }

    @Test func textIsOneBoundedLine() throws {
        let long = String(repeating: "a", count: 500)
        guard case .show(let note) = try parse("id=a&text=a%0Ab%09c&detail=\(long)") else {
            Issue.record("Not shown")
            return
        }
        #expect(note.text == "a b c")
        #expect(note.detail?.count == StatusURL.maxLength)
    }

    @Test func anUpdateKeepsThePlaceAndTheNewestIDIsShown() {
        var board = board("awake", "build")
        board.show(StatusNote(id: "awake", text: "later"))
        #expect(board.notes.map(\.text) == ["later", "build"])
        #expect(title(board, width: 20) == "build +1")
        board.remove(id: "build")
        #expect(title(board, width: 20) == "later")
        board.removeAll()
        #expect(title(board, width: 20) == "")
    }

    @Test func aLongTextIsCutAndTheCounterStays() {
        #expect(title(board("deploying"), width: 9) == "deploying")
        #expect(title(board("a", "deploying"), width: 5) == "depl… +1")
        #expect(title(board("ab cdef"), width: 4) == "ab…")
    }

    @Test func theOldestNoteGivesWayWhenThereAreTooMany() {
        var board = StatusBoard()
        for number in 0...StatusBoard.limit { board.show(StatusNote(id: "\(number)", text: "x")) }
        #expect(board.notes.count == StatusBoard.limit)
        #expect(board.notes.first?.id == "1")
    }

    @Test func expiredNotesAndEndedProcessesGoAway() {
        let start = now.addingTimeInterval(-100)
        var board = StatusBoard(notes: [
            StatusNote(id: "expired", text: "x", until: now),
            StatusNote(id: "waiting", text: "x", until: now.addingTimeInterval(1)),
            StatusNote(id: "running", text: "x", pid: 1, processStart: start),
            StatusNote(id: "reused", text: "x", pid: 2, processStart: start),
            StatusNote(id: "gone", text: "x", pid: 3, processStart: start),
        ])
        board.removeExpired(now: now)
        #expect(!board.notes.contains { $0.id == "expired" })
        board.removeEndedProcesses { [1: start, 2: now][$0] }
        #expect(board.notes.map(\.id) == ["waiting", "running"])
        board.remove(pid: 1)
        #expect(board.notes.map(\.id) == ["waiting"])
    }

    @Test func processStartIsStableAndMissingForNoProcess() throws {
        let own = ProcessInfo.processInfo.processIdentifier
        let start = try #require(ProcessStart.of(own))
        #expect(start < Date())
        #expect(ProcessStart.of(own) == start)
        #expect(ProcessStart.of(Int32.max) == nil)
    }

    @Test func storeBringsBackTheSameBoard() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("odd-frog-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = StatusBoardStore(url: folder.appendingPathComponent("notes.json"))
        let own = ProcessInfo.processInfo.processIdentifier
        let board = StatusBoard(notes: [StatusNote(id: "a", text: "x", pid: own, processStart: ProcessStart.of(own))])
        store.save(board)
        #expect(!FileManager.default.fileExists(atPath: folder.path), "Saving must not create the folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store.save(board)
        var loaded = store.load()
        loaded.removeEndedProcesses(start: ProcessStart.of)
        #expect(loaded == board)
        store.save(StatusBoard())
        #expect(store.load() == StatusBoard())
    }
}
