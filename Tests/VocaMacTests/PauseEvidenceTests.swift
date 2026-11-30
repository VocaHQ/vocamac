import XCTest
@testable import VocaMac

/// A full stop spoken straight through is the engine's sentence end, not a
/// thinking pause: no word rule joins it and it costs no model run.
final class PauseEvidenceTests: XCTestCase {
    /// Timed words for `text`, `wordSeconds` each, with `gaps[i]` after word
    /// `i` (default: none).
    private func evidence(_ text: String, gaps: [Int: Double] = [:]) -> PauseEvidence {
        var time = 0.0
        let words = text.split(separator: " ").enumerated().map { index, word -> TimedWord in
            let timed = TimedWord(word: " " + word, start: time, end: time + 0.24, probability: 0.9)
            time += 0.24 + (gaps[index] ?? 0)
            return timed
        }
        return PauseEvidence(timed: words)
    }

    func testGapsAreReadWhereTheWordsLineUp() {
        let text = "Check the. Logs before lunch."
        let gaps = evidence(text, gaps: [1: 0.8]).gaps(in: text)
        guard let stop = text.range(of: "the.")?.upperBound else { return XCTFail("no stop") }
        XCTAssertEqual(gaps[stop] ?? -1, 0.8, accuracy: 1e-9)
        XCTAssertFalse(PauseEvidence.spokeThrough(gaps, wordEndingAt: stop))
        XCTAssertTrue(PauseEvidence.spokeThrough(evidence(text).gaps(in: text), wordEndingAt: stop))
        // Timings for other words say nothing.
        XCTAssertFalse(PauseEvidence.spokeThrough(evidence("Something else entirely here.").gaps(in: text), wordEndingAt: stop))
        XCTAssertNil(PauseEvidence(segments: []))
    }

    func testAStopSpokenStraightThroughIsNotJoinedByAWordRule() {
        let text = "Check the. Logs before lunch."
        func repair(_ pauses: PauseEvidence?) -> String {
            FalseStopRepair.repair(text, pauses: pauses) { _ in true }.text
        }
        XCTAssertEqual(repair(evidence(text, gaps: [1: 0.8])), "Check the logs before lunch.")
        XCTAssertEqual(repair(nil), "Check the logs before lunch.")
        XCTAssertEqual(repair(evidence(text)), text)
    }

    /// The engine's own lowercase after a stop needs no pause to be believed.
    func testTheEnginesLowercaseIsJoinedWhateverTheTiming() {
        let text = "We met at noon. The team and I. are all on board. It went well."
        XCTAssertEqual(FalseStopRepair.repair(text, pauses: evidence(text)) { _ in true }.text,
                       "We met at noon. The team and I are all on board. It went well.")
    }

    func testAStopSpokenStraightThroughCostsNoModelRun() {
        let text = "I was going to call her. But the line was busy."
        XCTAssertEqual(CleanupNeed.reason(for: text, level: .medium, technical: false, isEnglish: true,
                                          pauses: evidence(text, gaps: [5: 0.9])), "possible pause stop")
        XCTAssertNil(CleanupNeed.reason(for: text, level: .medium, technical: false, isEnglish: true,
                                        pauses: evidence(text)))
    }

    /// Through the pipeline, with the timings the app passes in the
    /// dictionary context.
    @MainActor
    func testThePipelineUsesTheTimings() async {
        let text = "Check the. Logs before lunch."
        func run(_ pauses: PauseEvidence) async -> String {
            var dictionary = DictionaryContext(vocabulary: [], replacements: [], contextTerms: [], isKnownWord: { _ in true })
            dictionary.pauses = pauses
            return await DictationOutputPipeline(cleaner: MockTranscriptCleanup(), snippets: SnippetExpander()).process(
                text,
                options: DictationOutputOptions(
                    profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules), snippetList: [],
                    cleanupEnabled: false, rewritingEnabled: false, model: .defaultKind, customPrompt: "",
                    language: "en", autoCapitalize: true, trailingSpace: false, dictionary: dictionary
                )
            ).text
        }
        let paused = await run(evidence(text, gaps: [1: 0.8]))
        let straight = await run(evidence(text))
        XCTAssertEqual(paused, "Check the logs before lunch.")
        XCTAssertEqual(straight, text)
    }
}
