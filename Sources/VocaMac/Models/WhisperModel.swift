// WhisperModel.swift
// VocaMac
//
// Model metadata types for whisper model variants and their runtime state.

import Foundation

// MARK: - ModelSize

/// Model variants across all supported engines with their properties.
///
/// Raw values are persisted in user preferences, so they must remain stable.
enum ModelSize: String, CaseIterable, Codable, Identifiable {
    // Whisper (WhisperKit)
    case tiny                         = "tiny"
    case base                         = "base"
    case small                        = "small"
    case smallCompact                 = "small_216MB"
    case largeV3LatestTurboCompact    = "large-v3-v20240930_turbo_632MB"
    case distilLargeV3Compact         = "distil-large-v3_594MB"
    case distilLargeV3TurboCompact    = "distil-large-v3_turbo_600MB"
    case largeV3LatestCompact         = "large-v3-v20240930_626MB"
    case largeV3Latest                = "large-v3-v20240930"
    case largeV3LatestTurbo           = "large-v3-v20240930_turbo"
    case largeV3                      = "large-v3"
    case largeV3Turbo                 = "large-v3_turbo"
    case largeV3Compact               = "large-v3_947MB"
    case medium                       = "medium"
    case vocaHinglish                 = "voca-hinglish"

    // Parakeet (FluidAudio)
    case parakeetUltra                = "parakeet-ultra"
    case parakeetV3                   = "parakeet-tdt-0.6b-v3"
    case parakeetRedux                = "parakeet-redux"
    case parakeetV2                   = "parakeet-tdt-0.6b-v2"
    case parakeetUnified              = "parakeet-unified-en-0.6b"
    case parakeetTdtCtc110m           = "parakeet-tdt-ctc-110m"
    case nemotronUnified              = "nemotron-unified-asr-0.6b"
    case senseVoiceNeuralEngine       = "sensevoice-small-coreml"
    case cohereTranscribeNano         = "cohere-transcribe-2.0-nano"

    // Apple Speech (macOS 26+ system engine)
    case appleSpeech                  = "apple-speech"

    // Specialized ONNX models (sherpa-onnx, CPU-only)
    case moonshineTiny                = "moonshine-v2-tiny-en"
    case moonshineBase                = "moonshine-v2-base-en"
    case senseVoiceSmall              = "sense-voice-small"
    case gigaamV3                     = "gigaam-v3-russian"
    case gigaamV4                     = "gigaam-v4-ru-en"
    case canary180mFlash              = "canary-180m-flash"
    case qwen3Asr06B                  = "qwen3-asr-0.6b"
    case rumble2Flash                 = "rumble-2-flash"
    case cohereTranscribe             = "cohere-transcribe-14-lang"

    // Remote endpoint (no on-device model)
    case customEndpoint               = "custom-endpoint"

    var id: String { rawValue }

    /// Which engine runs this model.
    var engine: TranscriptionEngine {
        switch self {
        case .parakeetUltra, .parakeetV3, .parakeetRedux, .parakeetV2, .parakeetUnified, .parakeetTdtCtc110m,
             .nemotronUnified, .senseVoiceNeuralEngine, .cohereTranscribeNano:
            return .parakeet
        case .appleSpeech:
            return .appleSpeech
        case .moonshineTiny, .moonshineBase, .senseVoiceSmall, .gigaamV3, .gigaamV4, .canary180mFlash,
             .qwen3Asr06B, .rumble2Flash, .cohereTranscribe:
            return .sherpaOnnx
        case .customEndpoint:
            return .customEndpoint
        default:
            return .whisperKit
        }
    }

    /// Whether the model ships a streaming export that can transcribe while
    /// the user speaks (Settings › System › Transcribe as you speak).
    var transcribesWhileSpeaking: Bool {
        self == .parakeetUnified || self == .nemotronUnified
    }

    /// Whether this model's engine can run on the current system at all
    /// (independent of per-device model recommendations).
    var isAvailableOnThisSystem: Bool {
        switch engine {
        case .whisperKit:
            return true
        case .parakeet:
            // FluidAudio's Parakeet CoreML models require Apple Silicon.
            #if arch(arm64)
            // Parakeet Redux's 2-bit encoder uses Core ML ops that arrived
            // in macOS 15; FluidAudio refuses to load it on macOS 14.
            if self == .parakeetRedux {
                if #available(macOS 15.0, *) { return true }
                return false
            }
            return true
            #else
            return false
            #endif
        case .appleSpeech:
            if #available(macOS 26.0, *) {
                return AppleSpeechService.isRuntimeSupported
            }
            return false
        case .sherpaOnnx:
            // ONNX Runtime ships universal binaries; runs on any Mac.
            return true
        case .customEndpoint:
            // Any Mac can post audio to a server.
            return true
        }
    }

    /// Whether the model's assets live outside VocaMac's storage — owned by
    /// the OS or hosted on a remote endpoint — so there is nothing to
    /// download, keep, or delete.
    var isSystemManaged: Bool {
        self == .appleSpeech || self == .customEndpoint
    }

    /// Whether the model runs on a remote server rather than on this Mac.
    var isRemotelyHosted: Bool {
        engine == .customEndpoint
    }

    /// Whether this Parakeet-engine model says when each word was spoken,
    /// which the vocabulary boost needs to place a Dictionary word.
    var reportsWordTimings: Bool {
        engine == .parakeet && self != .senseVoiceNeuralEngine && self != .cohereTranscribeNano
    }

    /// Whether the transcription language is fixed when this model loads, so
    /// changing it only takes effect after a reload.
    ///
    /// Whisper and Parakeet take the language per transcription. Among the
    /// ONNX models only SenseVoice and Canary bind it, so the rest should not
    /// pay for a reload.
    var bindsLanguageAtLoadTime: Bool {
        // Nemotron Unified's language prompt is an encoder input set at load.
        // Nemotron Unified's language prompt and SenseVoice's language embed
        // are encoder inputs set at load.
        if self == .nemotronUnified || self == .senseVoiceNeuralEngine { return true }
        return SherpaModelCatalog.spec(for: self)?.bindsLanguageAtLoadTime ?? false
    }

    /// The WhisperKit model a fine-tune or compressed build was made from,
    /// whose device support it shares. WhisperKit's per-device list names
    /// only the stock builds.
    var whisperKitBaseModel: ModelSize? {
        switch self {
        case .vocaHinglish:       return .largeV3LatestCompact
        case .smallCompact:       return .small
        default:                  return nil
        }
    }

    /// The decoder language a fine-tuned model was trained on, used in place
    /// of the user's language setting.
    ///
    /// Voca Hinglish writes romanized Hindi only when decoded as English;
    /// asked for Hindi, or left to detect, it falls back to Devanagari or
    /// translates.
    var pinnedLanguage: String? {
        switch self {
        case .vocaHinglish:       return "en"
        default:                  return nil
        }
    }

    /// Whether the user's vocabulary is passed to the decoder as a prompt.
    ///
    /// Voca Hinglish was fine-tuned without prompts. Given the vocabulary as a
    /// "Glossary:" prompt it returned nothing on 77 of 141 dictations, each
    /// then decoded again without it (about 0.8 s more), and on 12 recordings
    /// with names from the vocabulary it spelled none of them better.
    var acceptsVocabularyPrompt: Bool {
        switch self {
        case .vocaHinglish:       return false
        default:                  return true
        }
    }

    /// The language a fine-tune writes in Latin letters under its pinned
    /// decoder language.
    ///
    /// Voca Hinglish decodes as English but writes spoken Hindi romanized.
    /// Reported as English, that text got English cleanup: Hindi words were
    /// "corrected" to English spellings and reworded.
    var romanizedLanguage: String? {
        switch self {
        case .vocaHinglish:       return "hi"
        default:                  return nil
        }
    }

    /// Models shown by default in the app's Mac-focused model picker.
    ///
    /// `medium` remains a legacy value for stored preferences and explicit
    /// support from WhisperKit, but is not part of the normal Apple Silicon
    /// catalog because WhisperKit does not list it for M-series Macs.
    static let standardCatalog: [ModelSize] = [
        .parakeetUltra,
        .parakeetV3,
        .parakeetUnified,
        .nemotronUnified,
        .parakeetTdtCtc110m,
        .tiny,
        .base,
        .small,
        .smallCompact,
        .largeV3LatestTurboCompact,
        .largeV3Compact,
        .vocaHinglish,
        .appleSpeech,
        .moonshineTiny,
        .moonshineBase,
        .senseVoiceNeuralEngine,
        .gigaamV4,
        .qwen3Asr06B,
        .rumble2Flash,
        .cohereTranscribe,
        .cohereTranscribeNano,
        .customEndpoint,
    ]

    /// Whether the model must be told the one language it hears: it has no
    /// language detection, so with several languages, or none chosen, it
    /// would decode everything as one of them.
    var needsOneLanguage: Bool {
        SherpaModelCatalog.spec(for: self)?.needsOneLanguage ?? false
    }

    /// Whether this model is kept only for compatibility or explicit support:
    /// it keeps working for anyone who has it selected, but the picker and
    /// suggestions no longer offer it.
    ///
    /// Canary 180M Flash lost to both Parakeet v3 and Nemotron Unified across
    /// Spanish, German and French together (synthetic speech, 16 clips per
    /// language, M1 Pro, 2026-11-10: 8.0 % WER against 5.5 % and 6.3 %; in
    /// French alone the three were within one error) and was the slowest in
    /// every language. See docs/MODELS.md.
    ///
    /// The 2026-12 catalog review retired the models another entry now
    /// covers at the same size or less (docs/MODELS.md, "Superseded
    /// models"): Parakeet v2 (Parakeet Unified), Parakeet Redux (v3), both Distil-Whisper builds (Parakeet Unified for English,
    /// Large v3 Turbo Compact for Whisper), the two "Large v3 Latest" builds
    /// (the same Turbo checkpoint as Large v3 Turbo Compact), SenseVoice on
    /// ONNX (the same weights on the Neural Engine) and GigaAM v3 (v4).
    var isLegacy: Bool {
        self == .medium || Self.retired.contains(self)
    }

    /// Models replaced by another catalog entry. Unlike Medium, which
    /// WhisperKit may still list for a device, these stay out of the picker
    /// even when WhisperKit supports them.
    static let retired: Set<ModelSize> = [
        .canary180mFlash,
        .parakeetV2, .parakeetRedux,
        .distilLargeV3Compact, .distilLargeV3TurboCompact,
        .largeV3LatestCompact, .largeV3Latest,
        .senseVoiceSmall, .gigaamV3,
    ]

    /// The catalog entry that replaces a retired model, named on its row.
    var replacement: ModelSize? {
        switch self {
        case .parakeetV2, .distilLargeV3Compact, .distilLargeV3TurboCompact: return .parakeetUnified
        case .parakeetRedux:                    return .parakeetV3
        case .largeV3LatestCompact, .largeV3Latest: return .largeV3LatestTurboCompact
        case .senseVoiceSmall:                  return .senseVoiceNeuralEngine
        case .gigaamV3:                         return .gigaamV4
        case .canary180mFlash:                  return .parakeetV3
        default:                                return nil
        }
    }

    /// Models offered for manual selection but never suggested: not by
    /// onboarding, the Settings picks, or the recommendation priority.
    ///
    /// Both lost to the model each would replace on the accuracy harness
    /// (synthetic speech, M1 Pro, 2026-11-23; see docs/MODELS.md): Small
    /// (Compact) against Small in English, Parakeet Redux against v3 in
    /// English and German, and Redux takes about 24 s to load from CoreML's
    /// cache against v3's 0.3 s. Their only win is the smaller download,
    /// which the memory-based picks would otherwise mistake for "lightest".
    ///
    /// Cohere Transcribe 2.0 Nano and Rumble-2-Flash were added in
    /// 2026-12 on their publishers' numbers, before any run on VocaMac's
    /// accuracy harness: offered, not suggested, until they are measured.
    ///
    /// Whisper Large v3 (Compact) is the real Large v3, which translates,
    /// but decodes with 32 decoder layers against Turbo's 4: it is for
    /// someone who asks for it, not a default.
    static let excludedFromSuggestions: Set<ModelSize> = [
        .smallCompact, .parakeetRedux, .largeV3Compact, .cohereTranscribeNano, .rumble2Flash,
    ]

    /// Whether onboarding and the Settings picks may suggest this model.
    var isSuggestible: Bool {
        !isRemotelyHosted && !isLegacy && !Self.excludedFromSuggestions.contains(self)
    }

    /// Human-readable display name
    var displayName: String {
        switch self {
        case .tiny:                      return "Tiny (Fastest)"
        case .base:                      return "Base"
        case .small:                     return "Small"
        case .smallCompact:              return "Small (Compact)"
        case .largeV3LatestTurboCompact: return "Large v3 Turbo (Compact)"
        case .distilLargeV3Compact:      return "Distil Large v3 (Compact)"
        case .distilLargeV3TurboCompact: return "Distil Large v3 Turbo"
        case .largeV3LatestCompact:      return "Large v3 Turbo (Compact, older build)"
        case .largeV3Latest:             return "Large v3 Turbo (Full precision)"
        case .largeV3LatestTurbo:        return "Large v3 Latest Turbo"
        case .largeV3:                   return "Large v3"
        case .largeV3Turbo:              return "Large v3 Turbo"
        case .largeV3Compact:            return "Large v3 (Compact)"
        case .medium:                    return "Medium (Legacy)"
        case .vocaHinglish:              return "Voca Hinglish"
        case .parakeetUltra:             return "Parakeet Ultra (Multilingual)"
        case .parakeetV3:                return "Parakeet v3 (Multilingual)"
        case .parakeetRedux:             return "Parakeet Redux (Multilingual)"
        case .parakeetV2:                return "Parakeet v2 (English)"
        case .parakeetUnified:           return "Parakeet Unified (English)"
        case .parakeetTdtCtc110m:        return "Parakeet 110M (English)"
        case .nemotronUnified:           return "Nemotron Unified (Multilingual)"
        case .appleSpeech:               return "Apple Speech (System)"
        case .moonshineTiny:             return "Moonshine v2 Tiny (English)"
        case .moonshineBase:             return "Moonshine v2 Base (English)"
        case .senseVoiceSmall:           return "SenseVoice (Chinese +4)"
        case .senseVoiceNeuralEngine:    return "SenseVoice Neural Engine (Chinese +4)"
        case .gigaamV3:                  return "GigaAM v3 (Russian)"
        case .gigaamV4:                  return "GigaAM v4 (Russian)"
        case .canary180mFlash:           return "Canary 180M (EN/ES/DE/FR)"
        case .qwen3Asr06B:               return "Qwen3 ASR 0.6B (30 Languages)"
        case .rumble2Flash:              return "Rumble-2-Flash (45 Languages)"
        case .cohereTranscribe:          return "Cohere Transcribe (14 Languages)"
        case .cohereTranscribeNano:      return "Cohere Transcribe 2.0 Nano (14 Languages)"
        case .customEndpoint:            return "Custom Endpoint"
        }
    }

    /// Size on disk once installed, in bytes.
    ///
    /// `ramRequiredGB` is computed from this, so it must be the real size,
    /// not a guess. Read it without downloading:
    ///
    /// - WhisperKit: sum the model's folder in its Hugging Face repo:
    ///   `curl -s "https://huggingface.co/api/models/argmaxinc/whisperkit-coreml/tree/main/<folder>?recursive=true"`
    ///   and add up each file's `size`.
    /// - Parakeet: the same call on the FluidInference repo, counting only
    ///   the `.mlmodelc` folders and vocab files FluidAudio downloads.
    /// - sherpa-onnx: the unpacked archive, not the archive itself:
    ///   `curl -sL <archiveURL> | tar -tvjf -` and add up the file sizes.
    var fileSizeBytes: Int64 {
        switch self {
        case .tiny:                      return 76_635_397
        case .base:                      return 146_719_453
        case .small:                     return 486_487_465
        case .smallCompact:              return 217_350_763
        case .largeV3LatestTurboCompact: return 645_668_913
        case .distilLargeV3Compact:      return 594_534_261
        case .distilLargeV3TurboCompact: return 607_114_331
        case .largeV3LatestCompact:      return 626_718_238
        case .largeV3Latest:             return 1_619_531_263
        case .largeV3LatestTurbo:        return 1_638_464_446
        case .largeV3:                   return 3_090_319_899
        case .largeV3Turbo:              return 3_195_115_988
        case .largeV3Compact:            return 948_108_786
        case .medium:                    return 1_529_654_233
        case .vocaHinglish:              return 824_300_479
        case .parakeetUltra:             return 632_314_500
        case .parakeetV3:                return 483_257_242
        // 2-bit encoder, decoder, joint, preprocessor and one vocab from
        // FluidInference/parakeet-redux-coreml.
        case .parakeetRedux:             return 220_304_193
        case .parakeetV2:                return 464_413_250
        // The batch export only: int8 encoder, decoder, joint, and vocab.
        case .parakeetUnified:           return 614_080_920
        case .parakeetTdtCtc110m:        return 227_468_698
        // The batch export only: int8 encoder, decoder, joint, vocab and
        // metadata from FluidInference/nemotron-labs-unified-asr-0.6b-coreml.
        case .nemotronUnified:           return 626_478_903
        case .appleSpeech, .customEndpoint: return 0
        case .moonshineTiny:             return 44_441_158
        case .moonshineBase:             return 141_498_518
        case .senseVoiceSmall:           return 240_506_435
        // int8 encoder, preprocessor and vocabulary from
        // FluidInference/sensevoice-small-coreml.
        case .senseVoiceNeuralEngine:    return 239_913_642
        // INT8 v3 encoder, INT8 v5 decoder, cross-attention model and vocab
        // from FluidInference/cohere-transcribe-2.0-nano-coreml/q8, without
        // the word-timestamp head.
        case .cohereTranscribeNano:      return 454_448_193
        case .gigaamV3:                  return 225_266_401
        case .gigaamV4:                  return 247_778_514
        case .canary180mFlash:           return 207_476_042
        case .qwen3Asr06B:               return 1_000_089_677
        case .cohereTranscribe:          return 2_889_366_679
        case .rumble2Flash:              return 658_705_091
        }
    }

    /// Human-readable file size string
    var fileSizeDescription: String {
        if isRemotelyHosted { return "Remote endpoint" }
        if isSystemManaged { return "Managed by macOS" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: fileSizeBytes)
    }

    /// Approximate peak RAM in GB while this model loads from CoreML's cache
    /// and transcribes: what it needs on every load after the first.
    ///
    /// Computed from `fileSizeBytes` with the engine's measured line, so a
    /// new model needs only its real size on disk, except where
    /// `ModelRAMFit.handSetGB(for:)` fixes the value.
    var ramRequiredGB: Double {
        if let handSetGB = ModelRAMFit.handSetGB(for: self) { return handSetGB }
        guard let fit = ModelRAMFit.loaded(for: self) else { return 1.0 }
        return fit.estimateGB(fileSizeBytes: fileSizeBytes)
    }

    /// Approximate peak RAM in GB on the first load on a macOS build, while
    /// CoreML compiles the model for the Neural Engine. The same as
    /// `ramRequiredGB` for engines that do not compile.
    var firstLoadRAMRequiredGB: Double {
        if let handSetGB = ModelRAMFit.handSetFirstLoadGB(for: self) { return handSetGB }
        if let handSetGB = ModelRAMFit.handSetGB(for: self) { return handSetGB }
        guard let fit = ModelRAMFit.firstLoad(for: self) else { return ramRequiredGB }
        return max(ramRequiredGB, fit.estimateGB(fileSizeBytes: fileSizeBytes))
    }

    /// Status shown while a model loads for the first time on this macOS
    /// build and CoreML compiles it for the Neural Engine.
    static let firstLoadStatus = "First load, can take minutes…"

    /// Why a first load is slow, for help text.
    static let firstLoadExplanation =
        "macOS compiles a model for this Mac's Neural Engine the first time it loads, "
        + "and again after a macOS update. That can take a few minutes; later loads take seconds."

    /// The status for a loading phase. On a first load that compiles for the
    /// Neural Engine, the engine's phase names ("Loading model…") hide a wait
    /// of minutes, so the first-load status replaces them.
    func loadingStatus(forPhase phase: String, isFirstLoad: Bool) -> String {
        isFirstLoad && engine.compilesForNeuralEngine ? Self.firstLoadStatus : phase
    }

    /// Whether the weights are palettized: the Compact builds and Voca
    /// Hinglish. The Neural Engine compiler expands them on the first load,
    /// which then needs far more memory than the file size suggests.
    var hasPalettizedWeights: Bool {
        switch self {
        case .smallCompact, .largeV3LatestTurboCompact, .distilLargeV3Compact, .distilLargeV3TurboCompact,
             .largeV3LatestCompact, .largeV3Compact, .vocaHinglish:
            return true
        default:
            return false
        }
    }

    /// Relative speed indicator (1 = fastest)
    var relativeSpeed: Int {
        switch self {
        case .tiny:                      return 1
        case .base:                      return 2
        case .small:                     return 4
        case .smallCompact:              return 4
        case .largeV3LatestTurboCompact: return 5
        case .distilLargeV3Compact:      return 6
        case .distilLargeV3TurboCompact: return 5
        case .largeV3LatestCompact:      return 8
        case .largeV3Latest:             return 14
        case .largeV3LatestTurbo:        return 9
        case .largeV3:                   return 16
        case .largeV3Turbo:              return 10
        case .largeV3Compact:            return 12
        case .medium:                    return 8
        case .vocaHinglish:              return 8
        case .parakeetUltra:             return 1
        case .parakeetV3:                return 1
        case .parakeetRedux:             return 2
        case .parakeetV2:                return 1
        case .parakeetUnified:           return 1
        case .parakeetTdtCtc110m:        return 1
        case .nemotronUnified:           return 1
        case .appleSpeech:               return 2
        case .moonshineTiny:             return 2
        case .moonshineBase:             return 3
        case .senseVoiceSmall:           return 3
        case .senseVoiceNeuralEngine:    return 1
        case .gigaamV3:                  return 3
        case .gigaamV4:                  return 3
        case .canary180mFlash:           return 4
        case .qwen3Asr06B:               return 4
        case .rumble2Flash:              return 3
        case .cohereTranscribeNano:      return 1
        case .cohereTranscribe:          return 5
        case .customEndpoint:            return 1
        }
    }

    /// Accuracy quality descriptor
    var qualityDescription: String {
        switch self {
        case .tiny:                      return "Good"
        case .base:                      return "Better"
        case .small:                     return "Great"
        case .smallCompact:              return "Great"
        case .largeV3LatestTurboCompact: return "Excellent"
        case .distilLargeV3Compact:      return "Excellent"
        case .distilLargeV3TurboCompact: return "Excellent"
        case .largeV3LatestCompact:      return "Excellent"
        case .largeV3Latest:             return "Excellent"
        case .largeV3LatestTurbo:        return "Best"
        case .largeV3:                   return "Best"
        case .largeV3Turbo:              return "Best"
        case .largeV3Compact:            return "Best"
        case .medium:                    return "Legacy"
        case .vocaHinglish:              return "Best for Hindi"
        case .parakeetUltra:             return "Excellent"
        case .parakeetV3:                return "Excellent"
        case .parakeetRedux:             return "Excellent"
        case .parakeetV2:                return "Excellent"
        case .parakeetUnified:           return "Excellent"
        case .parakeetTdtCtc110m:        return "Great"
        case .nemotronUnified:           return "Excellent"
        case .appleSpeech:               return "Excellent"
        case .moonshineTiny:             return "Good"
        case .moonshineBase:             return "Better"
        case .senseVoiceSmall:           return "Great"
        case .senseVoiceNeuralEngine:    return "Great"
        case .gigaamV3:                  return "Great"
        case .gigaamV4:                  return "Excellent"
        case .canary180mFlash:           return "Great"
        case .qwen3Asr06B:               return "Excellent"
        case .rumble2Flash:              return "Excellent"
        case .cohereTranscribeNano:      return "Excellent"
        case .cohereTranscribe:          return "Best"
        case .customEndpoint:            return "Varies"
        }
    }
}

// MARK: - WhisperModelInfo

/// Runtime state for a specific model variant
struct WhisperModelInfo: Identifiable {
    /// Which model size this represents
    let size: ModelSize

    /// Local file/folder path if downloaded
    var filePath: URL?

    /// Whether the model is downloaded and available on disk
    var isDownloaded: Bool

    /// Whether this model is currently loaded and active
    var isActive: Bool

    /// Whether this model is supported on the current device (per WhisperKit recommendation)
    var isSupported: Bool

    /// Download progress (0.0 to 1.0), nil when not downloading
    var downloadProgress: Double?

    /// Whether this model is currently being loaded into memory
    var isLoading: Bool = false

    /// Descriptive loading phase (e.g., "Preparing…", "Compiling…")
    var loadingStatus: String = "Loading…"

    var id: String { size.id }

    /// Human-readable status description
    var statusDescription: String {
        if isActive { return "Active" }
        if isLoading { return loadingStatus }
        if let progress = downloadProgress {
            return "Downloading (\(Int(progress * 100))%)"
        }
        if isDownloaded { return "Downloaded" }
        return "Not Downloaded"
    }

    /// SF Symbol name for the status icon
    var statusIconName: String {
        if isActive { return "checkmark.circle.fill" }
        if isLoading { return "arrow.trianglehead.2.clockwise" }
        if downloadProgress != nil { return "arrow.down.circle" }
        if isDownloaded { return "checkmark.circle" }
        return "arrow.down.to.line"
    }
}
