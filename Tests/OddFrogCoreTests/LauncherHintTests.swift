import Testing
import OddFrogCore
import OddFrogPluginAPI

struct LauncherHintTests {
    private func item(_ primary: PluginAction?, _ secondary: PluginAction? = nil, catalog: Bool = false) -> LauncherItem {
        .plugin(PluginResult(pluginID: "files", item: PluginItem(id: "a", title: "A", primary: primary, secondary: secondary),
                             generation: .init(), catalog: catalog, directory: .init(fileURLWithPath: "/")))
    }
    private func text(_ hints: [LauncherHint]) -> [String] { hints.map { $0.keys.joined() + " " + $0.title } }
    private func actions(_ item: LauncherItem?, opensPlugin: Bool = false) -> [String] {
        text(LauncherHint.rowActions(for: item, opensPlugin: opensPlugin))
    }
    private func all(_ item: LauncherItem?, opensPlugin: Bool = false, insidePlugin: Bool = true, rowCount: Int = 3) -> [[String]] {
        let list = ShortcutList(for: item, opensPlugin: opensPlugin, insidePlugin: insidePlugin, rowCount: rowCount, choosing: false)
        return list.commands.map { text($0.map(\.hint)) } + [text(list.hints)]
    }

    @Test func fileRowNamesOpenAndReveal() {
        let file = item(PluginAction(.openPath, "/a"), PluginAction(.reveal, "/a"))
        #expect(actions(file) == ["↩ Open", "⌘↩ Reveal in Finder"])
        #expect(all(file) == [["↩ Open", "⌘↩ Reveal in Finder", "⇥ Fill Search Field"],
                              ["⌘, Odd Frog Settings", "esc Back"],
                              ["⌘↑↓ Choose", "⌘K Keep This List Open", "⌘1–3 Run Row by Number"]])
    }

    @Test func pluginTitleWinsOverTheKindName() {
        #expect(PluginAction(.callback, "delete", title: "Delete").displayTitle == "Delete")
        #expect(PluginAction(.callback, "delete").displayTitle == "Run")
        #expect(PluginAction(.paste, "x", title: "").displayTitle == "Paste")
    }

    @Test func rowShortcutsShowDeleteAsAKeyCap() throws {
        #expect(try Hotkey.rowShortcut("alt+cmd+delete").keyCaps == ["⌥", "⌘", "⌫"])
        #expect(PluginAction(.quitApplication, "/Applications/Safari.app").displayTitle == "Quit")
    }

    @Test func onlyActionsThatTakeTheArgumentAskForIt() {
        #expect(PluginAction(.execute, "/bin/echo", argv: ["{argument}"]).usesArgument)
        #expect(PluginAction(.openURL, "https://example.com?q={query}").usesArgument)
        #expect(PluginAction(.callback, "run").usesArgument)
        #expect(!PluginAction(.reveal, "/tmp/script.sh").usesArgument)
    }

    @Test func secondaryIsHiddenWhenItRepeatsThePrimary() {
        let run = PluginAction(.terminal, "ls")
        #expect(actions(item(run, run)) == ["↩ Run in Terminal"])
        #expect(actions(item(run)) == ["↩ Run in Terminal"])
    }

    @Test func extraActionsAreListedWithTheirKeysAndRunByThem() throws {
        let copy = PluginAction(.copy, "/a", title: "Copy Path", shortcut: "cmd+alt+c")
        var row = PluginItem(id: "a", title: "A", primary: PluginAction(.openPath, "/a"), actions: [copy])
        let file = LauncherItem.plugin(PluginResult(pluginID: "files", item: row))
        #expect(actions(file) == ["↩ Open"])
        #expect(all(file).first == ["↩ Open", "⌥⌘C Copy Path", "⇥ Fill Search Field"])
        let keys = try Hotkey.parse("alt+cmd+c")
        #expect(keys.keyCaps == ["⌥", "⌘", "C"])
        #expect(row.action(keyCode: keys.keyCode, modifiers: keys.modifiers) == copy)
        #expect(row.action(keyCode: keys.keyCode, modifiers: Hotkey.cmdKey) == nil)
        row.primary = nil
        #expect(row.action(keyCode: keys.keyCode, modifiers: keys.modifiers) == nil)
    }

    @Test func rowShortcutsNeedCommandAndAnotherModifier() throws {
        for text in ["cmd+c", "alt+c", "", "alt+cmd+nope"] {
            #expect(throws: (any Error).self) { try Hotkey.rowShortcut(text) }
        }
        #expect(try Hotkey.rowShortcut("ctrl+alt+shift+cmd+space").keyCaps == ["⌃", "⌥", "⇧", "⌘", "Space"])
    }

    @Test func choosingNamesThePlainArrowsAndTheWayBack() {
        let list = ShortcutList(for: item(PluginAction(.openPath, "/a")), opensPlugin: false, insidePlugin: false, rowCount: 1, choosing: true)
        #expect(list.commands.map { text($0.map(\.hint)) } == [["↩ Open", "⇥ Fill Search Field"], ["⌘, Odd Frog Settings", "esc Close This List"]])
        #expect(list.commands.last?.map(\.effect) == [.settings, .close])
        #expect(text(list.hints) == ["↑↓ Choose", "↩ Run Selected"])
    }

    @Test func commandsMatchTheFirstGroupAndStepsWrap() throws {
        let secondary = PluginAction(.reveal, "/a")
        let copy = PluginAction(.copy, "/a", title: "Copy Path", shortcut: "alt+cmd+c")
        let row = PluginItem(id: "a", title: "A", primary: PluginAction(.openPath, "/a"), secondary: secondary, actions: [copy])
        let file = LauncherItem.plugin(PluginResult(pluginID: "files", item: row, catalog: true))
        let commands = RowCommand.all(for: file, opensPlugin: false)
        #expect(commands.map(\.effect) == [.primary, .action(secondary), .action(copy), .complete, .customize])
        #expect(text(commands.map(\.hint)) == all(file).first)
        #expect(RowCommand.step(1, from: nil, in: commands) == commands.first)
        #expect(RowCommand.step(-1, from: nil, in: commands) == commands.last)
        #expect(RowCommand.step(1, from: commands.last, in: commands) == commands.first)
        #expect(RowCommand.step(-1, from: commands[0], in: commands) == commands.last)
        #expect(RowCommand.step(1, from: nil, in: []) == nil)
        #expect(RowCommand.all(for: file, opensPlugin: true).map(\.effect) == [.primary, .complete])
        #expect(RowCommand.all(for: item(nil), opensPlugin: false).isEmpty)
    }

    @Test func statusRowHasNoRowActions() {
        #expect(actions(item(nil)).isEmpty)
        #expect(all(item(nil), rowCount: 1) == [["⌘, Odd Frog Settings", "esc Back"], ["⌘↑↓ Choose", "⌘K Keep This List Open"]])
        #expect(all(nil, insidePlugin: false, rowCount: 0) == [["⌘, Odd Frog Settings", "esc Close"], ["⌘↑↓ Choose", "⌘K Keep This List Open"]])
    }

    @Test func catalogRowOffersItsSettingsAndPluginEntryOpens() {
        let app = item(PluginAction(.openApplication, "/a"), catalog: true)
        #expect(all(app, insidePlugin: false, rowCount: 12).first == ["↩ Open", "⇥ Fill Search Field", "⌘I Alias and Hotkey"])
        #expect(all(app, rowCount: 12).last?.last == "⌘1–9 Run Row by Number")
        #expect(actions(item(nil), opensPlugin: true) == ["↩ Open"])
    }
}
