// VocabularyBoostAutoDownloadTests.swift
// VocaMac

import XCTest
@testable import VocaMac

final class VocabularyBoostAutoDownloadTests: XCTestCase {

    private func downloads(
        model: ModelSize? = .parakeetV3, vocabulary: String = "Kubernetes",
        status: VocabularyBoostStatus = .notDownloaded, removed: Bool = false
    ) -> Bool {
        VocabularyBoostStatus.downloadsAutomatically(
            model: model, vocabulary: vocabulary, status: status, removedByUser: removed
        )
    }

    func testParakeetWithAWordToListenForDownloads() {
        XCTAssertTrue(downloads())
    }

    func testOtherEnginesNeverDownload() {
        XCTAssertFalse(downloads(model: .tiny))
        XCTAssertFalse(downloads(model: .appleSpeech))
        XCTAssertFalse(downloads(model: nil))
    }

    func testModelsWithoutWordTimingsNeverDownload() {
        XCTAssertFalse(downloads(model: .cohereTranscribeNano))
        XCTAssertFalse(downloads(model: .senseVoiceNeuralEngine))
    }

    func testFrenchHintLeavesOutTheEnglishBlocklist() {
        XCTAssertEqual(ParakeetService.scriptHint(for: "fr"), .spanish)
        XCTAssertEqual(ParakeetService.scriptHint(for: "fr")?.script, .latin)
        XCTAssertEqual(ParakeetService.scriptHint(for: "ru"), .russian)
        XCTAssertNil(ParakeetService.scriptHint(for: nil))
        XCTAssertNil(ParakeetService.scriptHint(for: "ja"))
    }

    func testNothingToListenForMeansNoDownload() {
        XCTAssertFalse(downloads(vocabulary: ""))
        // Too short for the boost to spot.
        XCTAssertFalse(downloads(vocabulary: "AI"))
    }

    func testRemovedOrFailedOrPresentIsLeftAlone() {
        XCTAssertFalse(downloads(removed: true))
        XCTAssertFalse(downloads(status: .ready))
        XCTAssertFalse(downloads(status: .downloading))
        XCTAssertFalse(downloads(status: .failed("offline")))
    }

    @MainActor
    func testAFailedRemovalCanBeTriedAgain() {
        let (appState, _) = AppState.makeTestState()
        appState.selectedModelSize = ModelSize.cohereTranscribeNano.rawValue
        appState.vocabularyBoostStatus = .removalFailed("disk error")
        XCTAssertTrue(appState.showsVocabularyBoostOption)
        XCTAssertFalse(VocabularyBoostStatus.downloadsAutomatically(
            model: .parakeetV3, vocabulary: "NVIDIA", status: .removalFailed("disk error"), removedByUser: false
        ))
    }
}
