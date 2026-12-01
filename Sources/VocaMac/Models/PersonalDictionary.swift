// PersonalDictionary.swift
// VocaMac
//
// The user's own words: vocabulary terms that must be spelled their way,
// replacements for words an engine keeps getting wrong, and corrections
// VocaMac noticed the user making.

import Foundation

/// Rewrite what an engine heard into what the user meant, e.g.
/// "get hub" → "GitHub". Applied to every engine's output.
struct WordReplacement: Identifiable, Codable, Equatable {
    var id: UUID
    /// One or more spoken forms, comma-separated. Matching ignores case.
    var heard: String
    /// Exactly what to type instead.
    var replacement: String

    init(id: UUID = UUID(), heard: String, replacement: String) {
        self.id = id
        self.heard = heard
        self.replacement = replacement
    }

    /// Each non-empty spoken form in `heard`.
    var heardForms: [String] {
        heard.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var isValid: Bool {
        !heardForms.isEmpty && !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A correction VocaMac saw the user make to dictated text.
struct CorrectionSuggestion: Identifiable, Codable, Equatable {
    /// What was typed.
    var heard: String
    /// What the user changed it to.
    var corrected: String
    var occurrences: Int
    var lastSeen: Date
    /// The language of the dictation it was seen in; nil in suggestions
    /// saved before this was recorded.
    var language: String?
    /// Where the suggestion came from; nil for an edit the user made.
    var source: Source?

    /// Evidence for a term other than the user's own edit (see
    /// `TermSuggestionFinder`).
    enum Source: String, Codable {
        /// A name or identifier on screen replaced what was heard.
        case screen
        /// A name the spell checker doesn't know, said in several dictations.
        case frequent
    }

    var id: String { Self.key(heard: heard, corrected: corrected) }

    static func key(heard: String, corrected: String) -> String {
        "\(heard.lowercased())→\(corrected)"
    }
}

/// What VocaMac does when it sees the user correct a dictated word.
enum LearnCorrectionsMode: String, CaseIterable, Identifiable, Codable {
    case off
    case suggest
    case automatic

    var id: String { rawValue }

    /// New installs learn on their own: a fixed spelling is right from the
    /// next dictation, with Undo on screen. Installs that already use the
    /// Dictionary keep Suggest (`AppState.settleLearnModeDefault`).
    static let defaultMode: LearnCorrectionsMode = .automatic

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .suggest: return "Suggest words"
        case .automatic: return "Add automatically"
        }
    }

    var description: String {
        switch self {
        case .off:
            return "VocaMac doesn't look at text after typing it."
        case .suggest:
            return "When you fix a word VocaMac typed, it suggests adding your spelling to the dictionary."
        case .automatic:
            return "When you fix a name or term VocaMac typed, your spelling is added to the dictionary right away, with Undo on screen. Other fixes are suggested."
        }
    }
}

/// Everything the output pipeline needs to apply the personal dictionary to
/// one dictation.
struct DictionaryContext {
    var vocabulary: [String]
    var replacements: [WordReplacement]
    /// Names and identifiers read from the screen when recording started.
    var contextTerms: [String]
    /// Whether a word is ordinary vocabulary in the dictation's language.
    var isKnownWord: (String) -> Bool
    /// Fillers the user always deletes, learned from their edits and
    /// removed like "um" (`PersonalFillers`).
    var removedWords: [String] = []
    /// Words (normalized, see `DictionaryCorrector.normalized`) the engine
    /// decoded with low confidence, or nil when it reports no confidence.
    /// Only real words that may have been misheard need it; see
    /// `RecognitionConfidence`.
    var lowConfidenceWords: Set<String>?
    /// The engine's word timings, when it gave them: where the speaker
    /// paused (`PauseEvidence`, `FalseStopRepair`).
    var pauses: PauseEvidence?

    var isEmpty: Bool {
        vocabulary.isEmpty && replacements.isEmpty && contextTerms.isEmpty
    }
}

extension WordReplacement {
    /// Two replacements fire on a shared spoken form, so only one can win.
    ///
    /// The same text with different spoken forms is not a conflict: both
    /// rows are needed to keep every form working.
    static func overlaps(_ a: WordReplacement, _ b: WordReplacement) -> Bool {
        let forms = Set(a.heardForms.map { $0.lowercased() })
        return b.heardForms.contains { forms.contains($0.lowercased()) }
    }
}
