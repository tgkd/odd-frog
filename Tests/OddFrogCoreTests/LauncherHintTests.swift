import Testing
import OddFrogCore
import OddFrogPluginAPI

struct LauncherHintTests {
    private func item(_ primary: PluginAction?, _ secondary: PluginAction? = nil, catalog: Bool = false) -> LauncherItem {
        .plugin(PluginResult(pluginID: "files", item: PluginItem(id: "a", title: "A", primary: primary, secondary: secondary),
                             generation: .init(), catalog: catalog, directory: .init(fileURLWithPath: "/")))
    }
    private func hints(_ item: LauncherItem?, opensPlugin: Bool = false, insidePlugin: Bool = true, rowCount: Int = 3) -> [String] {
        LauncherHint.hints(for: item, opensPlugin: opensPlugin, insidePlugin: insidePlugin, rowCount: rowCount).map { "\($0.keys) \($0.title)" }
    }

    @Test func fileRowNamesOpenAndReveal() {
        #expect(hints(item(PluginAction(.openPath, "/a"), PluginAction(.reveal, "/a")))
            == ["↩ Open", "⌘↩ Reveal in Finder", "esc Back", "⌘1–3 Run Row", "⇥ Complete"])
    }

    @Test func pluginTitleWinsOverTheKindName() {
        #expect(PluginAction(.callback, "delete", title: "Delete").displayTitle == "Delete")
        #expect(PluginAction(.callback, "delete").displayTitle == "Run")
        #expect(PluginAction(.paste, "x", title: "").displayTitle == "Paste")
    }

    @Test func secondaryIsHiddenWhenItRepeatsThePrimary() {
        let run = PluginAction(.terminal, "ls")
        #expect(!hints(item(run, run)).contains { $0.hasPrefix("⌘↩") })
        #expect(!hints(item(run)).contains { $0.hasPrefix("⌘↩") })
    }

    @Test func statusRowOffersOnlyTheWayOut() {
        #expect(hints(item(nil), rowCount: 1) == ["esc Back"])
        #expect(hints(nil, insidePlugin: false, rowCount: 0) == ["esc Close"])
    }

    @Test func catalogRowOffersSettingsAndPluginEntryOpens() {
        #expect(hints(item(PluginAction(.openApplication, "/a"), catalog: true), insidePlugin: false, rowCount: 12)
            == ["↩ Open", "esc Close", "⌘1–9 Run Row", "⇥ Complete", "⌘I Settings"])
        #expect(hints(item(nil), opensPlugin: true, insidePlugin: false, rowCount: 1).first == "↩ Open")
    }
}
