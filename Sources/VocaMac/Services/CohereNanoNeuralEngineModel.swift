// CohereNanoNeuralEngineModel.swift
// VocaMac
//
// Cohere Transcribe 2.0 Nano (450M, Apache-2.0) as CoreML on the Neural
// Engine, through FluidAudio (FluidInference/cohere-transcribe-2.0-nano-coreml,
// `q8`: INT8 encoder, INT8 decoder). The same 14 languages as the
// sherpa-onnx Cohere Transcribe entry at about a fifth of its download, and,
// unlike it, able to detect the language.

import Foundation
import CoreML
import FluidAudio

enum CohereNanoNeuralEngineModel {

    /// The FluidAudio checkpoint.
    static let checkpoint: CohereAsrConfig.Model = .transcribe2Nano

    /// FluidAudio's "base" file set: the encoder, decoder, cross-attention
    /// model and vocabulary, without the 51 MB word-timestamp head VocaMac
    /// does not use.
    static let variant = "base"

    /// Files that must be on disk for the model to load.
    static let requiredFiles: Set<String> = ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps
        .subtracting([
            ModelNames.CohereTranscribe.alignmentHeadCompiledFile,
            ModelNames.CohereTranscribe.alignmentTokenizer,
        ])

    /// Verbatim keeps fillers and repetitions, which VocaMac's own output
    /// rules and cleanup are tuned to handle; `.clean` would hide them first.
    static let transcriptMode: CohereAsrConfig.TranscriptMode = .verbatim

    /// The decoder runs on the CPU, the encoder on the Neural Engine
    /// (FluidAudio's default for both). The decoder is small and runs once
    /// per token, so handing each step to the Neural Engine costs more than
    /// the step. On an M1 Pro a 4.6 s clip went from 289 to 205 ms and a
    /// 17.7 s one from 750 to 465 ms, with the same text; the GPU was no
    /// faster than the Neural Engine.
    static let decoderComputeUnits: MLComputeUnits = .cpuOnly

    /// FluidAudio's model cache root.
    static var modelsRoot: URL { MLModelConfigurationUtils.defaultModelsDirectory() }

    /// Where FluidAudio keeps the model.
    static var directory: URL { MLModelConfigurationUtils.defaultModelsDirectory(for: checkpoint.repo) }

    static func modelsExist() -> Bool {
        let fileManager = FileManager.default
        return requiredFiles.allSatisfy { file in
            fileManager.fileExists(atPath: directory.appendingPathComponent(file).path)
        }
    }

    static func download(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try await ModelHub.download(checkpoint.repo, to: modelsRoot, variant: variant) { progress in
            onProgress(progress.fractionCompleted)
        }
    }

    /// Download what is missing and load; a cache that fails to load is
    /// fetched again once.
    static func load() async throws -> CoherePipeline.LoadedModels {
        let directory = directory
        let checkpoint = checkpoint
        return try await ModelHub.loadWithRecovery(
            checkpoint.repo,
            directory: modelsRoot,
            requiredFiles: requiredFiles,
            variant: variant
        ) {
            try await CoherePipeline.loadModels(
                encoderDir: directory,
                decoderDir: directory,
                vocabDir: directory,
                model: checkpoint,
                decoderComputeUnits: decoderComputeUnits,
                wordTimestamps: false
            )
        }
    }

    /// The language to prompt with for a VocaMac language code, or nil to
    /// let the model detect it (no code, or one it does not speak).
    static func language(for code: String?) -> CohereAsrConfig.Language? {
        guard let base = code?.split(separator: "-").first.map({ $0.lowercased() }) else { return nil }
        return CohereAsrConfig.Language(rawValue: base)
    }
}
