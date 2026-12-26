import Foundation
import Testing
import OddFrogPluginAPI
@testable import OddFrogCore
@testable import BundledFeatures

struct QuickActionTests {
    private let locale = Locale(identifier: "en_US")
    private let template = "https://duckduckgo.com/?q={query}"

    @Test func detectURLAcceptsRecognizableURLs() {
        #expect(QuickAction.detectURL("github.com") != nil)
        #expect(QuickAction.detectURL("docs.swift.org/path") != nil)
        #expect(QuickAction.detectURL("obsidian://open") != nil)
        #expect(QuickAction.detectURL("https://x.y") != nil)
    }

    @Test func detectURLRejectsNonURLs() {
        #expect(QuickAction.detectURL("hello world") == nil)
        #expect(QuickAction.detectURL("3.14") == nil)
        #expect(QuickAction.detectURL("localhost:3000") == nil)
        #expect(QuickAction.detectURL(".hidden") == nil)
        #expect(QuickAction.detectURL("word.") == nil)
    }

    @Test func terminalPrefixYieldsSingleTerminalAction() {
        let actions = QuickAction.fallbacks(for: "> ls -la", searchTemplate: template)
        #expect(actions == [.terminal("ls -la")])
    }

    @Test func nonURLQueryYieldsWebSearchFallback() {
        let actions = QuickAction.fallbacks(for: "odd frog", searchTemplate: template)
        #expect(actions.count == 1)
        guard case .webSearch(_, let url) = actions[0] else {
            Issue.record("expected a webSearch action")
            return
        }
        #expect(url.query == "q=odd%20frog")
    }

    @Test func noSearchTemplateAndNoURLYieldsNoFallbacks() {
        let actions = QuickAction.fallbacks(for: "odd frog", searchTemplate: nil)
        #expect(actions.isEmpty)
    }

    @Test func arithmeticQueryBecomesACalculatorAction() {
        guard let action = QuickAction.calculation(for: "2+2", locale: locale) else {
            Issue.record("expected a calculation action")
            return
        }
        #expect(action.title == "4")
        #expect(action.subtitle == "2+2")
        #expect(action.kindLabel == "Calculator")
        #expect(action.id == "quick:calc:2+2")
        #expect(action.copyText == "4")
    }

    @Test func onlyPlainCalculationsAnswerTheQuery() {
        #expect(QuickAction.calculation(for: "2+2", locale: locale)?.answersQuery == true)
        #expect(QuickAction.calculation(for: "5 km in m", locale: locale)?.answersQuery == true)
        #expect(QuickAction.calculation(for: "2024-03", locale: locale)?.answersQuery == false)
        #expect(QuickAction.calculation(for: "1920x1080", locale: locale)?.answersQuery == false)
        #expect(FeatureProvider.quick(.calculation(input: "2+2", value: 4, kind: .arithmetic, locale: locale)).answer == true)
        #expect(FeatureProvider.quick(.calculation(input: "2+2", value: 4, kind: .arithmetic, locale: locale)).secondary == PluginAction(.paste, "4"))
        #expect(FeatureProvider.quick(.calculation(input: "2024-03", value: 2021, kind: .arithmetic, locale: locale)).answer == nil)
    }

    @Test func calculatorTitleRoundsToSixPlaces() {
        #expect(QuickAction.calculation(for: "0.1+0.2", locale: locale)?.title == "0.3")
    }

    @Test func unitQueryBecomesAUnitsAction() {
        guard let action = QuickAction.calculation(for: "100 km in mi", locale: locale) else {
            Issue.record("expected a calculation action")
            return
        }
        #expect(action.title == "62.1371 mi")
        #expect(action.subtitle == "100 km → mi")
        #expect(action.kindLabel == "Units")
        #expect(abs((Double(action.copyText ?? "") ?? 0) - 62.1371192237334) < 1e-12)
        #expect(QuickAction.calculation(for: "2+2", locale: locale)?.kindLabel == "Calculator")
    }

    @Test func plainTextAndBareNumbersAreNotCalculations() {
        #expect(QuickAction.calculation(for: "safari") == nil)
        #expect(QuickAction.calculation(for: "42") == nil)
    }
}
