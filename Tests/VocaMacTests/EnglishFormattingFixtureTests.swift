import XCTest
@testable import VocaMac

/// English punctuation and capitals through the rule stages a Plain app gets
/// at Medium with Smart Cleanup off. Each line of
/// `Fixtures/english-formatting.jsonl` is engine text and what should be typed.
@MainActor
final class EnglishFormattingFixtureTests: XCTestCase {
    private struct Case: Decodable {
        let raw: String
        let expected: String
        let note: String
    }

    func testEnglishFormattingFixture() async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/english-formatting.jsonl")
        let cases = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(Case.self, from: Data($0.utf8))
        }
        XCTAssertFalse(cases.isEmpty)
        let pipeline = DictationOutputPipeline(cleaner: MockTranscriptCleanup(), snippets: SnippetExpander())
        let known: Set<String> = ["logs", "because", "but", "the"]
        for testCase in cases {
            let output = await pipeline.process(
                testCase.raw,
                options: DictationOutputOptions(
                    profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules), snippetList: [],
                    cleanupEnabled: false, rewritingEnabled: false, model: .defaultKind, customPrompt: "",
                    language: "en", autoCapitalize: true, trailingSpace: false,
                    dictionary: DictionaryContext(vocabulary: [], replacements: [], contextTerms: [],
                                                  isKnownWord: { known.contains($0) })
                )
            )
            XCTAssertEqual(output.text, testCase.expected, testCase.note)
        }
    }

    /// A per-app "Formatting only" profile still gets the repair, and History
    /// says so.
    func testFormattingOnlySaysWhatTheRepairDid() async {
        let pipeline = DictationOutputPipeline(cleaner: MockTranscriptCleanup(), snippets: SnippetExpander())
        let output = await pipeline.process(
            "Check the. Logs before lunch.",
            options: DictationOutputOptions(
                profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules, cleanup: .off),
                snippetList: [], cleanupEnabled: true, rewritingEnabled: false, model: .defaultKind, customPrompt: "",
                language: "en", autoCapitalize: true, trailingSpace: false
            )
        )
        XCTAssertEqual(output.text, "Check the logs before lunch.")
        XCTAssertEqual(output.summary, "Formatting only · pause stop joined")
    }
}
