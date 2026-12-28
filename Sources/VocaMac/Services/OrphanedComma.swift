// OrphanedComma.swift
// VocaMac
//
// Decides whether a comma left behind by a removed hesitation still belongs.

import Foundation

/// Speech engines set a hesitation off with commas ("We need to, uh, water the
/// plants"). Removing the word and one comma left the other in the middle of a
/// phrase: "We need to, water the plants". In 508 saved dictations 85
/// hesitations sat between commas, in 47 of them.
///
/// Decided by the words on either side, and only where grammar leaves little
/// doubt; every other comma stays. "Okay, uh, pass the salt" is "Okay, pass the salt",
/// and an aside keeps the comma that opens it ("with, uh, you know, …").
enum OrphanedComma {

    /// - Parameters:
    ///   - before: The word before the comma, lowercased.
    ///   - next: The word after it.
    ///   - following: The word after that, which tells "you know" from "you".
    ///   - rest: The two words after `following`, which tell "to be clear"
    ///     and "to be completely honest" from "to be there".
    static func isOrphaned(before: String, next: String, following: String, rest: [String] = []) -> Bool {
        guard !before.isEmpty, !next.isEmpty else { return false }
        if next == "to", following == "be",
           let word = rest.first(where: { !intensifiers.contains($0) }), toBeAsides.contains(word) { return false }
        guard !asideOpeners.contains(next), !asides.contains("\(next) \(following)") else { return false }
        // "yes we can, uh, we should": a new clause, unless a joining word
        // leads into it ("and, uh, I think").
        if subjects.contains(next) { return joiners.contains(before) }
        if joiners.contains(before) || phraseOpeners.contains(before) { return true }
        if next == "to" || next == "of" { return true }
        // "for this, uh, cupboard" and "build, uh, the shed", but not "I did
        // this, uh, when…" or "the one we use, uh, and then".
        if demonstratives.contains(before) { return !clauseWords.contains(next) && !determiners.contains(next) }
        return objectVerbs.contains(before) && !clauseWords.contains(next)
    }

    private static let joiners: Set<String> = ["and", "or", "than"]

    /// Words no phrase ends on.
    private static let phraseOpeners: Set<String> = [
        "a", "an", "the", "my", "your", "our", "their", "its", "every",
        "of", "to", "for", "with", "from", "at", "by", "into", "onto", "about", "between",
        "is", "are", "was", "were", "am", "be", "been", "being", "not",
        "can", "could", "will", "would", "should", "must", "might", "may", "very", "more",
    ]

    /// Verbs that need an object, so what follows is theirs.
    private static let objectVerbs: Set<String> = [
        "use", "using", "build", "building", "make", "making", "create", "creating", "buy", "buying",
        "support", "supporting", "manage", "managing", "let", "put", "give", "get",
    ]

    private static let demonstratives: Set<String> = ["this", "these", "those"]
    private static let determiners: Set<String> = ["a", "an", "the", "this", "these", "those", "my", "your", "our", "their"]
    private static let subjects: Set<String> = ["i", "we", "he", "she", "they", "i'm", "we're", "they're", "i'll", "we'll"]

    /// First words of an aside or a new thought.
    private static let asideOpeners: Set<String> = [
        "like", "well", "so", "but", "because", "yeah", "yes", "no", "okay", "ok", "right", "let's",
    ]
    private static let asides: Set<String> = [
        "you know", "you see", "i mean", "i guess", "for example", "for instance",
    ]
    /// "to be clear" is an aside; "to be there" is not.
    private static let toBeAsides: Set<String> = ["clear", "honest", "fair", "frank", "precise"]
    private static let intensifiers: Set<String> = [
        "completely", "perfectly", "totally", "absolutely", "entirely", "brutally", "very", "really", "quite", "more",
    ]

    /// Words that start a clause rather than name a thing.
    private static let clauseWords: Set<String> = [
        "and", "or", "that", "if", "when", "while", "where", "which", "who", "how", "why", "then", "it", "there",
        "is", "are", "was", "were", "has", "have", "had", "can", "could", "will", "would", "should", "may",
        "might", "must", "do", "does", "did", "in", "on", "at", "with", "from", "by", "as", "please", "also",
        "just", "you",
        // "I bought this, uh, not that."
        "not",
    ]
}
