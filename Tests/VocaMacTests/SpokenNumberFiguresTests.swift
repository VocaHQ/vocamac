// SpokenNumberFiguresTests.swift
// VocaMac Tests
//
// Figures an engine wrote itself, numbers the speaker asks to have in words or
// digits, and the Numbers setting, all through the pipeline.

import XCTest
@testable import VocaMac

@MainActor
final class SpokenNumberFiguresTests: XCTestCase {
    private func write(
        _ text: String, _ numbers: NumberWriting = .digits, format: WritingStyle = .plain,
        symbols: Bool = true, language: String = "en"
    ) async -> String {
        await DictationOutputPipeline(cleaner: MockTranscriptCleanup(), snippets: SnippetExpander()).process(
            text, profile: WritingProfile(format: format, rules: format.defaultRules),
            snippetList: [], cleanupEnabled: false, rewritingEnabled: false,
            model: .defaultKind, customPrompt: "", language: language,
            autoCapitalize: false, trailingSpace: false, numbers: numbers, numberSymbols: symbols
        ).text
    }

    private func check(
        _ cases: [(String, String)], _ numbers: NumberWriting = .digits, format: WritingStyle = .plain,
        symbols: Bool = true, language: String = "en", line: UInt = #line
    ) async {
        for (input, expected) in cases {
            let output = await write(input, numbers, format: format, symbols: symbols, language: language)
            XCTAssertEqual(output, expected, input, line: line)
        }
    }

    // MARK: - Symbols

    func testAFigureGetsTheSymbolASpokenNumberWould() async {
        await check([
            ("about 20 percent off", "about 20% off"),
            ("about twenty percent off", "about 20% off"),
            ("it costs 5 dollars", "it costs $5"),
            ("it costs $5 dollars", "it costs $5"),
            ("5 dollars and 50 cents", "$5.50"),
            ("$5 and 5 cents", "$5.05"),
            ("5 to 10 dollars", "$5 to $10"),
            ("5 or 10 percent", "5% or 10%"),
            ("2.5 million euros", "€2.5 million"),
            ("50 lakh rupees", "₹50 lakh"),
            ("fifty lakhs rupees", "₹50 lakhs"),
            ("five pounds and fifty pence", "£5.50"),
            ("20 pounds sterling", "£20"),
            ("lift 20 pounds", "lift 20 pounds"),
            ("minus 5 percent", "minus 5%"),
        ])
    }

    func testSymbolsStayOffWithTheirSetting() async {
        await check([("about 20 percent", "about 20 percent"), ("2 point 5 dollars", "2.5 dollars")], symbols: false)
    }

    func testOtherLanguagesKeepTheirCurrency() async {
        await check([("Das kostet 5 euros", "Das kostet 5 euros")], language: "de")
    }

    // MARK: - Names

    func testThreeJSIsANameWhoeverWroteTheThree() async {
        for numbers in [NumberWriting.digits, .automatic, .spelledOut, .words] {
            await check([
                ("I use three JS here", "I use three JS here"),
                ("I use 3 JS here", "I use Three JS here"),
                ("I use 3.js here", "I use Three.js here"),
                ("I use 3JS here", "I use Three.js here"),
            ], numbers)
        }
        await check([("we have 3 JS files", "we have 3 JS files"), ("three js developers", "three js developers")])
        await check([("open 3.js", "open 3.js")], format: .code)
    }

    // MARK: - Asked for while speaking

    func testTheSpeakerChoosesOneNumber() async {
        for numbers in [NumberWriting.digits, .automatic, .spelledOut, .words] {
            await check([
                ("write three in words please", "write three please"),
                ("write 23 in words please", "write twenty-three please"),
                ("pick one in digits", "pick 1"),
                ("we need twenty three in digits, thanks", "we need 23, thanks"),
                ("we need 4 in digits, thanks", "we need 4, thanks"),
                ("it is three point five in digits", "it is 3.5"),
                ("it is 3.5 in words", "it is three point five"),
                ("it is 3.50 in words", "it is three point five zero"),
                ("about 1,200 in words", "about one thousand two hundred"),
                ("about 2 million in words", "about two million"),
                ("about a hundred in words", "about a hundred"),
                ("about a hundred in digits", "about 100"),
                ("about half a million in words", "about half a million"),
                ("about 1,000,000,000,000 in words", "about one trillion"),
                ("about two hundred and five in digits", "about 205"),
            ], numbers)
        }
    }

    /// The snippet is a placeholder by then, not a sign that "two" is alone.
    func testANumberBesideASnippetIsNotOnItsOwn() async {
        let result = await DictationOutputPipeline(cleaner: MockTranscriptCleanup(), snippets: SnippetExpander()).process(
            "two signature", profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules),
            snippetList: [Snippet(trigger: "signature", expansion: "Best, Sam")],
            cleanupEnabled: false, rewritingEnabled: false, model: .defaultKind, customPrompt: "",
            language: "en", autoCapitalize: false, trailingSpace: false, numbers: .automatic
        )
        XCTAssertEqual(result.text, "two Best, Sam")
    }

    func testInWordsAsPartOfASentenceStays() async {
        await check([
            ("explain it in words", "explain it in words"),
            ("the pair 1,2.5 in words", "the pair 1,2.5 in words"),
            ("half a million in digits", "half a million in digits"),
            ("a quarter of a million in digits", "a quarter of a million in digits"),
            ("id 9007199254740993 in words", "id 9007199254740993 in words"),
            ("say ten in words of one syllable", "say 10 in words of one syllable"),
            ("six seven in digits", "six seven in digits"),
        ])
    }

    // MARK: - The setting

    func testWordsSpellsOutWhatTheEngineWroteAsFigures() async {
        await check([
            ("I have 2 ideas for 23 people", "I have two ideas for twenty-three people"),
            ("give me 20 minutes", "give me twenty minutes"),
            ("I have two ideas", "I have two ideas"),
            ("meet at 5 pm", "meet at 5 pm"),
            ("8 GB of memory", "8 GB of memory"),
            ("version 2 in 2026", "version 2 in 2026"),
            ("between 5 and 12 chairs", "between five and twelve chairs"),
            ("between 5 and 120 chairs", "between 5 and 120 chairs"),
            ("50% of 300", "50% of 300"),
        ], .spelledOut)
        await check([("retry 3 times", "retry 3 times")], .spelledOut, format: .code)
    }

    func testAutomaticWritesOneSeriesOneWay() async {
        await check([
            ("five, ten, and fifteen", "5, 10, and 15"),
            ("5, 10, and 15", "5, 10, and 15"),
            ("two or three or twelve", "2 or 3 or 12"),
            ("two, three, and four", "two, three, and four"),
            ("we saw 2, 3, and 4", "we saw two, three, and four"),
            ("read question one, two and three", "read question 1, 2 and 3"),
            ("one lakh rupees", "₹1 lakh"),
            ("one", "1"),
            ("ten", "10"),
        ], .automatic)
    }

    func testAsSpokenKeepsWhatTheEngineWrote() async {
        await check([("2 ideas and two more", "2 ideas and two more"), ("20 percent", "20 percent")], .words)
    }

    func testTheSettingIsStoredAsOneChoice() {
        let (appState, _) = AppState.makeTestState()
        for choice in [NumberWriting.spelledOut, .words, .digits, .spelledOut, .automatic] {
            appState.numberWriting = choice
            XCTAssertEqual(appState.numberWriting, choice)
        }
        appState.numberWriting = .spelledOut
        appState.numberWriting = .digits
        XCTAssertFalse(appState.numbersSpelledOut)
    }
}
