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
        XCTAssertFalse(OrphanedComma.isOrphaned(before: "call", next: "to", following: "be"))
        XCTAssertTrue(OrphanedComma.isOrphaned(before: "call", next: "to", following: "ask"))
    }
}
