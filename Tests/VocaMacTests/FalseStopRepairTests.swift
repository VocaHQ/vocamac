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

    /// Release blockers found in review: each turned correct text wrong.
    func testLabelsAcronymsDottedWordsAndSetPhrasesStay() {
        for text in [
            // A capital letter or acronym is not the article or conjunction.
            "We chose option A. The team agreed.", "I got an A. My mom was thrilled.",
            "I met John A. Smith yesterday.", "She's in the OR. The surgery went well.",
            // A dot inside a word doesn't end the sentence after.
            "I'll call her. At 5 p.m. we have the sync.", "Let's ship it today. In version 2.1 we fix the rest.",
            "We expanded last year. In the U.S. we have ten stores.",
            // A remark of its own.
            "The deploy is finished. On to the next one.", "We tried everything. By the way, great job on the release.",
            "I think we are good. In short, no blockers.", "I'll fix it tomorrow. On it.", "See you on Monday. Until then.",
            "We finally shipped it. About time.", "We have not shipped. Yet another delay.",
            // A clause too long or too loose to be a lone dependent clause, or a short remark before.
            "The demo failed. Because of that we are moving the launch.", "No. Because I said so.",
            "2. Because it was late.", "Oh my. That was close.",
            "The PR is ready. Unless you object or someone else finds a problem I will merge it tomorrow morning.",
            // A restart is the model's job, not a join.
            "I want to use the. A different approach.",
        ] {
            XCTAssertEqual(repair(text), text)
        }
        // "the. The logs": a restart; left for the model.
        XCTAssertEqual(repair("I checked the. The logs were clean."), "I checked the. The logs were clean.")
    }

    func testChainsAndOneWordSentences() {
        XCTAssertEqual(repair("We need milk and bread. And eggs. And butter."), "We need milk and bread and eggs and butter.")
        XCTAssertTrue(FalseStopRepair.hasUnsettledStop("Okay. Fine. But the line was busy."))
        // Questions and exclamations are the speaker's own sentences.
        XCTAssertFalse(FalseStopRepair.hasUnsettledStop("Got it. But why?"))
    }

    /// "and I. are all on": the engine wrote the next word in lowercase while
    /// capitalising its other sentences, so it did not start one there.
    func testALowercaseWordAfterAStopIsNoSentenceStart() {
        XCTAssertEqual(repair("We met at noon. The team and I. are all on board. It went well."),
                       "We met at noon. The team and I are all on board. It went well.")
        XCTAssertEqual(repair("It works. I tested it. but the docs are old."), "It works. I tested it, but the docs are old.")
        XCTAssertEqual(repair("I need to see them. so can you help me? Thanks."), "I need to see them, so can you help me? Thanks.")
        // An engine that writes no capitals proves nothing.
        XCTAssertEqual(repair("it works. but the docs are old."), "it works. but the docs are old.")
        XCTAssertEqual(repair("One. Two. we can. three. Four."), "One. Two. we can. three. Four.")
    }

    func testListedTermsKeepTheirCapital() {
        let repaired = FalseStopRepair.repair("Post it in the. Slack channel today.", terms: ["Slack"]) { _ in true }
        XCTAssertEqual(repaired.text, "Post it in the Slack channel today.")
    }

    func testLineBreaksAndCountsAreKept() {
        XCTAssertEqual(repair("Check the.\nLogs"), "Check the.\nLogs")
        let result = FalseStopRepair.repair("Open the. Logs and the. Build output.") { self.known.contains($0) }
        XCTAssertEqual(result, FalseStopRepair.Result(text: "Open the logs and the build output.", joined: 2))
    }
}
