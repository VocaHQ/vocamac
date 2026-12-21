// SherpaModelCatalog.swift
// VocaMac
//
// Registry of the specialized ONNX models served by the sherpa-onnx engine:
// where each model's archive lives, what files it contains, and which
// sherpa-onnx recognizer configuration it needs.

import Foundation

/// Describes one downloadable sherpa-onnx model.
struct SherpaModelSpec: Sendable {

    /// Which recognizer configuration the model uses, with file names
    /// relative to the extracted model directory.
    enum Kind: Sendable {
        /// Moonshine v2 (encoder + merged decoder, .ort format)
        case moonshine(encoder: String, mergedDecoder: String)
        /// SenseVoice (single model file)
        case senseVoice(model: String)
        /// NeMo CTC models such as GigaAM v3 (single model file)
        case nemoCtc(model: String)
        /// NeMo transducer models such as GigaAM v4 (encoder + decoder + joiner)
        case nemoTransducer(encoder: String, decoder: String, joiner: String)
        /// NVIDIA Canary (encoder + decoder, with a fixed language set)
        case canary(encoder: String, decoder: String, supportedLanguages: Set<String>)
        /// Qwen3-ASR (audio frontend + encoder + autoregressive decoder)
        case qwen3Asr(convFrontend: String, encoder: String, decoder: String, tokenizer: String)
        /// Cohere Transcribe (encoder with external weights + decoder). It
        /// needs exactly one language: it has no language detection.
        case cohereTranscribe(encoder: String, decoder: String, supportedLanguages: Set<String>)
    }

    /// The catalog entry this spec belongs to
    let size: ModelSize

    /// Download URL of the .tar.bz2 archive
    let archiveURL: URL

    /// Name of the top-level directory inside the archive
    let directoryName: String

    /// SHA-256 of the archive, checked before anything is extracted.
    ///
    /// These files are unpacked and fed straight to native ONNX code, so a
    /// replaced release asset would otherwise be trusted on the strength of
    /// its URL alone.
    let sha256: String

    /// Recognizer configuration details
    let kind: Kind

    /// Token table file, relative to the model directory
    let tokensFile = "tokens.txt"

    /// Whether the recognizer is built around a specific language, so a
    /// change to the transcription language only takes effect on reload.
    ///
    /// SenseVoice takes a recognition language, Canary a source language
    /// and Cohere Transcribe a prompt language, all fixed when the recognizer
    /// is created. Moonshine is English-only and GigaAM takes no language,
    /// so neither has anything to rebind.
    var bindsLanguageAtLoadTime: Bool {
        switch kind {
        case .senseVoice, .canary, .cohereTranscribe: return true
        case .moonshine, .nemoCtc, .nemoTransducer, .qwen3Asr: return false
        }
    }

    /// Whether the model has no language detection and decodes every
    /// recording as the one language it was loaded with.
    var needsOneLanguage: Bool {
        switch kind {
        case .canary, .cohereTranscribe: return true
        case .moonshine, .senseVoice, .nemoCtc, .nemoTransducer, .qwen3Asr: return false
        }
    }

    /// Longest audio, in seconds, that a single decode should be given.
    ///
    /// These are offline models that consume an utterance in one pass, and
    /// they degrade past a certain length rather than chunking internally the
    /// way Whisper and Parakeet do. Measured on Apple Silicon: Moonshine
    /// returns nothing at all beyond ~8s, and SenseVoice starts dropping
    /// characters, while the NeMo models hold up much longer. sherpa-onnx's
    /// own examples segment audio before decoding for the same reason.
    var maxSegmentSeconds: Double {
        switch kind {
        case .moonshine:  return 8
        case .senseVoice: return 8
        case .nemoCtc, .nemoTransducer: return 20
        case .canary, .qwen3Asr, .cohereTranscribe: return 20
        }
    }

    /// All files that must exist for the model to count as downloaded,
    /// relative to the model directory.
    /// Languages a model decodes when told which one, for models that
    /// cannot detect it themselves (Canary, Cohere Transcribe). Nil for
    /// models that detect the language or speak only one.
    var fixedLanguageChoices: Set<String>? {
        switch kind {
        case .canary(_, _, let languages), .cohereTranscribe(_, _, let languages):
            return languages
        case .moonshine, .senseVoice, .nemoCtc, .nemoTransducer, .qwen3Asr:
            return nil
        }
    }

    var requiredFiles: [String] {
        switch kind {
        case .moonshine(let encoder, let mergedDecoder):
            return [tokensFile, encoder, mergedDecoder]
        case .senseVoice(let model), .nemoCtc(let model):
            return [tokensFile, model]
        case .canary(let encoder, let decoder, _):
            return [tokensFile, encoder, decoder]
        case .nemoTransducer(let encoder, let decoder, let joiner):
            return [tokensFile, encoder, decoder, joiner]
        case .cohereTranscribe(let encoder, let decoder, _):
            // The encoder keeps its weights in a second file next to it.
            return [tokensFile, encoder, encoder + ".data", decoder]
        case .qwen3Asr(let convFrontend, let encoder, let decoder, let tokenizer):
            return [
                convFrontend,
                encoder,
                decoder,
                tokenizer + "/tokenizer_config.json",
                tokenizer + "/merges.txt",
                tokenizer + "/vocab.json",
            ]
        }
    }
}

/// All sherpa-onnx models VocaMac offers.
enum SherpaModelCatalog {

    private static let releaseBase =
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"

    private static func spec(
        _ size: ModelSize,
        directory: String,
        sha256: String,
        kind: SherpaModelSpec.Kind
    ) -> SherpaModelSpec {
        SherpaModelSpec(
            size: size,
            archiveURL: URL(string: releaseBase + directory + ".tar.bz2")!,
            directoryName: directory,
            sha256: sha256,
            kind: kind
        )
    }

    static let specs: [SherpaModelSpec] = [
        spec(
            .moonshineTiny,
            directory: "sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27",
            sha256: "9ec31b342d8fa3240c3b81b8f82e1cf7e3ac467c93ca5a999b741d5887164f8d",
            kind: .moonshine(
                encoder: "encoder_model.ort",
                mergedDecoder: "decoder_model_merged.ort"
            )
        ),
        spec(
            .moonshineBase,
            directory: "sherpa-onnx-moonshine-base-en-quantized-2026-02-27",
            sha256: "43232c1d13013d37317163baec3135bd771a186a4356f28c889bab453bb0e891",
            kind: .moonshine(
                encoder: "encoder_model.ort",
                mergedDecoder: "decoder_model_merged.ort"
            )
        ),
        // Pinned to the 2024-07-17 build. The newer 2025-09-09 export decodes
        // to mangled text against the sherpa-onnx runtime pinned in
        // Package.swift ("ODAY WNT TO REVIEW" for "today I want to review"),
        // dropping characters at every length. Revisit when the runtime pin
        // moves; verify transcription before switching builds.
        spec(
            .senseVoiceSmall,
            directory: "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17",
            sha256: "7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e",
            kind: .senseVoice(model: "model.int8.onnx")
        ),
        spec(
            .gigaamV3,
            directory: "sherpa-onnx-nemo-ctc-punct-giga-am-v3-russian-2025-12-16",
            sha256: "20e41e160efa6f2460a7ef6554cdbbb9e8fffb2b92e6bc708e9406bd8b9256ea",
            kind: .nemoCtc(model: "model.int8.onnx")
        ),
        // sherpa-onnx publishes v4 only as a punctuating RNN-T (transducer).
        spec(
            .gigaamV4,
            directory: "sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28",
            sha256: "e4221f872c942dd8b552df3c855eb7a7a01ab11893a0aceae7578bef2b5b2b23",
            kind: .nemoTransducer(
                encoder: "encoder.int8.onnx",
                decoder: "decoder.onnx",
                joiner: "joiner.onnx"
            )
        ),
        spec(
            .canary180mFlash,
            directory: "sherpa-onnx-nemo-canary-180m-flash-en-es-de-fr-int8",
            sha256: "7a38ed8b13f014ad632b09ff8d22e0c6f1359dd046af9235d281dfae841b9ab9",
            kind: .canary(
                encoder: "encoder.int8.onnx",
                decoder: "decoder.int8.onnx",
                supportedLanguages: ["en", "es", "de", "fr"]
            )
        ),
        spec(
            .qwen3Asr06B,
            directory: "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25",
            sha256: "393f8a14e2f5fb96746aaab342997a40641001fbd5bf9592a080a8329178ee96",
            kind: .qwen3Asr(
                convFrontend: "conv_frontend.onnx",
                encoder: "encoder.int8.onnx",
                decoder: "decoder.int8.onnx",
                tokenizer: "tokenizer"
            )
        ),
        // Reson8's fine-tune of Qwen3-ASR 0.6B: the same recognizer, 45
        // languages. sherpa-onnx 2.0.4 fixed its special tokens and default
        // prompt (k2-fsa/sherpa-onnx#4395), so it needs that runtime.
        spec(
            .rumble2Flash,
            directory: "sherpa-onnx-rumble-2-flash-int8-2026-12-04",
            sha256: "c79f486d5a042af4c1ab7b53e481422fa7692a02a5f3bc8985e2c984439d1c41",
            kind: .qwen3Asr(
                convFrontend: "conv_frontend.onnx",
                encoder: "encoder.int8.onnx",
                decoder: "decoder.int8.onnx",
                tokenizer: "tokenizer"
            )
        ),
        spec(
            .cohereTranscribe,
            directory: "sherpa-onnx-cohere-transcribe-14-lang-int8-2026-04-01",
            sha256: "bd582588d50685a795dcd2807ab77e11361b8312d96c53884682def45ab4206d",
            kind: .cohereTranscribe(
                encoder: "encoder.int8.onnx",
                decoder: "decoder.int8.onnx",
                supportedLanguages: [
                    "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh",
                ]
            )
        ),
    ]

    /// Look up the spec for a catalog entry, if it is a sherpa-onnx model.
    static func spec(for size: ModelSize) -> SherpaModelSpec? {
        specs.first { $0.size == size }
    }
}
