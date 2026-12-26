import Testing
import OddFrogCore

struct KeyRepeatFilterTests {
    private let delete: UInt16 = 51
    private let down: UInt16 = 125

    @Test func aHeldShortcutRunsOnce() {
        var filter = KeyRepeatFilter()
        let first = filter.ignores(delete, isRepeat: false)
        filter.ran(delete)
        let held = (0..<3).map { _ in filter.ignores(delete, isRepeat: true) }
        let again = filter.ignores(delete, isRepeat: false)
        #expect(!first)
        #expect(held == [true, true, true])
        #expect(!again)
    }

    @Test func keysThatRanNothingKeepRepeating() {
        var filter = KeyRepeatFilter()
        filter.ran(delete)
        let arrow = filter.ignores(down, isRepeat: true)
        _ = filter.ignores(delete, isRepeat: false)
        let plainDelete = filter.ignores(delete, isRepeat: true)
        #expect(!arrow)
        #expect(!plainDelete)
    }

    @Test(arguments: [36, 76] as [UInt16]) func returnNeverRepeats(key: UInt16) {
        var filter = KeyRepeatFilter()
        let first = filter.ignores(key, isRepeat: false)
        let held = filter.ignores(key, isRepeat: true)
        #expect(!first)
        #expect(held)
    }
}
