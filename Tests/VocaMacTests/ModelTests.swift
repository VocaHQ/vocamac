// ModelTests.swift
// VocaMac Tests
//
// Tests for data models: SystemInfo, ModelSize, ModelManager,
// WhisperModelInfo, TranscriptionResult, AppStatus, ActivationMode.

import XCTest
import ServiceManagement
@testable import VocaMac

// MARK: - SystemInfo Tests

final class SystemInfoTests: XCTestCase {

    func testDetectSystemCapabilities() {
        let capabilities = SystemInfo.detect()
        XCTAssertGreaterThan(capabilities.physicalMemoryGB, 0)
        XCTAssertGreaterThan(capabilities.coreCount, 0)
        XCTAssertFalse(capabilities.processorName.isEmpty)
    }

    func testModelRecommendationAppleSilicon() {
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: true, memoryGB: 4), .tiny)
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: true, memoryGB: 8), .base)
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: true, memoryGB: 16), .small)
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: true, memoryGB: 24), .largeV3LatestTurboCompact)
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: true, memoryGB: 48), .largeV3Latest)
    }

    func testModelRecommendationIntel() {
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: false, memoryGB: 8), .tiny)
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: false, memoryGB: 16), .base)
        XCTAssertEqual(SystemInfo.recommendModel(isAppleSilicon: false, memoryGB: 32), .small)
    }

    func testRecommendedThreadCount() {
        let threads = SystemInfo.recommendedThreadCount
        XCTAssertGreaterThanOrEqual(threads, 2)
        XCTAssertLessThanOrEqual(threads, 8)
    }

    func testModelIdentifier() {
        XCTAssertFalse(SystemInfo.modelIdentifier.isEmpty)
    }

    func testSummaryDescription() {
        let capabilities = SystemInfo.detect()
        let summary = capabilities.summaryDescription
        XCTAssertTrue(summary.contains("Processor:"))
        XCTAssertTrue(summary.contains("Architecture:"))
        XCTAssertTrue(summary.contains("Memory:"))
        XCTAssertTrue(summary.contains("Cores:"))
        XCTAssertTrue(summary.contains("Metal:"))
        XCTAssertTrue(summary.contains("Recommended Model:"))
    }

    // The gate tests pass explicit estimates rather than catalog models, so
    // they keep testing the gate when a model's measured estimate changes.

    func testCanFitModelRejectsWhenPhysicalMemoryIsTooLow() {
        XCTAssertFalse(
            SystemInfo.canFitInMemory(
                requiredGB: 6,
                physicalMemoryGB: 4,
                availableBytes: UInt64(64) * 1024 * 1024 * 1024
            )
        )
    }

    func testCanFitModelRejectsWhenAvailableMemoryIsTooLow() {
        XCTAssertFalse(
            SystemInfo.canFitModelInMemory(
                .base,
                physicalMemoryGB: 16,
                availableBytes: 64 * 1024 * 1024
            )
        )
    }

    func testCanFitModelCreditsTheOutgoingModelsMemory() {
        // Switching Parakeet -> a Whisper model that only fits once Parakeet
        // has been unloaded. The outgoing model is still resident when the
        // gate runs, so without the credit this switch was refused outright.
        let availableBytes: UInt64 = 1024 * 1024 * 1024
        XCTAssertFalse(
            SystemInfo.canFitInMemory(
                requiredGB: 1.5,
                physicalMemoryGB: 16,
                availableBytes: availableBytes
            )
        )
        XCTAssertTrue(
            SystemInfo.canFitInMemory(
                requiredGB: 1.5,
                freeingGB: 1.0,
                physicalMemoryGB: 16,
                availableBytes: availableBytes
            )
        )
    }

    func testCanFitModelStillRejectsWhatPhysicalMemoryCannotHold() {
        // The credit is against free memory only; it must not let a model
        // through that installed RAM cannot hold at all.
        XCTAssertFalse(
            SystemInfo.canFitInMemory(
                requiredGB: 6,
                freeingGB: 64,
                physicalMemoryGB: 4,
                availableBytes: UInt64(64) * 1024 * 1024 * 1024
            )
        )
    }

    func testCanFitModelAllowsWhenAvailableIsUnknown() {
        XCTAssertTrue(
            SystemInfo.canFitModelInMemory(
                .tiny,
                physicalMemoryGB: 8,
                availableBytes: 0
            )
        )
    }

    func testCanFitModelAllowsWhenPhysicalAndAvailableAreEnough() {
        let required = UInt64((ModelSize.base.ramRequiredGB * 1024 * 1024 * 1024).rounded(.up))
        XCTAssertTrue(
            SystemInfo.canFitModelInMemory(
                .base,
                physicalMemoryGB: 16,
                availableBytes: required
            )
        )
    }
}

// MARK: - ModelSize Tests

final class ModelSizeTests: XCTestCase {

    func testModelSizesHavePositiveFileSizes() {
        for size in ModelSize.allCases where !size.isSystemManaged {
            XCTAssertGreaterThan(size.fileSizeBytes, 0)
        }
    }

    func testSystemManagedModelsReportNoDownloadSize() {
        for size in ModelSize.allCases where size.isSystemManaged {
            XCTAssertEqual(size.fileSizeBytes, 0)
            XCTAssertFalse(size.fileSizeDescription.isEmpty)
        }
        XCTAssertEqual(ModelSize.appleSpeech.fileSizeDescription, "Managed by macOS")
        XCTAssertEqual(ModelSize.customEndpoint.fileSizeDescription, "Remote endpoint")
    }

    func testFileSizeDescription() {
        for size in ModelSize.allCases {
            XCTAssertFalse(size.fileSizeDescription.isEmpty)
        }
    }

    func testDisplayNames() {
        for size in ModelSize.allCases {
            XCTAssertFalse(size.displayName.isEmpty)
        }
    }

    func testRAMRequirementsPositive() {
        for size in ModelSize.allCases {
            XCTAssertGreaterThan(size.ramRequiredGB, 0)
        }
    }

    func testQualityDescriptions() {
        for size in ModelSize.allCases {
            XCTAssertFalse(size.qualityDescription.isEmpty)
        }
    }

    func testRelativeSpeedsPositive() {
        for size in ModelSize.allCases {
            XCTAssertGreaterThan(size.relativeSpeed, 0)
        }
    }

    func testAllCasesCount() {
        XCTAssertEqual(ModelSize.allCases.count, 33)
    }

    func testRawValues() {
        XCTAssertEqual(ModelSize.tiny.rawValue, "tiny")
        XCTAssertEqual(ModelSize.base.rawValue, "base")
        XCTAssertEqual(ModelSize.small.rawValue, "small")
        XCTAssertEqual(ModelSize.smallCompact.rawValue, "small_216MB")
        XCTAssertEqual(ModelSize.largeV3LatestTurboCompact.rawValue, "large-v3-v20240930_turbo_632MB")
        XCTAssertEqual(ModelSize.distilLargeV3Compact.rawValue, "distil-large-v3_594MB")
        XCTAssertEqual(ModelSize.distilLargeV3TurboCompact.rawValue, "distil-large-v3_turbo_600MB")
        XCTAssertEqual(ModelSize.largeV3LatestCompact.rawValue, "large-v3-v20240930_626MB")
        XCTAssertEqual(ModelSize.largeV3Latest.rawValue, "large-v3-v20240930")
        XCTAssertEqual(ModelSize.largeV3LatestTurbo.rawValue, "large-v3-v20240930_turbo")
        XCTAssertEqual(ModelSize.largeV3.rawValue, "large-v3")
        XCTAssertEqual(ModelSize.largeV3Turbo.rawValue, "large-v3_turbo")
        XCTAssertEqual(ModelSize.medium.rawValue, "medium")
        XCTAssertEqual(ModelSize.vocaHinglish.rawValue, "voca-hinglish")
        XCTAssertEqual(ModelSize.parakeetUltra.rawValue, "parakeet-ultra")
        XCTAssertEqual(ModelSize.parakeetV3.rawValue, "parakeet-tdt-0.6b-v3")
        XCTAssertEqual(ModelSize.parakeetRedux.rawValue, "parakeet-redux")
        XCTAssertEqual(ModelSize.parakeetV2.rawValue, "parakeet-tdt-0.6b-v2")
        XCTAssertEqual(ModelSize.parakeetUnified.rawValue, "parakeet-unified-en-0.6b")
        XCTAssertEqual(ModelSize.parakeetTdtCtc110m.rawValue, "parakeet-tdt-ctc-110m")
        XCTAssertEqual(ModelSize.appleSpeech.rawValue, "apple-speech")
        XCTAssertEqual(ModelSize.moonshineTiny.rawValue, "moonshine-v2-tiny-en")
        XCTAssertEqual(ModelSize.moonshineBase.rawValue, "moonshine-v2-base-en")
        XCTAssertEqual(ModelSize.senseVoiceSmall.rawValue, "sense-voice-small")
        XCTAssertEqual(ModelSize.gigaamV3.rawValue, "gigaam-v3-russian")
        XCTAssertEqual(ModelSize.canary180mFlash.rawValue, "canary-180m-flash")
        XCTAssertEqual(ModelSize.qwen3Asr06B.rawValue, "qwen3-asr-0.6b")
    }

    func testStandardCatalogExcludesLegacyMedium() {
        XCTAssertFalse(ModelSize.standardCatalog.contains(.medium))
        XCTAssertTrue(ModelSize.medium.isLegacy)
    }

    /// Canary 180M Flash is superseded by Nemotron Unified: hidden from the
    /// catalog, but still a valid stored choice that loads as before.
    func testCanaryIsLegacyButStillUsable() {
        XCTAssertFalse(ModelSize.standardCatalog.contains(.canary180mFlash))
        XCTAssertTrue(ModelSize.canary180mFlash.isLegacy)
        XCTAssertEqual(ModelSize(rawValue: "canary-180m-flash"), .canary180mFlash)
        XCTAssertEqual(ModelSize.canary180mFlash.engine, .sherpaOnnx)
        XCTAssertNotNil(SherpaModelCatalog.spec(for: .canary180mFlash))
        XCTAssertTrue(ModelSize.standardCatalog.allSatisfy { !$0.isLegacy })
    }

    func testStandardCatalogIncludesNewEngines() {
        XCTAssertEqual(ModelSize.standardCatalog.first, .parakeetUltra)
        XCTAssertTrue(ModelSize.standardCatalog.contains(.parakeetV3))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.smallCompact))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.largeV3Compact))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.parakeetUnified))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.parakeetTdtCtc110m))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.appleSpeech))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.moonshineTiny))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.senseVoiceNeuralEngine))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.gigaamV4))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.qwen3Asr06B))
        XCTAssertTrue(ModelSize.standardCatalog.contains(.vocaHinglish))
    }

    /// The December 2026 review hid models another entry covers. Each keeps
    /// its raw value, engine and download, names its replacement, and the
    /// replacement is itself offered.
    func testRetiredModelsStayLoadableAndNameAnOfferedReplacement() {
        let retired: [ModelSize] = [
            .parakeetV2, .parakeetRedux, .distilLargeV3Compact, .distilLargeV3TurboCompact,
            .largeV3LatestCompact, .largeV3Latest, .senseVoiceSmall, .gigaamV3,
        ]
        for size in retired {
            XCTAssertTrue(size.isLegacy, size.rawValue)
            XCTAssertFalse(size.isSuggestible, size.rawValue)
            XCTAssertFalse(ModelSize.standardCatalog.contains(size), size.rawValue)
            XCTAssertEqual(ModelSize(rawValue: size.rawValue), size)
            let replacement = try? XCTUnwrap(size.replacement, size.rawValue)
            XCTAssertTrue(replacement.map(ModelSize.standardCatalog.contains) ?? false, size.rawValue)
        }
        XCTAssertNotNil(SherpaModelCatalog.spec(for: .senseVoiceSmall))
        XCTAssertNotNil(SherpaModelCatalog.spec(for: .gigaamV3))
        XCTAssertEqual(ParakeetService.modelVersion(for: .parakeetV2), .v2)
        XCTAssertEqual(ParakeetService.modelVersion(for: .parakeetRedux), .redux)
    }

    func testRetiredRowsSayWhatReplacesThem() {
        XCTAssertEqual(CalmModelText.variant(.parakeetV2), "Legacy")
        XCTAssertEqual(CalmModelText.retired(.parakeetV2), "No longer offered. Parakeet Unified (English) replaces it.")
        XCTAssertEqual(CalmModelText.retired(.senseVoiceSmall), "No longer offered. SenseVoice Neural Engine (Chinese +4) replaces it.")
        XCTAssertEqual(CalmModelText.variant(.senseVoiceNeuralEngine), "Neural Engine")
        XCTAssertNil(CalmModelText.retired(.parakeetUnified))
    }

    func testNewModelsAreWired() {
        XCTAssertEqual(ModelSize(rawValue: "large-v3_947MB"), .largeV3Compact)
        XCTAssertEqual(ModelSize.largeV3Compact.engine, .whisperKit)
        XCTAssertTrue(ModelSize.largeV3Compact.translatesToEnglish)
        XCTAssertTrue(ModelSize.largeV3Compact.hasPalettizedWeights)
        XCTAssertEqual(WhisperService.modelSize(fromName: "openai_whisper-large-v3_947MB"), .largeV3Compact)

        XCTAssertEqual(ModelSize(rawValue: "gigaam-v4-ru-en"), .gigaamV4)
        XCTAssertEqual(ModelSize.gigaamV4.engine, .sherpaOnnx)
        XCTAssertEqual(ModelSize.gigaamV4.languageCoverage, .only(["ru", "en"]))
        let spec = try? XCTUnwrap(SherpaModelCatalog.spec(for: .gigaamV4))
        XCTAssertEqual(spec?.requiredFiles, ["tokens.txt", "encoder.int8.onnx", "decoder.onnx", "joiner.onnx"])
        XCTAssertEqual(spec?.bindsLanguageAtLoadTime, false)
        XCTAssertEqual(spec?.needsOneLanguage, false)
    }

    func testOnlyHinglishPinsItsDecoderLanguage() {
        XCTAssertEqual(ModelSize.vocaHinglish.pinnedLanguage, "en")
        XCTAssertEqual(ModelSize.vocaHinglish.engine, .whisperKit)
        for size in ModelSize.allCases where size != .vocaHinglish {
            XCTAssertNil(size.pinnedLanguage, size.rawValue)
        }
    }

    func testOnlyHinglishSkipsTheVocabularyPrompt() {
        XCTAssertFalse(ModelSize.vocaHinglish.acceptsVocabularyPrompt)
        for size in ModelSize.allCases where size != .vocaHinglish {
            XCTAssertTrue(size.acceptsVocabularyPrompt, size.rawValue)
        }
    }

    func testEngineAssignment() {
        XCTAssertEqual(ModelSize.parakeetUltra.engine, .parakeet)
        XCTAssertEqual(ModelSize.parakeetV3.engine, .parakeet)
        XCTAssertEqual(ModelSize.parakeetRedux.engine, .parakeet)
        XCTAssertEqual(ModelSize.parakeetV2.engine, .parakeet)
        XCTAssertEqual(ModelSize.parakeetUnified.engine, .parakeet)
        XCTAssertEqual(ModelSize.parakeetTdtCtc110m.engine, .parakeet)
        XCTAssertEqual(ModelSize.appleSpeech.engine, .appleSpeech)
        XCTAssertEqual(ModelSize.moonshineTiny.engine, .sherpaOnnx)
        XCTAssertEqual(ModelSize.moonshineBase.engine, .sherpaOnnx)
        XCTAssertEqual(ModelSize.senseVoiceSmall.engine, .sherpaOnnx)
        XCTAssertEqual(ModelSize.gigaamV3.engine, .sherpaOnnx)
        XCTAssertEqual(ModelSize.gigaamV4.engine, .sherpaOnnx)
        XCTAssertEqual(ModelSize.canary180mFlash.engine, .sherpaOnnx)
        XCTAssertEqual(ModelSize.qwen3Asr06B.engine, .sherpaOnnx)

        // Everything else is a WhisperKit model.
        let whisperCases = ModelSize.allCases.filter { $0.engine == .whisperKit }
        XCTAssertEqual(whisperCases.count, 15)
    }

    func testParakeetModelVersionMapping() {
        XCTAssertEqual(ParakeetService.modelVersion(for: .parakeetUltra), .ultra)
        XCTAssertEqual(ParakeetService.modelVersion(for: .parakeetV3), .v3)
        XCTAssertEqual(ParakeetService.modelVersion(for: .parakeetRedux), .redux)
        XCTAssertEqual(ParakeetService.modelVersion(for: .parakeetV2), .v2)
        XCTAssertEqual(ParakeetService.modelVersion(for: .parakeetTdtCtc110m), .tdtCtc110m)
        XCTAssertNil(ParakeetService.modelVersion(for: .parakeetUnified), "Unified is not a TDT model")
        XCTAssertNil(ParakeetService.modelVersion(for: .tiny))
    }

    func testEngineCapabilities() {
        XCTAssertTrue(TranscriptionEngine.whisperKit.supportsTranslation)
        XCTAssertTrue(TranscriptionEngine.whisperKit.supportsCustomVocabulary)
        XCTAssertFalse(TranscriptionEngine.parakeet.supportsTranslation)
        XCTAssertFalse(TranscriptionEngine.appleSpeech.supportsTranslation)
    }
}

// MARK: - TranscriptionRouter Tests

final class TranscriptionRouterTests: XCTestCase {

    func testEngineResolutionFromIdentifier() {
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: nil), .whisperKit)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "openai_whisper-tiny"), .whisperKit)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "tiny"), .whisperKit)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "parakeet-tdt-0.6b-v3"), .parakeet)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "parakeet-tdt-0.6b-v2"), .parakeet)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "parakeet-tdt-ctc-110m"), .parakeet)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "apple-speech"), .appleSpeech)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "unknown-model"), .whisperKit)
    }

    func testRouterStartsWithWhisperKitEngine() {
        let router = TranscriptionRouter()
        XCTAssertEqual(router.activeEngine, .whisperKit)
        XCTAssertFalse(router.isModelLoaded)
        XCTAssertNil(router.loadedModelName)
    }

    func testEngineResolutionForSherpaModels() {
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "moonshine-v2-tiny-en"), .sherpaOnnx)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "moonshine-v2-base-en"), .sherpaOnnx)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "sense-voice-small"), .sherpaOnnx)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "gigaam-v3-russian"), .sherpaOnnx)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "canary-180m-flash"), .sherpaOnnx)
        XCTAssertEqual(TranscriptionRouter.engine(forModelIdentifier: "qwen3-asr-0.6b"), .sherpaOnnx)
    }
}

// MARK: - SherpaModelCatalog Tests

final class SherpaModelCatalogTests: XCTestCase {

    func testEverySherpaModelHasASpec() {
        for size in ModelSize.allCases where size.engine == .sherpaOnnx {
            XCTAssertNotNil(SherpaModelCatalog.spec(for: size), "\(size.rawValue) is missing a catalog spec")
        }
    }

    func testNonSherpaModelsHaveNoSpec() {
        for size in ModelSize.allCases where size.engine != .sherpaOnnx {
            XCTAssertNil(SherpaModelCatalog.spec(for: size))
        }
    }

    func testSpecsAreWellFormed() {
        for spec in SherpaModelCatalog.specs {
            XCTAssertEqual(spec.size.engine, .sherpaOnnx)
            XCTAssertEqual(spec.archiveURL.host, "github.com")
            XCTAssertTrue(spec.archiveURL.lastPathComponent.hasSuffix(".tar.bz2"))
            XCTAssertEqual(spec.archiveURL.lastPathComponent, spec.directoryName + ".tar.bz2")
            XCTAssertFalse(spec.requiredFiles.isEmpty)
            if case .qwen3Asr = spec.kind {
                XCTAssertFalse(spec.requiredFiles.contains(spec.tokensFile))
            } else {
                XCTAssertTrue(spec.requiredFiles.contains(spec.tokensFile))
            }
        }
    }

    func testQwen3UsesPinnedInt8ArtifactAndCompleteTokenizer() throws {
        let spec = try XCTUnwrap(SherpaModelCatalog.spec(for: .qwen3Asr06B))
        XCTAssertEqual(
            spec.archiveURL.lastPathComponent,
            "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25.tar.bz2"
        )
        XCTAssertEqual(
            spec.sha256,
            "393f8a14e2f5fb96746aaab342997a40641001fbd5bf9592a080a8329178ee96"
        )
        XCTAssertTrue(spec.requiredFiles.contains("tokenizer/tokenizer_config.json"))
        XCTAssertTrue(spec.requiredFiles.contains("tokenizer/merges.txt"))
        XCTAssertTrue(spec.requiredFiles.contains("tokenizer/vocab.json"))
    }

    func testCohereTranscribeIsPinnedAndNeedsItsEncoderWeights() throws {
        let spec = try XCTUnwrap(SherpaModelCatalog.spec(for: .cohereTranscribe))
        XCTAssertEqual(
            spec.archiveURL.lastPathComponent,
            "sherpa-onnx-cohere-transcribe-14-lang-int8-2026-04-01.tar.bz2"
        )
        XCTAssertEqual(spec.sha256, "bd582588d50685a795dcd2807ab77e11361b8312d96c53884682def45ab4206d")
        // The encoder's weights live in a second file; without it the model
        // fails to load after a partial extract.
        XCTAssertTrue(spec.requiredFiles.contains("encoder.int8.onnx.data"))
        XCTAssertTrue(spec.bindsLanguageAtLoadTime)
        XCTAssertTrue(ModelSize.cohereTranscribe.needsOneLanguage)
        XCTAssertTrue(ModelSize.canary180mFlash.needsOneLanguage)
        XCTAssertFalse(ModelSize.qwen3Asr06B.needsOneLanguage)
        XCTAssertFalse(ModelSize.parakeetV3.needsOneLanguage)
        XCTAssertEqual(ModelSize.cohereTranscribe.languageCoverage,
                       .only(["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]))
        XCTAssertEqual(ModelSize.cohereTranscribe.creator, .cohere)
        XCTAssertTrue(ModelSize.standardCatalog.contains(.cohereTranscribe))
    }
}

// MARK: - ModelManager Tests

final class ModelManagerTests: XCTestCase {

    func testWhisperKitModelNames() {
        let manager = ModelManager()
        XCTAssertEqual(manager.whisperKitModelName(for: .tiny), "openai_whisper-tiny")
        XCTAssertEqual(manager.whisperKitModelName(for: .base), "openai_whisper-base")
        XCTAssertEqual(manager.whisperKitModelName(for: .small), "openai_whisper-small")
        XCTAssertEqual(manager.whisperKitModelName(for: .smallCompact), "openai_whisper-small_216MB")
        XCTAssertEqual(manager.whisperKitModelName(for: .largeV3LatestTurboCompact), "openai_whisper-large-v3-v20240930_turbo_632MB")
        XCTAssertEqual(manager.whisperKitModelName(for: .distilLargeV3Compact), "distil-whisper_distil-large-v3_594MB")
        XCTAssertEqual(manager.whisperKitModelName(for: .distilLargeV3TurboCompact), "distil-whisper_distil-large-v3_turbo_600MB")
        XCTAssertEqual(manager.whisperKitModelName(for: .largeV3LatestCompact), "openai_whisper-large-v3-v20240930_626MB")
        XCTAssertEqual(manager.whisperKitModelName(for: .largeV3Latest), "openai_whisper-large-v3-v20240930")
        XCTAssertEqual(manager.whisperKitModelName(for: .largeV3LatestTurbo), "openai_whisper-large-v3-v20240930_turbo")
        XCTAssertEqual(manager.whisperKitModelName(for: .largeV3), "openai_whisper-large-v3")
        XCTAssertEqual(manager.whisperKitModelName(for: .largeV3Turbo), "openai_whisper-large-v3_turbo")
        XCTAssertEqual(manager.whisperKitModelName(for: .medium), "openai_whisper-medium")
        XCTAssertEqual(manager.whisperKitModelName(for: .vocaHinglish), "vocahq_voca-hinglish_820MB")
    }

    func testFineTunesDownloadFromTheCommunityRepo() {
        let manager = ModelManager()
        XCTAssertEqual(manager.whisperKitRepo(for: .tiny), "argmaxinc/whisperkit-coreml")
        XCTAssertEqual(manager.whisperKitRepo(for: .largeV3LatestTurbo), "argmaxinc/whisperkit-coreml")
        XCTAssertEqual(manager.whisperKitRepo(for: .vocaHinglish), ModelManager.communityModelRepo)
    }

    func testHinglishSharesCompactLargeV3DeviceSupport() {
        let manager = ModelManager()
        XCTAssertEqual(ModelSize.vocaHinglish.whisperKitBaseModel, .largeV3LatestCompact)
        XCTAssertEqual(
            manager.isModelSupported(.vocaHinglish),
            manager.isModelSupported(.largeV3LatestCompact)
        )
    }

    func testCompactSmallSharesSmallDeviceSupport() {
        let manager = ModelManager()
        XCTAssertEqual(ModelSize.smallCompact.whisperKitBaseModel, .small)
        XCTAssertEqual(manager.isModelSupported(.smallCompact), manager.isModelSupported(.small))
        XCTAssertEqual(manager.whisperKitRepo(for: .smallCompact), "argmaxinc/whisperkit-coreml")
    }

    func testCompactSmallIdentifierRoundTrips() {
        let manager = ModelManager()
        let identifier = manager.modelIdentifier(for: .smallCompact)
        XCTAssertEqual(manager.modelSize(from: identifier), .smallCompact)
        XCTAssertEqual(WhisperService().modelSizeFromName(identifier), .smallCompact)
        XCTAssertEqual(WhisperService().modelSizeFromName("openai_whisper-small"), .small)
    }

    func testCompactSmallIsPalettizedAndKeepsWhisperLanguages() {
        XCTAssertTrue(ModelSize.smallCompact.hasPalettizedWeights)
        XCTAssertEqual(ModelSize.smallCompact.languageCoverage, .broad)
        XCTAssertTrue(ModelSize.smallCompact.translatesToEnglish)
        XCTAssertLessThan(ModelSize.smallCompact.fileSizeBytes, ModelSize.small.fileSizeBytes / 2)
    }

    func testReduxUsesItsMeasuredMemoryNotItsDownloadSize() {
        // Warm: 3.83 GB measured, plus the usual 25%. This is also what a
        // switch away from Redux credits as freed, so it must not carry the
        // compile peak.
        XCTAssertEqual(ModelSize.parakeetRedux.ramRequiredGB, 5.0)
        // First load: 4.8 GB with the Neural Engine compile, plus 25%.
        XCTAssertEqual(ModelSize.parakeetRedux.firstLoadRAMRequiredGB, 6.0)
        XCTAssertGreaterThan(ModelSize.parakeetRedux.ramRequiredGB, ModelSize.parakeetV3.ramRequiredGB)
    }

    func testReduxIsAV3DerivativeGatedToMacOS15() {
        XCTAssertEqual(ModelSize.parakeetRedux.languageCoverage, .only(ModelSize.parakeetV3Languages))
        XCTAssertLessThan(ModelSize.parakeetRedux.fileSizeBytes, ModelSize.parakeetV3.fileSizeBytes / 2)
        if #available(macOS 15.0, *) {
            XCTAssertTrue(ModelSize.parakeetRedux.isAvailableOnThisSystem)
        } else {
            XCTAssertFalse(ModelSize.parakeetRedux.isAvailableOnThisSystem)
        }
    }

    func testHinglishIdentifierRoundTrips() {
        let manager = ModelManager()
        let identifier = manager.modelIdentifier(for: .vocaHinglish)
        XCTAssertEqual(manager.modelSize(from: identifier), .vocaHinglish)
        XCTAssertEqual(WhisperService().modelSizeFromName(identifier), .vocaHinglish)
    }

    func testModelSizeFromWhisperKitNameUsesExactVariant() {
        let manager = ModelManager()
        XCTAssertEqual(manager.modelSize(from: "openai_whisper-large-v3-v20240930"), .largeV3Latest)
        XCTAssertEqual(manager.modelSize(from: "openai_whisper-large-v3-v20240930_626MB"), .largeV3LatestCompact)
        XCTAssertEqual(manager.modelSize(from: "openai_whisper-large-v3"), .largeV3)
        XCTAssertEqual(manager.modelSize(from: "openai_whisper-large-v3_turbo"), .largeV3Turbo)
        XCTAssertNil(manager.modelSize(from: "openai_whisper-large-v3-v20240930_extra"))
    }

    func testModelIdentifiersForNonWhisperEngines() {
        let manager = ModelManager()
        XCTAssertEqual(manager.modelIdentifier(for: .parakeetUltra), "parakeet-ultra")
        XCTAssertEqual(manager.modelIdentifier(for: .parakeetV3), "parakeet-tdt-0.6b-v3")
        XCTAssertEqual(manager.modelIdentifier(for: .parakeetV2), "parakeet-tdt-0.6b-v2")
        XCTAssertEqual(manager.modelIdentifier(for: .parakeetUnified), "parakeet-unified-en-0.6b")
        XCTAssertEqual(manager.modelIdentifier(for: .parakeetTdtCtc110m), "parakeet-tdt-ctc-110m")
        XCTAssertEqual(manager.modelIdentifier(for: .appleSpeech), "apple-speech")
        XCTAssertEqual(manager.modelIdentifier(for: .tiny), "openai_whisper-tiny")

        XCTAssertEqual(manager.modelSize(from: "parakeet-ultra"), .parakeetUltra)
        XCTAssertEqual(manager.modelSize(from: "parakeet-tdt-0.6b-v3"), .parakeetV3)
        XCTAssertEqual(manager.modelSize(from: "parakeet-tdt-0.6b-v2"), .parakeetV2)
        XCTAssertEqual(manager.modelSize(from: "parakeet-unified-en-0.6b"), .parakeetUnified)
        XCTAssertEqual(manager.modelSize(from: "parakeet-tdt-ctc-110m"), .parakeetTdtCtc110m)
        XCTAssertEqual(manager.modelSize(from: "apple-speech"), .appleSpeech)
    }

    func testAppleSpeechIsSystemManaged() {
        let manager = ModelManager()
        // System-managed assets always report as downloaded and have no
        // local folder for the app to manage.
        XCTAssertTrue(manager.isModelDownloaded(.appleSpeech))
        XCTAssertNil(manager.modelFolder(for: .appleSpeech))
    }

    func testUsableCoreMLComponentRequiresWeights() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let component = root.appendingPathComponent("AudioEncoder.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(
            at: component,
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: component.appendingPathComponent("metadata.json"))
        try Data("mil".utf8).write(to: component.appendingPathComponent("model.mil"))

        XCTAssertFalse(ModelManager.hasUsableCoreMLComponent(at: component))

        let weights = component.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: weights.appendingPathComponent("weight.bin"))

        XCTAssertTrue(ModelManager.hasUsableCoreMLComponent(at: component))
    }

    func testDownloadedModelsReturnsArray() {
        let manager = ModelManager()
        let downloaded = manager.downloadedModels()
        XCTAssertGreaterThanOrEqual(downloaded.count, 0)
    }

    func testDiskUsageDescriptionNotEmpty() {
        let manager = ModelManager()
        XCTAssertFalse(manager.diskUsageDescription().isEmpty)
    }

    func testTotalDiskUsageNonNegative() {
        let manager = ModelManager()
        XCTAssertGreaterThanOrEqual(manager.totalDiskUsage(), 0)
    }

    func testDiskUsageIsCachedBetweenReads() {
        let manager = ModelManager()

        // Warm the cache, then confirm repeated reads agree. The settings UI
        // calls this from a view body, so the cached path must be stable.
        let first = manager.totalDiskUsage()
        for _ in 0..<50 {
            XCTAssertEqual(manager.totalDiskUsage(), first)
        }
    }

    func testInvalidatingDiskUsageCacheStillReportsUsage() {
        let manager = ModelManager()
        let measured = manager.totalDiskUsage()

        manager.invalidateDiskUsageCache()

        // Nothing changed on disk, so a fresh measurement must agree with the
        // cached one — this guards the cache against reporting a stale zero.
        XCTAssertEqual(manager.totalDiskUsage(), measured)
    }
}

// MARK: - WhisperModelInfo Tests

final class WhisperModelInfoTests: XCTestCase {

    func testStatusDescription() {
        var model = WhisperModelInfo(
            size: .tiny, filePath: nil, isDownloaded: false,
            isActive: false, isSupported: true
        )
        XCTAssertEqual(model.statusDescription, "Not Downloaded")

        model.isDownloaded = true
        XCTAssertEqual(model.statusDescription, "Downloaded")

        model.isActive = true
        XCTAssertEqual(model.statusDescription, "Active")

        model.isActive = false
        model.downloadProgress = 0.5
        XCTAssertEqual(model.statusDescription, "Downloading (50%)")
    }

    func testLoadingState() {
        var model = WhisperModelInfo(
            size: .base, filePath: nil, isDownloaded: true,
            isActive: false, isSupported: true
        )
        model.isLoading = true
        XCTAssertEqual(model.statusDescription, "Loading…")
        XCTAssertEqual(model.statusIconName, "arrow.trianglehead.2.clockwise")
    }

    func testDefaultIsLoading() {
        let model = WhisperModelInfo(
            size: .tiny, filePath: nil, isDownloaded: false,
            isActive: false, isSupported: true
        )
        XCTAssertFalse(model.isLoading)
    }

    func testStatusIcon() {
        var model = WhisperModelInfo(
            size: .base, filePath: nil, isDownloaded: false,
            isActive: false, isSupported: true
        )
        XCTAssertEqual(model.statusIconName, "arrow.down.to.line")

        model.isDownloaded = true
        XCTAssertEqual(model.statusIconName, "checkmark.circle")

        model.isActive = true
        XCTAssertEqual(model.statusIconName, "checkmark.circle.fill")

        model.isActive = false
        model.downloadProgress = 0.3
        XCTAssertEqual(model.statusIconName, "arrow.down.circle")
    }

    func testIDMatchesSize() {
        let model = WhisperModelInfo(
            size: .small, filePath: nil, isDownloaded: false,
            isActive: false, isSupported: true
        )
        XCTAssertEqual(model.id, "small")
    }
}

// MARK: - TranscriptionResult Tests

final class VocaTranscriptionTests: XCTestCase {

    func testCreationPreservesValues() {
        let result = VocaTranscription(
            text: "Hello world", duration: 1.5,
            detectedLanguage: "en", audioLengthSeconds: 3.0, modelUsed: .tiny
        )
        XCTAssertEqual(result.text, "Hello world")
        XCTAssertEqual(result.duration, 1.5)
        XCTAssertEqual(result.detectedLanguage, "en")
        XCTAssertEqual(result.audioLengthSeconds, 3.0)
        XCTAssertEqual(result.modelUsed, .tiny)
    }

    func testUniqueID() {
        let r1 = VocaTranscription(
            text: "Hello", duration: 1.0,
            detectedLanguage: "en", audioLengthSeconds: 2.0, modelUsed: .tiny
        )
        let r2 = VocaTranscription(
            text: "Hello", duration: 1.0,
            detectedLanguage: "en", audioLengthSeconds: 2.0, modelUsed: .tiny
        )
        XCTAssertNotEqual(r1.id, r2.id)
    }
}

// MARK: - AppStatus Tests

final class AppStatusTests: XCTestCase {

    func testRawValues() {
        XCTAssertEqual(AppStatus.idle.rawValue, "idle")
        XCTAssertEqual(AppStatus.recording.rawValue, "recording")
        XCTAssertEqual(AppStatus.processing.rawValue, "processing")
        XCTAssertEqual(AppStatus.error.rawValue, "error")
    }
}

// MARK: - ActivationMode Tests

final class ActivationModeTests: XCTestCase {

    func testDisplayNames() {
        for mode in ActivationMode.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
        }
    }

    func testDescriptions() {
        for mode in ActivationMode.allCases {
            XCTAssertFalse(mode.description.isEmpty)
        }
    }

    func testActivationModeCaseCount() {
        XCTAssertEqual(ActivationMode.allCases.count, 2)
    }

    func testRawValues() {
        XCTAssertEqual(ActivationMode.pushToTalk.rawValue, "pushToTalk")
        XCTAssertEqual(ActivationMode.doubleTapToggle.rawValue, "doubleTapToggle")
    }
}

// MARK: - Reclaimable memory probe

final class ReclaimableMemoryTests: XCTestCase {
    private let gb: UInt64 = 1024 * 1024 * 1024

    func testReclaimableBytesUsesKernelLevelWhenFreeAndInactiveIsLow() {
        // A busy 16 GB Mac: 3 GB free + inactive, kernel reports 39% available.
        let bytes = SystemInfo.reclaimableBytes(
            freeAndInactiveBytes: 3 * gb,
            memoryStatusLevel: 39,
            physicalBytes: 16 * gb
        )
        XCTAssertEqual(bytes, 16 * gb / 100 * UInt64(39 - SystemInfo.memoryStatusReservePercent))
        XCTAssertTrue(SystemInfo.canFitInMemory(requiredGB: 3.4, physicalMemoryGB: 16, availableBytes: bytes))
    }

    func testReclaimableBytesKeepsFreeAndInactiveWhenLarger() {
        XCTAssertEqual(
            SystemInfo.reclaimableBytes(freeAndInactiveBytes: 8 * gb, memoryStatusLevel: 30, physicalBytes: 16 * gb),
            8 * gb
        )
    }

    func testReclaimableBytesStillRefusesUnderRealPressure() {
        for level in [0, 8, 20] {
            let bytes = SystemInfo.reclaimableBytes(
                freeAndInactiveBytes: gb,
                memoryStatusLevel: level,
                physicalBytes: 16 * gb
            )
            XCTAssertFalse(
                SystemInfo.canFitInMemory(requiredGB: 3.4, physicalMemoryGB: 16, availableBytes: bytes),
                "level \(level)"
            )
        }
    }

    func testReclaimableBytesTreatsAFullMachineAsKnown() {
        // Free + inactive failed, and the kernel says the machine is full:
        // that must refuse, not read as an unknown probe that allows the load.
        let bytes = SystemInfo.reclaimableBytes(
            freeAndInactiveBytes: 0,
            memoryStatusLevel: 5,
            physicalBytes: 16 * gb
        )
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertFalse(SystemInfo.canFitInMemory(requiredGB: 0.9, physicalMemoryGB: 16, availableBytes: bytes))
    }

    func testReclaimableBytesIgnoresMissingOrOutOfRangeLevel() {
        for level in [nil, -1, 101] as [Int?] {
            XCTAssertEqual(
                SystemInfo.reclaimableBytes(freeAndInactiveBytes: 2 * gb, memoryStatusLevel: level, physicalBytes: 16 * gb),
                2 * gb
            )
        }
        XCTAssertEqual(
            SystemInfo.reclaimableBytes(freeAndInactiveBytes: 0, memoryStatusLevel: nil, physicalBytes: 16 * gb),
            0,
            "Both probes failing still reads as unknown"
        )
    }
}
