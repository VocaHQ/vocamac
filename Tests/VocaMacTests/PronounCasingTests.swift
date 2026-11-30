import XCTest
@testable import VocaMac

final class PronounCasingTests: XCTestCase {
    private func cased(_ text: String) -> String { PronounCasing.capitalizingPronoun(text).text }

    func testThePronounAndItsContractionsTakeACapital() {
        XCTAssertEqual(cased("i think i'll go, and i’m sure i've said i'd come"),
                       "I think I'll go, and I’m sure I've said I'd come")
        XCTAssertEqual(cased("you and i."), "you and I.")
        XCTAssertEqual(PronounCasing.capitalizingPronoun("i know i can").count, 2)
    }

    func testTheLetterAndVariablesStay() {
        for text in ["rename the loop variable i to index", "the letter \"i\" is silent", "use arr[i] here",
                     "mail i@example.com", "i. first item", "i equals zero", "i is the counter"] {
            XCTAssertEqual(cased(text), text)
        }
        // The pronoun at a sentence end, in a quote, and with "would have".
        XCTAssertEqual(cased("it was better than i."), "it was better than I.")
        XCTAssertEqual(cased("she said \"i think so\""), "she said \"I think so\"")
        XCTAssertEqual(cased("i'd've come"), "I'd've come")
        // Guard words across punctuation belong to another phrase.
        XCTAssertEqual(cased("It was you and i. Is that right?"), "It was you and I. Is that right?")
        XCTAssertEqual(cased("the letter, i think, is missing"), "the letter, I think, is missing")
    }

    func testOtherIsStay() {
        for text in ["i.e. the rest", "i) first item", "src/i and i_count", "the i-th element", "iPhone and wifi"] {
            XCTAssertEqual(cased(text), text)
        }
    }
}
