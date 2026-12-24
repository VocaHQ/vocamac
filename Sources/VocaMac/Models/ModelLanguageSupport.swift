// ModelLanguageSupport.swift
// VocaMac
//
// What each speech model understands and how the models compare, so the
// model picker can be narrowed to the languages someone actually speaks.

import Foundation
import WhisperKit

// MARK: - ModelLanguageCoverage

/// The languages a speech model transcribes.
enum ModelLanguageCoverage: Equatable {
    /// Whisper's multilingual training set: every language in
    /// `TranscriptionLanguage.catalog`, and more.
    case broad

    /// A fixed set of ISO 639-1 codes.
    case only(Set<String>)

    /// Whatever the macOS speech framework supports on this Mac, which only
    /// the system can answer.
    case system
}

// MARK: - ModelSize + Languages

extension ModelSize {

    /// The 25 European languages Parakeet TDT 0.6B v3 was trained on.
    static let parakeetV3Languages: Set<String> = [
        "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hr", "hu", "it",
        "lt", "lv", "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "uk",
    ]

    /// The 30 languages Qwen3-ASR lists (its Chinese dialects fold into `zh`).
    static let qwen3AsrLanguages: Set<String> = [
        "ar", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fil", "fr", "hi", "hu",
        "id", "it", "ja", "ko", "mk", "ms", "nl", "pl", "pt", "ro", "ru", "sv", "th",
        "tr", "vi", "yue", "zh",
    ]

    /// The 45 languages Rumble-2-Flash's model card lists.
    static let rumble2FlashLanguages: Set<String> = [
        "af", "ar", "bn", "bs", "ca", "ceb", "cs", "da", "de", "el", "en", "es", "eu", "fa", "fi",
        "fil", "fr", "hi", "hr", "hu", "id", "is", "it", "ja", "ko", "lt", "lv", "mk", "ms", "mt",
        "nl", "no", "pl", "pt", "ro", "ru", "sq", "sr", "sv", "th", "tr", "uk", "vi", "yue", "zh",
    ]

    /// The 14 languages Cohere Transcribe 2.0 Nano speaks.
    static let cohereTranscribeNanoLanguages: Set<String> = [
        "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh",
    ]

    /// Every language Whisper was trained on. Cantonese came with Large v3.
    static let whisperLanguages = Set(Constants.languages.values)

    /// Every language code the model understands, for lists and search. Nil
    /// for a model that runs on a server, which only the server can answer.
    func understoodLanguages(systemLanguages: Set<String>?) -> Set<String>? {
        guard !isRemotelyHosted else { return nil }
        if let codes = ModelPickerCatalog.languageCodes(for: self, systemLanguages: systemLanguages) { return codes }
        switch self {
        case .tiny, .base, .small, .smallCompact, .medium: return Self.whisperLanguages.subtracting(["yue"])
        default: return Self.whisperLanguages
        }
    }

    /// Languages this model transcribes.
    var languageCoverage: ModelLanguageCoverage {
        switch self {
        case .tiny, .base, .small, .smallCompact, .medium,
             .largeV3, .largeV3Turbo, .largeV3Compact, .largeV3Latest, .largeV3LatestTurbo,
             .largeV3LatestCompact, .largeV3LatestTurboCompact:
            return .broad
        // Distil-Whisper was distilled on English speech only.
        case .distilLargeV3Compact, .distilLargeV3TurboCompact:
            return .only(["en"])
        // Decoded as English (see `pinnedLanguage`): English comes out as
        // English and Hindi as romanized Hinglish, so code-switched
        // dictation stays in one script.
        case .vocaHinglish:
            return .only(["hi", "en"])
        case .parakeetUltra, .parakeetV3, .parakeetRedux, .nemotronUnified:
            return .only(Self.parakeetV3Languages)
        case .parakeetV2, .parakeetUnified, .parakeetTdtCtc110m, .moonshineTiny, .moonshineBase:
            return .only(["en"])
        case .appleSpeech:
            return .system
        case .senseVoiceSmall, .senseVoiceNeuralEngine:
            return .only(["zh", "yue", "en", "ja", "ko"])
        case .gigaamV3:
            return .only(["ru"])
        // GigaAM v4 was trained on Russian and English together.
        case .gigaamV4:
            return .only(["ru", "en"])
        case .canary180mFlash:
            if case .canary(_, _, let languages)? = SherpaModelCatalog.spec(for: self)?.kind {
                return .only(languages)
            }
            return .only(["en", "es", "de", "fr"])
        case .qwen3Asr06B:
            return .only(Self.qwen3AsrLanguages)
        case .rumble2Flash:
            return .only(Self.rumble2FlashLanguages)
        case .cohereTranscribeNano:
            return .only(Self.cohereTranscribeNanoLanguages)
        case .cohereTranscribe:
            if case .cohereTranscribe(_, _, let languages)? = SherpaModelCatalog.spec(for: self)?.kind {
                return .only(languages)
            }
            return .only([])
        // Whatever the server runs — most Whisper deployments are multilingual.
        case .customEndpoint:
            return .broad
        }
    }

    /// Whether the model can translate speech into English.
    ///
    /// Only Whisper models trained with translation data qualify. Whisper
    /// Turbo (WhisperKit's `v20240930` builds) was fine-tuned without it and
    /// answers in the spoken language, and Distil-Whisper is English-only.
    var translatesToEnglish: Bool {
        switch self {
        case .tiny, .base, .small, .smallCompact, .medium, .largeV3, .largeV3Compact:
            return true
        default:
            return false
        }
    }

    /// Accuracy on a 0–1 scale, from `qualityDescription`.
    var accuracyScore: Double {
        // Parakeet Ultra is v3 post-trained: lower WER than v3 on every set
        // FluidAudio reports (LibriSpeech clean 2.13 vs 2.27 %, other 3.81 vs
        // 4.12 %, FLEURS mean 11.67 vs 14.81 %), so it ranks above v3's
        // "Excellent" without claiming Whisper Large's "Best".
        if self == .parakeetUltra { return 0.9 }
        // Parakeet Unified: 5.91 % average WER on the Open ASR Leaderboard
        // against v2's 6.04 %, and 2.15 % on LibriSpeech test-clean in
        // FluidAudio's own run. Published figures, not measured in VocaMac,
        // so it sits a step above v2 and below Ultra.
        if self == .parakeetUnified { return 0.87 }
        switch qualityDescription {
        case "Good":      return 0.4
        case "Better":    return 0.55
        case "Great":     return 0.7
        case "Best":      return 1.0
        case "Legacy":    return 0.55
        // "Varies": a remote endpoint's accuracy is the server's to choose.
        case "Varies":    return 0.7
        default:          return 0.85
        }
    }

    /// Speed on a 0.1–1 scale, from `relativeSpeed` (1 is fastest, 16 the
    /// slowest in the catalog).
    ///
    /// Spread across the whole range: the old "6 minus speed" rating put
    /// every model from 5 to 16 at the same floor, so a 3 GB Large v3
    /// ranked as fast as a 600 MB compact build.
    var speedScore: Double {
        let slowest = 16.0
        let position = (Double(min(max(relativeSpeed, 1), Int(slowest))) - 1) / (slowest - 1)
        return 1 - position * 0.9
    }

    /// A one-line description for the model picker.
    var pickerSummary: String {
        switch self {
        case .tiny:                      return "Comes with VocaMac. Smallest and fastest Whisper, fine for quick notes."
        case .base:                      return "A small download that is noticeably more accurate than Tiny."
        case .small:                     return "Balanced accuracy and speed across Whisper's languages."
        case .smallCompact:              return "Whisper Small compressed to under half the download."
        case .largeV3LatestTurboCompact: return "Close to Whisper's best accuracy at a fraction of the size."
        case .distilLargeV3Compact:      return "No longer offered. For English, Parakeet Unified is faster and more accurate."
        case .distilLargeV3TurboCompact: return "No longer offered. For English, Parakeet Unified is faster and more accurate."
        case .largeV3LatestCompact:      return "No longer offered: an older build of Large v3 Turbo (Compact)."
        case .largeV3Latest:             return "No longer offered: Large v3 Turbo at full precision, for the same accuracy as the Compact build."
        case .largeV3LatestTurbo:        return "Whisper Turbo at full precision."
        case .largeV3:                   return "The original Whisper Large v3. Large and slow."
        case .largeV3Turbo:              return "Whisper Large v3 Turbo."
        case .largeV3Compact:            return "The original Whisper Large v3, compressed to under 1 GB. Translates to English. Slower than Turbo."
        case .medium:                    return "Kept for older settings."
        case .vocaHinglish:              return "Hindi and English, both written in Roman script (Hinglish)."
        case .parakeetUltra:             return "Parakeet v3, post-trained to be more accurate at the same speed. 25 European languages."
        case .parakeetV3:                return "Very fast on the Neural Engine, with 25 European languages."
        case .parakeetRedux:             return "No longer offered: it needs about 4 GB of memory and loads slowly. Parakeet v3 is more accurate."
        case .parakeetV2:                return "No longer offered. Parakeet Unified is as accurate and adds punctuation and digits."
        case .parakeetUnified:           return "NVIDIA's newest English Parakeet, with punctuation, capitals, and numbers written as digits."
        case .parakeetTdtCtc110m:        return "A compact English model with low memory use."
        case .nemotronUnified:           return "NVIDIA's multilingual Unified model: 25 European languages with punctuation and capitals."
        case .appleSpeech:               return "Built into macOS. Nothing to download in VocaMac."
        case .moonshineTiny:             return "A tiny English model for Macs short on memory."
        case .moonshineBase:             return "A small English model, more accurate than Moonshine Tiny."
        case .senseVoiceSmall:           return "No longer offered. SenseVoice Neural Engine runs the same model faster."
        case .senseVoiceNeuralEngine:    return "SenseVoice on the Neural Engine: faster, and up to 30 s in one pass."
        case .gigaamV3:                  return "No longer offered. GigaAM v4 replaces it."
        case .gigaamV4:                  return "A Russian specialist that also understands English, with punctuation."
        case .canary180mFlash:           return "Kept for older settings. Parakeet v3 is faster in Spanish, German and French, and more accurate across the three."
        case .qwen3Asr06B:               return "30 languages, including Hindi, Arabic, and Thai."
        case .rumble2Flash:              return "45 languages, including Hindi and Bengali. A smaller retrained Qwen3 ASR."
        case .cohereTranscribeNano:      return "Cohere's newest model on the Neural Engine: 14 languages, and it detects which one you speak."
        case .cohereTranscribe:          return "14 languages, one at a time, and the most accurate model in VocaMac's tests. Large, and runs on the CPU."
        case .customEndpoint:            return "Your Whisper-compatible server — dictation goes to it over the network."
        }
    }
}

// MARK: - ModelLanguageFit

/// How well a model covers the languages someone speaks.
struct ModelLanguageFit: Equatable {
    /// Spoken languages the model understands, in the order they were given.
    let covered: [String]

    /// Spoken languages the model does not understand.
    let missing: [String]

    var coversAll: Bool { missing.isEmpty }
    var coversAny: Bool { !covered.isEmpty }
}

// MARK: - ModelPickerScope

/// Which slice of the catalog the model picker lists.
enum ModelPickerScope: String, CaseIterable, Identifiable {
    /// Models that understand every language the user speaks.
    case forYou
    /// Models on disk, in use, loading, or downloading.
    case downloaded
    /// The whole catalog.
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forYou:     return "For You"
        case .downloaded: return "Downloaded"
        case .all:        return "All Models"
        }
    }
}

// MARK: - ModelPickerCatalog

/// Filtering and ordering for the language-led model picker.
enum ModelPickerCatalog {

    /// Apple Speech languages to assume until the system has been asked.
    static let fallbackSystemLanguages: Set<String> = [
        "de", "en", "es", "fr", "it", "ja", "ko", "pt", "yue", "zh",
    ]

    /// Language codes a model understands, or nil when it covers all of them.
    static func languageCodes(
        for size: ModelSize,
        systemLanguages: Set<String>?
    ) -> Set<String>? {
        switch size.languageCoverage {
        case .broad:              return nil
        case .only(let codes):    return codes
        case .system:
            // macOS says "nb" for the Norwegian the language list calls "no".
            return systemLanguages.map { Set($0.map(SpokenLanguages.catalogCode(for:))) } ?? fallbackSystemLanguages
        }
    }

    /// Which of the spoken languages a model covers.
    static func fit(
        of size: ModelSize,
        for spokenLanguages: [String],
        systemLanguages: Set<String>? = nil
    ) -> ModelLanguageFit {
        guard let codes = languageCodes(for: size, systemLanguages: systemLanguages) else {
            return ModelLanguageFit(covered: spokenLanguages, missing: [])
        }
        return ModelLanguageFit(
            covered: spokenLanguages.filter { codes.contains($0) },
            missing: spokenLanguages.filter { !codes.contains($0) }
        )
    }

    /// Whether a model matches free-text search by name, creator, engine,
    /// a language it covers, or "translate".
    static func matches(
        _ size: ModelSize,
        search: String,
        systemLanguages: Set<String>? = nil
    ) -> Bool {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }

        // “whisper turbo”: every word must match, not the whole phrase in
        // one field (the name says “Large v3 Turbo”, the engine “Whisper”).
        let words = needle.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count > 1 {
            if fields(of: size).contains(where: { $0.lowercased().contains(needle) }) { return true }
            // “whisper haitian creole”: a name of two words is one thing.
            var named = Set<Int>()
            for index in words.indices.dropLast()
            where understands(size, language: words[index] + " " + words[index + 1], systemLanguages: systemLanguages) {
                named.formUnion([index, index + 1])
            }
            return words.indices.allSatisfy {
                named.contains($0) || matches(size, search: words[$0], systemLanguages: systemLanguages)
            }
        }

        if size.translatesToEnglish, "translates".hasPrefix(needle) || needle.hasPrefix("translat") {
            return true
        }

        if fields(of: size).contains(where: { $0.lowercased().contains(needle) }) { return true }

        // A language name ("hindi") or code ("hi") finds the models that
        // speak it. Codes must match exactly: "hi" is inside "chinese".
        return understands(size, language: needle, systemLanguages: systemLanguages)
    }

    /// Whether the details list a language by this code or start of a name,
    /// not only one that can be pinned. A server may know any language, so
    /// it matches Whisper's.
    private static func understands(_ size: ModelSize, language needle: String, systemLanguages: Set<String>?) -> Bool {
        let codes = size.understoodLanguages(systemLanguages: systemLanguages) ?? ModelSize.whisperLanguages
        return codes.contains {
            $0 == needle || SpokenLanguages.catalogCode(for: $0) == needle
                || SpokenLanguages.displayName(for: $0).lowercased().hasPrefix(needle)
        }
    }

    private static func fields(of size: ModelSize) -> [String] {
        [size.displayName, size.creator.displayName, size.engine.displayName, size.pickerSummary]
    }

    /// The models a scope lists, best fit first.
    ///
    /// Downloaded models keep their place in the ranking rather than moving
    /// to the top, so the order always means "how well this fits you", and
    /// each row's button says whether it still needs downloading.
    ///
    /// - Parameters:
    ///   - scope: Which slice of the catalog to list.
    ///   - models: The catalog with its runtime state.
    ///   - spokenLanguages: ISO codes the user speaks. Empty means every
    ///     model fits.
    ///   - search: Free text; empty matches everything.
    ///   - recommended: This Mac's recommended model, listed first.
    ///   - systemLanguages: Apple Speech's languages, when known.
    static func models(
        in scope: ModelPickerScope,
        from models: [WhisperModelInfo],
        spokenLanguages: [String],
        search: String = "",
        recommended: ModelSize? = nil,
        systemLanguages: Set<String>? = nil
    ) -> [ModelSize] {
        let fitOf = { (size: ModelSize) in
            fit(of: size, for: spokenLanguages, systemLanguages: systemLanguages)
        }
        let visible = models.filter { model in
            guard matches(model.size, search: search, systemLanguages: systemLanguages) else { return false }
            switch scope {
            case .forYou:     return fitOf(model.size).coversAll
            case .downloaded: return isInstalled(model)
            case .all:        return true
            }
        }

        // Fit tiers only matter where models that miss a language are listed.
        let tier = { (size: ModelSize) -> Int in
            guard scope != .forYou else { return 0 }
            let fit = fitOf(size)
            return fit.coversAll ? 0 : fit.coversAny ? 1 : 2
        }
        return visible.sorted { lhs, rhs in
            if scope == .downloaded, lhs.isActive != rhs.isActive { return lhs.isActive }
            let lhsTier = tier(lhs.size)
            let rhsTier = tier(rhs.size)
            if lhsTier != rhsTier { return lhsTier < rhsTier }
            let lhsRecommended = lhs.isSupported && lhs.size == recommended
            let rhsRecommended = rhs.isSupported && rhs.size == recommended
            if lhsRecommended != rhsRecommended { return lhsRecommended }
            if lhs.isSupported != rhs.isSupported { return lhs.isSupported }
            let lhsRank = rank(lhs.size)
            let rhsRank = rank(rhs.size)
            if lhsRank != rhsRank { return lhsRank > rhsRank }
            return lhs.size.fileSizeBytes < rhs.size.fileSizeBytes
        }
        .map(\.size)
    }

    /// Whether a model belongs under Downloaded.
    static func isInstalled(_ model: WhisperModelInfo) -> Bool {
        model.isDownloaded || model.isActive || model.isLoading || model.downloadProgress != nil
    }

    /// Accuracy counts twice as much as speed: a fast model that mishears
    /// costs more time than a slower one that does not.
    static func rank(_ size: ModelSize) -> Double {
        size.accuracyScore * 2 + size.speedScore
    }
}

// MARK: - SpokenLanguages

/// The languages someone dictates in, which steer the model picker.
///
/// Stored as comma-separated ISO codes. A missing value means the person
/// has not chosen yet; an empty one means they cleared the list and want
/// every model shown.
enum SpokenLanguages {

    /// At most this many languages are guessed from the system.
    static let maximumGuessed = 3

    /// Parse stored codes, dropping blanks, duplicates, and unknown codes.
    static func decode(_ stored: String) -> [String] {
        normalized(stored.split(separator: ",").map(String.init))
    }

    static func encode(_ codes: [String]) -> String {
        normalized(codes).joined(separator: ",")
    }

    /// The stored list, or a guess when nothing has been stored.
    static func resolve(
        stored: String?,
        selectedLanguage: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [String] {
        if let stored { return decode(stored) }
        return guess(selectedLanguage: selectedLanguage, preferredLanguages: preferredLanguages)
    }

    /// A first guess: the pinned transcription language, then the Mac's
    /// preferred languages (so "en-IN, hi-IN" becomes English and Hindi).
    static func guess(selectedLanguage: String, preferredLanguages: [String]) -> [String] {
        var candidates: [String] = []
        if selectedLanguage != TranscriptionLanguage.auto.code {
            candidates.append(selectedLanguage)
        }
        candidates += preferredLanguages.compactMap { identifier in
            Locale(identifier: identifier).language.languageCode?.identifier
        }
        return Array(normalized(candidates).prefix(maximumGuessed))
    }

    /// Display name for a code, including codes outside the catalog.
    static func displayName(for code: String) -> String {
        TranscriptionLanguage.catalog.first { $0.code == code }?.displayName
            ?? Locale(identifier: "en").localizedString(forLanguageCode: code)
            ?? code
    }

    /// "English", "English and Hindi", "English, Hindi, and French".
    static func list(_ codes: [String]) -> String {
        let names = codes.map(displayName(for:))
        switch names.count {
        case 0:  return ""
        case 1:  return names[0]
        case 2:  return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + ", and " + (names.last ?? "")
        }
    }

    /// System codes that name a catalog language differently.
    static func catalogCode(for code: String) -> String { aliases[code] ?? code }

    private static let aliases = ["nb": "no", "nn": "no", "iw": "he", "in": "id", "jw": "jv"]

    private static func normalized(_ codes: [String]) -> [String] {
        let known = Set(TranscriptionLanguage.selectable.map(\.code))
        var seen = Set<String>()
        return codes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .map(catalogCode(for:))
            .filter { known.contains($0) && seen.insert($0).inserted }
    }
}
