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

    func testWhisperListsEveryLanguageItWasTrainedOn() {
        let names = CalmModelText.allLanguages(.small, spoken: ["hi"], systemLanguages: nil)
        XCTAssertEqual(Array(names.prefix(2)), ["Hindi", "English"])
        XCTAssertEqual(names.count, 99)
        XCTAssertTrue(names.contains("Afrikaans"))
        XCTAssertFalse(names.contains("Cantonese"), "Added in Large v3")
        XCTAssertEqual(CalmModelText.allLanguages(.largeV3Turbo, spoken: [], systemLanguages: nil).count, 100)
        XCTAssertEqual(Set(names).count, names.count, "No name appears twice")
        XCTAssertTrue(names.allSatisfy { $0.count > 3 || $0 == "Lao" }, "A code without a name: \(names)")
    }

    func testSearchFindsEveryLanguageTheDetailsList() {
        XCTAssertTrue(ModelPickerCatalog.matches(.rumble2Flash, search: "Cebuano"))
        XCTAssertFalse(ModelPickerCatalog.matches(.parakeetV3, search: "Cebuano"))
        XCTAssertTrue(ModelPickerCatalog.matches(.small, search: "afrikaans"))
        for search in ["whisper Haitian Creole", "Haitian  Creole", "haitian creole small", "jv", "jw"] {
            XCTAssertTrue(ModelPickerCatalog.matches(.small, search: search), search)
        }
        XCTAssertFalse(ModelPickerCatalog.matches(.small, search: "parakeet haitian creole"))
        for size in ModelSize.standardCatalog where !size.isRemotelyHosted {
            for code in size.understoodLanguages(systemLanguages: nil) ?? [] {
                let name = SpokenLanguages.displayName(for: code)
                XCTAssertTrue(ModelPickerCatalog.matches(size, search: name), "\(size.displayName): \(name)")
            }
        }
    }

    func testAppleSpeechIsNotJudgedBeforeMacOSAnswers() throws {
        XCTAssertNil(CalmModelText.misfit(.appleSpeech, spoken: ["no"], systemLanguages: nil))
        XCTAssertNotNil(CalmModelText.misfit(.appleSpeech, spoken: ["hi"], systemLanguages: ["en"]))
        let list = try XCTUnwrap(CalmModelText.languageList(.appleSpeech, spoken: [], systemLanguages: nil))
        XCTAssertTrue(list.hasPrefix("macOS hasn’t said"))
        XCTAssertEqual(CalmModelText.languageList(.appleSpeech, spoken: [], systemLanguages: ["en", "nb"]), "English, Norwegian")
        XCTAssertNotNil(CalmModelText.switching(.appleSpeech))
        XCTAssertNil(CalmModelText.switching(.parakeetV3))
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    func testAppleSpeechFindsNorwegianUnderMacOSsName() {
        let supported = ["en-US", "nb-NO", "de-DE"].map(Locale.init(identifier:))
        XCTAssertEqual(AppleSpeechEngine.bestMatch(for: Locale(identifier: "no"), in: supported)?.identifier, "nb-NO")
        XCTAssertEqual(AppleSpeechEngine.bestMatch(for: Locale(identifier: "de"), in: supported)?.identifier, "de-DE")
        XCTAssertNil(AppleSpeechEngine.bestMatch(for: Locale(identifier: "fr"), in: supported))
        XCTAssertNil(AppleSpeechEngine.bestMatch(for: Locale(identifier: "nn-NO"), in: supported))
    }
    #endif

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
