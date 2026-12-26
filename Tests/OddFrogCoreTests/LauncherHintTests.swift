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
        LauncherHint.all(for: item, opensPlugin: opensPlugin, insidePlugin: insidePlugin, rowCount: rowCount).map(text)
    }

    @Test func fileRowNamesOpenAndReveal() {
        let file = item(PluginAction(.openPath, "/a"), PluginAction(.reveal, "/a"))
        #expect(actions(file) == ["↩ Open", "⌘↩ Reveal in Finder"])
        #expect(all(file) == [["↩ Open", "⌘↩ Reveal in Finder", "⇥ Complete"],
                              ["⌘1–3 Run Row by Number", "⌘↑ First Row", "⌘↓ Last Row"],
                              ["⌘, Odd Frog Settings", "esc Back"]])
    }

    @Test func pluginTitleWinsOverTheKindName() {
        #expect(PluginAction(.callback, "delete", title: "Delete").displayTitle == "Delete")
        #expect(PluginAction(.callback, "delete").displayTitle == "Run")
        #expect(PluginAction(.paste, "x", title: "").displayTitle == "Paste")
    }

    @Test func secondaryIsHiddenWhenItRepeatsThePrimary() {
        let run = PluginAction(.terminal, "ls")
        #expect(actions(item(run, run)) == ["↩ Run in Terminal"])
        #expect(actions(item(run)) == ["↩ Run in Terminal"])
    }

    @Test func statusRowHasNoRowActions() {
        #expect(actions(item(nil)).isEmpty)
        #expect(all(item(nil), rowCount: 1) == [["⌘, Odd Frog Settings", "esc Back"]])
        #expect(all(nil, insidePlugin: false, rowCount: 0) == [["⌘, Odd Frog Settings", "esc Close"]])
    }

    @Test func catalogRowOffersItsSettingsAndPluginEntryOpens() {
        let app = item(PluginAction(.openApplication, "/a"), catalog: true)
        #expect(all(app, insidePlugin: false, rowCount: 12).first == ["↩ Open", "⇥ Complete", "⌘I Alias and Hotkey"])
        #expect(all(app, rowCount: 12)[1].first == "⌘1–9 Run Row by Number")
        #expect(actions(item(nil), opensPlugin: true) == ["↩ Open"])
    }
}
