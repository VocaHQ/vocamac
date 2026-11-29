import XCTest
@testable import VocaMac

final class FalseStopRepairTests: XCTestCase {
    private let known: Set<String> = ["logs", "meeting", "build", "server", "plan", "quickly", "table"]

    private func repair(_ text: String) -> String {
        FalseStopRepair.repair(text) { self.known.contains($0) }.text
    }

    func testAStopAfterAWordNoSentenceEndsOnIsJoined() {
        XCTAssertEqual(repair("Check the. Logs before you push."), "Check the logs before you push.")
        XCTAssertEqual(repair("I sent it to my. Meeting notes folder."), "I sent it to my meeting notes folder.")
        XCTAssertEqual(repair("It was bigger than. The old one."), "It was bigger than the old one.")
        // A name keeps its capital; only the stop goes.
        XCTAssertEqual(repair("Send it to the. Priya team."), "Send it to the Priya team.")
    }

    func testALoneDependentClauseJoinsTheSentenceBefore() {
        XCTAssertEqual(repair("I stayed home. Because the server was down."),
                       "I stayed home because the server was down.")
        XCTAssertEqual(repair("We shipped it. Although nobody tested it."), "We shipped it, although nobody tested it.")
    }

    func testAPhraseWithNoVerbFinishesTheSentenceBefore() {
        XCTAssertEqual(repair("We need milk and bread. And eggs."), "We need milk and bread and eggs.")
        XCTAssertEqual(repair("We can meet this week. But not today."), "We can meet this week, but not today.")
        XCTAssertEqual(repair("I left the keys there. On the kitchen table."),
                       "I left the keys there on the kitchen table.")
    }

    func testRealSentencesStay() {
        // A full clause after "But" is ordinary speech; the model may join it.
        let full = "I was going to call her. But the line was busy."
        XCTAssertEqual(repair(full), full)
        XCTAssertTrue(FalseStopRepair.hasUnsettledStop(full))
        // A clause whose main clause follows the comma is a full sentence.
        let main = "I stayed home. Because the server was down, we waited."
        XCTAssertEqual(repair(main), main)
        // "Which" may open a full sentence: the model decides.
        let which = "We have several options. Which is best depends on the task."
        XCTAssertEqual(repair(which), which)
        XCTAssertTrue(FalseStopRepair.hasUnsettledStop(which))
        XCTAssertEqual(repair("I was sick. Which is why I left."), "I was sick. Which is why I left.")
        // Questions, exclamations, short remarks, and endings that are real.
        for text in [
            "Okay. Which one do you want?", "That's it. And thanks.", "Call her. Then send the plan.",
            "Log in. Then open settings.", "That's what it is. The rest can wait.", "Thanks, though. See you.",
            "Is it done. And tested!",
        ] {
            XCTAssertEqual(repair(text), text)
        }
        XCTAssertFalse(FalseStopRepair.hasUnsettledStop("Call her. Then send the plan."))
    }

    func testAbbreviationsAreNotStops() {
        for text in ["Ask Dr. Patel first.", "Bring pens, paper, etc. And the plan.", "Meet at 5 p.m. And bring it."] {
            XCTAssertEqual(repair(text), text)
        }
    }

    func testLineBreaksAndCountsAreKept() {
        XCTAssertEqual(repair("Check the.\nLogs"), "Check the.\nLogs")
        let result = FalseStopRepair.repair("Open the. Logs and the. Build output.") { self.known.contains($0) }
        XCTAssertEqual(result, FalseStopRepair.Result(text: "Open the logs and the build output.", joined: 2))
    }
}
