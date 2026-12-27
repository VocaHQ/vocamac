// RecognitionHints.swift
// VocaMac
//
// Shapes Dictionary vocabulary into the recognition hint each engine accepts.
//
// Whisper takes the terms as prompt tokens (see `WhisperService`), Apple
// Speech as `AnalysisContext` contextual strings, Parakeet as a CTC
// vocabulary boost, Qwen3-ASR as hotwords (`SherpaService.hotwords`), and a
// custom endpoint as a "Glossary:" prompt. The other ONNX models take no
// hint; every engine still gets `DictionaryCorrector` after transcription.

import Foundation

enum RecognitionHints {

    /// Apple Speech treats contextual strings as a bias list; a short list
    /// of the user's own words works better than a whole glossary.
    static let maximumContextualStrings = 100

    /// FluidAudio's CTC word spotter is tuned for up to about 100 terms, and
    /// false positives rise quickly for very short ones ("or" → "VR").
    static let maximumBoostTerms = 100
    static let minimumBoostTermLength = 4

    /// Words FluidAudio's rescorer would happily "find" everywhere.
    private static let boostStopwords: Set<String> = [
        "about", "after", "again", "also", "because", "been", "being", "could",
        "does", "each", "from", "have", "here", "into", "just", "like", "made",
        "make", "more", "most", "much", "only", "other", "over", "said", "same",
        "some", "such", "than", "that", "their", "them", "then", "there", "these",
        "they", "this", "those", "very", "want", "well", "were", "what", "when",
        "where", "which", "while", "will", "with", "would", "your",
    ]

    /// Parse a raw vocabulary string into individual terms. Terms are
    /// separated by newlines or commas; surrounding whitespace and blank
    /// entries are dropped.
    static func vocabularyTerms(from vocabulary: String) -> [String] {
        vocabulary
            .split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Terms in a comma/newline vocabulary string, first spelling wins.
    static func terms(from vocabulary: String) -> [String] {
        var seen = Set<String>()
        return vocabularyTerms(from: vocabulary)
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// Contextual strings for Apple Speech, in the order the user gave them.
    static func contextualStrings(from vocabulary: String) -> [String] {
        Array(terms(from: vocabulary).suffix(maximumContextualStrings))
    }

    /// Terms worth a CTC boost pass on Parakeet.
    ///
    /// `recognitionVocabulary` puts the user's own words last, so keep the
    /// tail when trimming to the cap.
    static func boostTerms(from vocabulary: String) -> [String] {
        let usable = terms(from: vocabulary).filter { term in
            let letters = term.filter { $0.isLetter || $0.isNumber }
            return letters.count >= minimumBoostTermLength
                && !boostStopwords.contains(term.lowercased())
        }
        return Array(usable.suffix(maximumBoostTerms))
    }

    /// Replacement targets that read like a term rather than a snippet.
    ///
    /// "get hub" → "GitHub" makes GitHub a good hint; a replacement that
    /// types an email address or a sentence is not something to listen for.
    static func isHintableReplacement(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...32).contains(trimmed.count),
              trimmed.contains(where: \.isLetter),
              !trimmed.contains("@"), !trimmed.contains("/"), !trimmed.contains(":") else { return false }
        return trimmed.split(whereSeparator: \.isWhitespace).count <= 3
    }
}

/// Download state of Parakeet's vocabulary boost model.
enum VocabularyBoostStatus: Equatable {
    case notDownloaded
    case downloading
    case ready
    /// The download failed.
    case failed(String)
    /// Removing it failed, so some or all of it is still on this Mac.
    case removalFailed(String)

    /// Whether there are files to remove.
    var isRemovable: Bool {
        switch self {
        case .ready, .removalFailed: return true
        case .notDownloaded, .downloading, .failed: return false
        }
    }

    /// Whether to fetch the boost model without being asked: the selected
    /// model can use it, the Dictionary holds a term the boost can listen for,
    /// the model isn't on this Mac, and the user never removed it. A failed
    /// download waits for the user's "Try again" rather than retrying on
    /// every change.
    static func downloadsAutomatically(
        model: ModelSize?, vocabulary: String, status: VocabularyBoostStatus, removedByUser: Bool
    ) -> Bool {
        model?.reportsWordTimings == true && status == .notDownloaded && !removedByUser
            && !RecognitionHints.boostTerms(from: vocabulary).isEmpty
    }
}
