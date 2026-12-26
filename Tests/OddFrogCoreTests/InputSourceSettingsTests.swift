import Testing
@testable import OddFrogCore

struct InputSourceSettingsTests {
    @Test func inputSourceIsOffByDefault() throws {
        #expect(try Settings.parse("").launcher.inputSource == nil)
    }

    @Test func inputSourceRoundTrips() throws {
        let settings = try Settings.parse("""
        [launcher]
        input_source = "com.apple.keylayout.ABC"
        """)
        #expect(settings.launcher.inputSource == "com.apple.keylayout.ABC")
        #expect(settings.launcher.showPlugins)
        #expect(try Settings.parse(settings.serialized()).launcher.inputSource == "com.apple.keylayout.ABC")
    }

    @Test func hintsAreOnByDefaultAndTheSwitchRoundTrips() throws {
        #expect(try Settings.parse("").launcher.showHints)
        #expect(try Settings.parse("[launcher]\nshow_plugins = true").launcher.showHints)
        let text = try Settings(launcher: .init(showHints: false)).serialized()
        #expect(text.contains("show_hints"))
        #expect(try !Settings.parse(text).launcher.showHints)
    }

    @Test func blankInputSourceMeansOff() throws {
        let settings = try Settings.parse("""
        [launcher]
        input_source = "  "
        """)
        #expect(settings.launcher.inputSource == nil)
        #expect(try Settings.parse(Settings().serialized()).launcher.inputSource == nil)
    }
}
