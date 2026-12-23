// ModelLanguageListTests.swift
// VocaMac
//
// The languages the model picker names, and the English suggestion.

import XCTest
@testable import VocaMac

@MainActor
final class ModelLanguageListTests: XCTestCase {

    private func catalog(active: ModelSize? = nil) -> [WhisperModelInfo] {
        ModelSize.standardCatalog.map {
            WhisperModelInfo(size: $0, filePath: nil, isDownloaded: $0 == active, isActive: $0 == active, isSupported: true)
        }
    }

    func testDetailsNameEveryLanguageWithTheUsersFirst() {
        let names = CalmModelText.allLanguages(.parakeetV3, spoken: ["de"], systemLanguages: nil)
        XCTAssertEqual(names.count, 25)
        XCTAssertEqual(Array(names.prefix(2)), ["German", "English"])
        XCTAssertEqual(Set(names).count, names.count, "No language is listed twice")
    }

    func testEveryCatalogModelNamesItsLanguages() {
        for size in ModelSize.standardCatalog where !size.isRemotelyHosted {
            let list = CalmModelText.languageList(size, spoken: [], systemLanguages: nil)
            XCTAssertFalse(list?.isEmpty ?? true, size.displayName)
        }
        XCTAssertNil(CalmModelText.languageList(.customEndpoint, spoken: [], systemLanguages: nil))
    }

    func testWhisperSaysItsListIsNotComplete() throws {
        let list = try XCTUnwrap(CalmModelText.languageList(.small, spoken: ["hi"], systemLanguages: nil))
        XCTAssertTrue(list.hasPrefix("Hindi, English, "))
        XCTAssertTrue(list.contains("others"))
    }

    /// Codes a model lists but the language setting spells differently would
    /// tell people their language isn't understood.
    func testNorwegianSpeakersAreOfferedTheModelsThatKnowIt() {
        XCTAssertTrue(ModelPickerCatalog.fit(of: .rumble2Flash, for: ["no"]).coversAll)
        XCTAssertTrue(ModelPickerCatalog.fit(of: .appleSpeech, for: ["no"], systemLanguages: ["nb", "en"]).coversAll)
        XCTAssertEqual(ModelSize.rumble2FlashLanguages.count, 45)
    }

    func testModelsPageSuggestsWhatOnboardingDoesForEnglish() {
        let models = catalog()
        let suggestion = OnboardingModelGuidance.recommendation(for: ["en"], availableModels: models, memoryGB: 16)
        let picks = CalmModelPicks.speech(languages: ["en"], models: models, systemLanguages: nil, memoryGB: 16)
        XCTAssertEqual(suggestion?.model, .parakeetUnified)
        XCTAssertEqual(picks.first?.model, .parakeetUnified)
    }

    func testAModelInUseStaysTheSuggestionWhenItTies() {
        let picks = CalmModelPicks.speech(
            languages: ["en"], models: catalog(active: .parakeetV3), systemLanguages: nil, memoryGB: 16
        )
        XCTAssertEqual(picks.first?.model, .parakeetV3)
    }
}
