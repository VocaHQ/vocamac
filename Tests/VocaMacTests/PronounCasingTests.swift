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

    func testOtherIsStay() {
        for text in ["i.e. the rest", "i) first item", "src/i and i_count", "the i-th element", "iPhone and wifi"] {
            XCTAssertEqual(cased(text), text)
        }
    }
}
