import Foundation
import OddFrogCore

@MainActor
final class StatusNotes {
    /// A script that restarts its process sends the new `pid` a moment after the old one exits.
    private static let exitGrace: TimeInterval = 2

    private var board = StatusBoard()
    private let store = StatusBoardStore()
    private var expiry: DispatchWorkItem?
    private var watchers: [Int32: DispatchSourceProcess] = [:]
    private var loaded = false

    var onChange: (([StatusNote]) -> Void)?

    func restore() {
        update { _ in }
    }

    func handle(_ request: StatusURL) {
        switch request {
        case .clear(let id):
            remove(id: id)
        case .show(var note):
            if let pid = note.pid {
                guard let start = ProcessStart.of(pid) else {
                    remove(id: note.id)
                    return
                }
                note.processStart = start
            }
            update { $0.show(note) }
        }
    }

    private func remove(id: String) {
        update { $0.remove(id: id) }
    }

    func removeAll() {
        update { $0.removeAll() }
    }

    private func update(_ change: (inout StatusBoard) -> Void) {
        // The launch URL arrives before restore() and must not overwrite the saved notes.
        if !loaded {
            loaded = true
            board = store.load()
            board.removeEndedProcesses(start: ProcessStart.of)
        }
        change(&board)
        board.removeExpired(now: Date())
        store.save(board)
        watchProcesses()
        scheduleExpiry()
        onChange?(board.notes)
    }

    private func watchProcesses() {
        let wanted = Set(board.notes.compactMap(\.pid))
        for (pid, watcher) in watchers where !wanted.contains(pid) {
            watcher.cancel()
            watchers[pid] = nil
        }
        for pid in wanted where watchers[pid] == nil {
            let watcher = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            watcher.setEventHandler { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.exitGrace) {
                    MainActor.assumeIsolated { self?.update { $0.remove(pid: pid) } }
                }
            }
            watcher.resume()
            watchers[pid] = watcher
        }
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        guard let next = board.notes.compactMap(\.until).min() else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.update { _ in } }
        }
        expiry = work
        // Wall time keeps counting while the Mac sleeps.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + next.timeIntervalSinceNow, execute: work)
    }
}
