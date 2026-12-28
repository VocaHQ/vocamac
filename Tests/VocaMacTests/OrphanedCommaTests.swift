// OrphanedCommaTests.swift
// VocaMac

import XCTest
@testable import VocaMac

final class OrphanedCommaTests: XCTestCase {

    private func isOrphaned(_ before: String, _ next: String, _ following: String = "") -> Bool {
        OrphanedComma.isOrphaned(before: before, next: next, following: following)
    }

    func testNoPhraseEndsOnTheseWords() {
        XCTAssertTrue(isOrphaned("the", "garden"))
        XCTAssertTrue(isOrphaned("with", "two"))
        XCTAssertTrue(isOrphaned("and", "dry"))
        XCTAssertTrue(isOrphaned("ready", "to", "go"))
    }

    func testDemonstrativesAndVerbsNeedTheirObjectNext() {
        XCTAssertTrue(isOrphaned("this", "cupboard"))
        XCTAssertTrue(isOrphaned("build", "the", "shed"))
        XCTAssertFalse(isOrphaned("this", "when"))
        XCTAssertFalse(isOrphaned("this", "not", "that"))
        XCTAssertFalse(isOrphaned("use", "and", "then"))
    }

    func testAsidesAndNewClausesKeepTheirComma() {
        XCTAssertFalse(isOrphaned("with", "you", "know"))
        XCTAssertFalse(isOrphaned("with", "for", "example"))
        XCTAssertFalse(isOrphaned("can", "we", "should"))
        XCTAssertTrue(isOrphaned("and", "we", "left"), "a joining word leads into the clause")
        XCTAssertFalse(isOrphaned("the", "well"))
    }

    func testEverythingElseIsLeftAlone() {
        XCTAssertFalse(isOrphaned("okay", "pass"))
        XCTAssertFalse(isOrphaned("apples", "oranges"))
        XCTAssertFalse(isOrphaned("", "oranges"))
        XCTAssertFalse(isOrphaned("the", ""))
    }

    func testToBeClearKeepsItsComma() {
        func cleaned(_ text: String) -> String { WritingStyleEngine.removeHesitations(text, prose: true).text }
        XCTAssertEqual(cleaned("We can call, uh, to be clear, about the bill."), "We can call, to be clear, about the bill.")
        XCTAssertEqual(
            cleaned("We should, uh, to be completely honest, cancel the trip."),
            "We should, to be completely honest, cancel the trip."
        )
        XCTAssertEqual(cleaned("I want, uh, to be there."), "I want to be there.")
        XCTAssertEqual(cleaned("I want, uh, to be called Frank."), "I want to be called Frank.")
    }
}
