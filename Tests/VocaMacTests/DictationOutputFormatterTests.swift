// DictationOutputFormatterTests.swift
// VocaMac Tests
//
// Edge-case coverage for trailing space and sentence capitalization polish.

import XCTest
@testable import VocaMac

final class DictationOutputFormatterTests: XCTestCase {

    // MARK: - Capitalize

    func testCapitalizeEmptyString() {
        XCTAssertEqual(DictationOutputFormatter.capitalizeSentences(""), "")
    }

    func testCapitalizeFirstLetter() {
        XCTAssertEqual(
            DictationOutputFormatter.capitalizeSentences("hello world"),
            "Hello world"
        )
    }

    func testCapitalizeAfterSentencePunctuation() {
        XCTAssertEqual(
            DictationOutputFormatter.capitalizeSentences("hello world. goodbye world"),
            "Hello world. Goodbye world"
        )
        XCTAssertEqual(
            DictationOutputFormatter.capitalizeSentences("what? really! yes. ok"),
            "What? Really! Yes. Ok"
        )
    }

    func testCapitalizeIsIdempotent() {
        let already = "Hello world. Goodbye"
        XCTAssertEqual(DictationOutputFormatter.capitalizeSentences(already), already)
    }

    func testCapitalizePreservesURLsAndDecimals() {
        XCTAssertEqual(
            DictationOutputFormatter.capitalizeSentences("visit example.com for info"),
            "Visit example.com for info"
        )
        XCTAssertEqual(
            DictationOutputFormatter.capitalizeSentences("the value is 3.14 exactly"),
            "The value is 3.14 exactly"
        )
    }

    func testCapitalizeAfterNewlineWhitespace() {
        XCTAssertEqual(
            DictationOutputFormatter.capitalizeSentences("first line.\nsecond line"),
            "First line.\nSecond line"
        )
    }

    // MARK: - Trailing space

    func testAppendTrailingSpaceEmpty() {
        XCTAssertEqual(DictationOutputFormatter.appendTrailingSpace(""), "")
    }

    func testAppendTrailingSpaceAddsSpace() {
        XCTAssertEqual(DictationOutputFormatter.appendTrailingSpace("Hello."), "Hello. ")
    }

    func testAppendTrailingSpaceSkipsExistingWhitespace() {
        XCTAssertEqual(DictationOutputFormatter.appendTrailingSpace("Hello. "), "Hello. ")
        XCTAssertEqual(DictationOutputFormatter.appendTrailingSpace("Hello.\t"), "Hello.\t")
    }

    func testAppendTrailingSpaceSkipsTrailingNewline() {
        XCTAssertEqual(DictationOutputFormatter.appendTrailingSpace("Hello.\n"), "Hello.\n")
        XCTAssertEqual(DictationOutputFormatter.appendTrailingSpace("para\n\n"), "para\n\n")
    }

    // MARK: - Terminal punctuation

    func testEnsureTerminalPeriodPreservesTrailingNewlines() {
        XCTAssertEqual(DictationOutputFormatter.ensureTerminalPeriod("Hello\n"), "Hello.\n")
        XCTAssertEqual(DictationOutputFormatter.ensureTerminalPeriod("Hello\n\n"), "Hello.\n\n")
    }

    func testEnsureTerminalPeriodDoesNotDoublePunctuateBeforeNewline() {
        XCTAssertEqual(DictationOutputFormatter.ensureTerminalPeriod("Hello!\n"), "Hello!\n")
    }

    // MARK: - Apply

    func testApplyBothFlags() {
        XCTAssertEqual(
            DictationOutputFormatter.apply(
                "hello world. goodbye",
                autoCapitalize: true,
                appendTrailingSpace: true
            ),
            "Hello world. Goodbye "
        )
    }

    func testApplyFlagsOffIsIdentity() {
        let text = "hello world"
        XCTAssertEqual(
            DictationOutputFormatter.apply(
                text,
                autoCapitalize: false,
                appendTrailingSpace: false
            ),
            text
        )
    }

    func testApplyCapitalizeOnly() {
        XCTAssertEqual(
            DictationOutputFormatter.apply(
                "hello. there",
                autoCapitalize: true,
                appendTrailingSpace: false
            ),
            "Hello. There"
        )
    }

    func testApplyTrailingSpaceOnly() {
        XCTAssertEqual(
            DictationOutputFormatter.apply(
                "hello",
                autoCapitalize: false,
                appendTrailingSpace: true
            ),
            "hello "
        )
    }

    func testTrailingPeriodOfAnAbbreviationStays() {
        XCTAssertEqual(DictationOutputFormatter.stripTrailingPeriod("Dinner at 8 p.m."), "Dinner at 8 p.m.")
        XCTAssertEqual(DictationOutputFormatter.stripTrailingPeriod("Bring cables, etc.\n"), "Bring cables, etc.\n")
        XCTAssertEqual(DictationOutputFormatter.stripTrailingPeriod("Dinner at 8 pm."), "Dinner at 8 pm")
        XCTAssertEqual(DictationOutputFormatter.stripTrailingPeriod("ls etc.", keepsAbbreviations: false), "ls etc")
    }

    func testOnlyStylesThatWriteSentencesKeepAnAbbreviationsPeriod() {
        var notes = WritingStyle.notes.defaultRules
        notes.terminalPunctuation = .stripTrailingPeriod
        func apply(_ text: String, _ rules: WritingStyleRules) -> String {
            WritingStyleEngine.format(text, rules: rules, globalAutoCapitalize: true, globalTrailingSpace: false)
        }
        XCTAssertEqual(apply("Dinner at 8 p.m.", notes), "Dinner at 8 p.m.")
        XCTAssertEqual(apply("ls etc.", WritingStyle.terminal.defaultRules), "ls etc")
        notes.capitalization = .off
        notes.pathStitching = false
        XCTAssertEqual(apply("dinner at 8 p.m.", notes), "dinner at 8 p.m.", "Leaving case alone is not a command style")
    }
}
