// NewModels2026DecemberTests.swift
// VocaMac
//
// Catalog entries added in 2026-12: Cohere Transcribe 2.0 Nano (FluidAudio,
// Neural Engine) and Rumble-2-Flash (sherpa-onnx).

import FluidAudio
import XCTest
@testable import VocaMac

final class NewModels2026DecemberTests: XCTestCase {

    // MARK: - Cohere Transcribe 2.0 Nano

    func testCohereNanoCatalogEntry() {
        let nano = ModelSize.cohereTranscribeNano
        XCTAssertEqual(nano.rawValue, "cohere-transcribe-2.0-nano")
        XCTAssertEqual(nano.engine, .parakeet, "FluidAudio runs it")
        XCTAssertEqual(nano.creator, .cohere)
        XCTAssertEqual(nano.fileSizeBytes, 454_448_193)
        XCTAssertTrue(ModelSize.standardCatalog.contains(nano))
        XCTAssertFalse(nano.isLegacy)
        XCTAssertFalse(nano.isSuggestible, "offered, not suggested, until measured")
        XCTAssertFalse(nano.needsOneLanguage, "it detects the language")
        XCTAssertFalse(nano.bindsLanguageAtLoadTime, "the language goes with each decode")
        XCTAssertFalse(nano.transcribesWhileSpeaking)
        XCTAssertEqual(nano.languageCoverage, ModelSize.cohereTranscribe.languageCoverage)
        XCTAssertEqual(CalmModelText.variant(nano), "Neural Engine")
        XCTAssertFalse(ModelSize.cohereTranscribe.isLegacy, "the CPU build stays until Nano is measured")
    }

    func testCohereNanoRunsThroughFluidAudio() {
        let nano = ModelSize.cohereTranscribeNano
        XCTAssertEqual(ParakeetService.family(for: nano), .cohereNano)
        XCTAssertNil(ParakeetService.family(for: nano)?.unifiedCheckpoint)
        XCTAssertFalse(ParakeetService.supportsStreaming(nano))
        XCTAssertEqual(ParakeetService.modelDirectory(for: nano), CohereNanoNeuralEngineModel.directory)
        XCTAssertEqual(CohereNanoNeuralEngineModel.checkpoint, .transcribe2Nano)
        XCTAssertEqual(CohereNanoNeuralEngineModel.transcriptMode, .verbatim)
    }

    func testCohereNanoSkipsTheWordTimestampHead() {
        let files = CohereNanoNeuralEngineModel.requiredFiles
        XCTAssertTrue(files.contains(ModelNames.CohereTranscribe.encoderV3CompiledFile))
        XCTAssertTrue(files.contains(ModelNames.CohereTranscribe.decoderCacheExternalV5Int8CompiledFile))
        XCTAssertTrue(files.contains(ModelNames.CohereTranscribe.vocab))
        XCTAssertFalse(files.contains(ModelNames.CohereTranscribe.alignmentHeadCompiledFile))
        XCTAssertFalse(files.contains(ModelNames.CohereTranscribe.alignmentTokenizer))
    }

    func testCohereNanoLanguagePrompt() {
        XCTAssertEqual(CohereNanoNeuralEngineModel.language(for: "en"), .english)
        XCTAssertEqual(CohereNanoNeuralEngineModel.language(for: "zh-Hans"), .chinese)
        XCTAssertEqual(CohereNanoNeuralEngineModel.language(for: "JA"), .japanese)
        XCTAssertNil(CohereNanoNeuralEngineModel.language(for: "hi"), "unsupported: detect")
        XCTAssertNil(CohereNanoNeuralEngineModel.language(for: nil), "none chosen: detect")
    }

    // MARK: - Rumble-2-Flash

    func testRumbleIsPinnedAndUsesTheQwen3Recognizer() throws {
        let spec = try XCTUnwrap(SherpaModelCatalog.spec(for: .rumble2Flash))
        XCTAssertEqual(
            spec.archiveURL.lastPathComponent,
            "sherpa-onnx-rumble-2-flash-int8-2026-12-04.tar.bz2"
        )
        XCTAssertEqual(spec.sha256, "c79f486d5a042af4c1ab7b53e481422fa7692a02a5f3bc8985e2c984439d1c41")
        guard case .qwen3Asr = spec.kind else { return XCTFail("expected the Qwen3-ASR recognizer") }
        XCTAssertTrue(spec.requiredFiles.contains("tokenizer/vocab.json"))
        XCTAssertFalse(spec.bindsLanguageAtLoadTime)
    }

    func testRumbleCatalogEntry() {
        let rumble = ModelSize.rumble2Flash
        XCTAssertEqual(rumble.engine, .sherpaOnnx)
        XCTAssertEqual(rumble.creator, .qwen)
        XCTAssertEqual(rumble.fileSizeBytes, 658_705_091)
        XCTAssertTrue(ModelSize.standardCatalog.contains(rumble))
        XCTAssertFalse(rumble.isSuggestible, "offered, not suggested, until measured")
        XCTAssertFalse(rumble.needsOneLanguage)
        XCTAssertFalse(ModelSize.qwen3Asr06B.isLegacy, "Qwen3 ASR stays until Rumble is measured")
        guard case .only(let languages) = rumble.languageCoverage else { return XCTFail("expected a fixed set") }
        XCTAssertEqual(languages.count, 45)
        XCTAssertTrue(languages.isSuperset(of: ["en", "hi", "bn", "ru", "zh", "yue"]))
    }
}
