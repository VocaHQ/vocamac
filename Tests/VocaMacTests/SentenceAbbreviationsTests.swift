import XCTest
@testable import VocaMac

final class SentenceAbbreviationsTests: XCTestCase {
    func testDotsThatBelongToTheWord() {
        for word in ["p.m.", "e.g.", "etc.", "Dr.", "U.S.", "wait...", "(i.e.", "Ph.D.", "Inc.", "Jan."] {
            XCTAssertTrue(SentenceAbbreviations.isNonTerminal(Substring(word)), word)
        }
        for word in ["done.", "am.", "No.", "min.", "it!", "U.S", "co.uk.", "v2.0."] {
            XCTAssertFalse(SentenceAbbreviations.isNonTerminal(Substring(word)), word)
        }
    }

    /// "at 5 p.m. And then" was the formatter adding a capital after an
    /// abbreviation, in the style-aware pass and in Plain's legacy pass.
    func testNoCapitalIsAddedAfterAnAbbreviationOrEllipsis() {
        for scope in [DictationOutputFormatter.CapitalizationScope.legacy, .styleAware] {
            XCTAssertEqual(DictationOutputFormatter.capitalizeSentences("meet at 5 p.m. and then leave", scope: scope),
                           "Meet at 5 p.m. and then leave")
            XCTAssertEqual(DictationOutputFormatter.capitalizeSentences("use a tool, e.g. the linter", scope: scope),
                           "Use a tool, e.g. the linter")
            XCTAssertEqual(DictationOutputFormatter.capitalizeSentences("wait... maybe not", scope: scope),
                           "Wait... maybe not")
            // A capital the engine wrote stays, and real stops still capitalise.
            XCTAssertEqual(DictationOutputFormatter.capitalizeSentences("we left at 5 p.m. Then it rained", scope: scope),
                           "We left at 5 p.m. Then it rained")
            XCTAssertEqual(DictationOutputFormatter.capitalizeSentences("it is done. now ship it", scope: scope),
                           "It is done. Now ship it")
            XCTAssertEqual(DictationOutputFormatter.capitalizeSentences("I am. you are", scope: scope),
                           "I am. You are")
        }
    }
}
