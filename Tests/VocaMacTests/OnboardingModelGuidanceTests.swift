// OnboardingModelGuidanceTests.swift
// VocaMacTests

import XCTest
@testable import VocaMac

final class OnboardingModelGuidanceTests: XCTestCase {
    func testEnglishPrefersCompactEnglishSpecialist() {
        let recommendation = OnboardingModelGuidance.recommendation(
            for: "en",
            availableModels: models([.tiny, .small, .parakeetTdtCtc110m])
        )

        XCTAssertEqual(recommendation?.model, .parakeetTdtCtc110m)
    }

    /// Parakeet Unified had the fewest errors of the Parakeet models on
    /// English; 110M is next when Unified isn't available.
    func testEnglishPrefersParakeetUnifiedThenCompact() {
        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(
                for: "en", availableModels: models([.tiny, .small, .parakeetTdtCtc110m, .parakeetUnified, .parakeetUltra])
            )?.model,
            .parakeetUnified
        )
        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(
                for: ["en"], availableModels: models([.tiny, .small, .parakeetTdtCtc110m, .parakeetUnified]),
                memoryGB: 16
            )?.model,
            .parakeetUnified
        )
    }

    func testOtherParakeetLanguagesUseParakeetV3BeforeWhisper() {
        let available = models([.tiny, .small, .parakeetV3, .parakeetUltra])
        for language in ["it", "nl", "pl", "sv", "uk"] {
            XCTAssertEqual(
                OnboardingModelGuidance.recommendation(for: language, availableModels: available)?.model,
                .parakeetV3, language
            )
        }
        // A language Parakeet doesn't know still gets Whisper.
        XCTAssertEqual(OnboardingModelGuidance.recommendation(for: "hi", availableModels: available)?.model, .small)
        // Specialists keep their languages.
        // Spanish, German and French get Parakeet v3 now that Canary is legacy.
        for language in ["es", "de", "fr"] {
            XCTAssertEqual(
                OnboardingModelGuidance.recommendation(
                    for: language, availableModels: models([.small, .parakeetV3, .nemotronUnified, .canary180mFlash])
                )?.model,
                .parakeetV3, language
            )
        }
    }

    /// Cohere Transcribe can't detect the language, so it is only suggested
    /// to someone who speaks exactly one of its languages.
    func testModelsWithoutLanguageDetectionNeedExactlyOneLanguage() {
        let available = models([.tiny, .small, .largeV3LatestCompact, .cohereTranscribe])
        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(
                for: ["en"], availableModels: available, priority: .accuracy, memoryGB: 16
            )?.model,
            .cohereTranscribe
        )
        for languages in [["en", "fr"], []] {
            XCTAssertNotEqual(
                OnboardingModelGuidance.recommendation(
                    for: languages, availableModels: available, priority: .accuracy, memoryGB: 16
                )?.model,
                .cohereTranscribe, "\(languages)"
            )
        }
        // 4.5 GB doesn't fit half of an 8 GB Mac.
        XCTAssertNotEqual(
            OnboardingModelGuidance.recommendation(
                for: ["en"], availableModels: available, priority: .accuracy, memoryGB: 8
            )?.model,
            .cohereTranscribe
        )
    }

    func testLanguageSpecialistsFollowExplicitCoverage() {
        let available = models([.small, .senseVoiceNeuralEngine, .gigaamV4, .parakeetV3, .canary180mFlash])

        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(for: "ru", availableModels: available)?.model,
            .gigaamV4
        )
        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(for: "ja", availableModels: available)?.model,
            .senseVoiceNeuralEngine
        )
        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(for: "fr", availableModels: available)?.model,
            .parakeetV3
        )
    }

    /// A legacy model keeps working for whoever has it selected, so it can
    /// be in the list, but it is never suggested, not even as the smallest.
    func testLegacyModelsAreNeverSuggested() {
        let available = models([.tiny, .small, .parakeetV3, .canary180mFlash, .medium])
        for priority in SpeechModelPriority.allCases {
            for language in ["es", "de", "fr", "en"] {
                let pick = OnboardingModelGuidance.recommendation(
                    for: [language], availableModels: available, priority: priority, memoryGB: 8
                )?.model
                XCTAssertNotEqual(pick, .canary180mFlash, "\(priority) \(language)")
                XCTAssertNotEqual(pick, .medium, "\(priority) \(language)")
            }
        }
    }

    func testAutomaticAndOtherLanguagesUseMultilingualWhisper() {
        let available = models([.tiny, .small, .parakeetTdtCtc110m])

        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(for: "auto", availableModels: available)?.model,
            .small
        )
        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(for: "hi", availableModels: available)?.model,
            .small
        )
    }

    func testUnsupportedSpecialistFallsBackToSupportedGeneralModel() {
        let available = [
            model(.parakeetV3, isSupported: false),
            model(.canary180mFlash, isSupported: true),
            model(.small, isSupported: true),
            model(.tiny, isSupported: true),
        ]

        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(for: "de", availableModels: available)?.model,
            .small
        )
    }

    func testBundledTinyIsLastResort() {
        XCTAssertEqual(
            OnboardingModelGuidance.recommendation(
                for: "en",
                availableModels: models([.tiny])
            )?.model,
            .tiny
        )
    }

    private func models(_ sizes: [ModelSize]) -> [WhisperModelInfo] {
        sizes.map { model($0, isSupported: true) }
    }

    private func model(_ size: ModelSize, isSupported: Bool) -> WhisperModelInfo {
        WhisperModelInfo(
            size: size,
            filePath: nil,
            isDownloaded: size == .tiny,
            isActive: false,
            isSupported: isSupported
        )
    }
}
