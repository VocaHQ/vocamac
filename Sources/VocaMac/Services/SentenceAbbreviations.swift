// SentenceAbbreviations.swift
// VocaMac
//
// The full stops that do not end a sentence: abbreviations and ellipses.

import Foundation

/// Words whose final `.` belongs to the word, not the sentence.
///
/// Capitalising after every full stop turned "at 5 p.m. and then" into "at
/// 5 p.m. And then" and "e.g. the build" into "e.g. The build". The rules
/// that add a capital consult this first. They only ever decline to *add*
/// one: a capital the speech engine wrote after "p.m." stays, because there
/// the abbreviation really did end the sentence.
enum SentenceAbbreviations {

    /// Abbreviations written with a final dot, lowercased. Only forms that
    /// rarely end a sentence and are never ordinary words once the dot is
    /// gone: "no." and "min." are left out because "No. That's wrong." and
    /// "Give it a min. Then…" are as likely.
    static let words: Set<String> = [
        "e.g.", "i.e.", "etc.", "vs.", "approx.", "a.m.", "p.m.", "cf.", "fig.", "al.",
        "mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "sr.", "jr.",
    ]

    /// Titles that lead into a name ("Dr. Patel"): a full stop after one never
    /// ends a sentence, so a line or paragraph is never broken after it.
    static let titles: Set<String> = ["mr", "mrs", "ms", "dr", "st", "vs", "prof", "sr", "jr"]

    /// Whether `word` — the text from the last whitespace up to and including
    /// a terminal mark — ends in a dot that is not a sentence end: a listed
    /// abbreviation, an initialism ("U.S.", "e.g."), or an ellipsis.
    static func isNonTerminal(_ word: Substring) -> Bool {
        var trimmed = word
        let openers: Set<Character> = ["(", "[", "\"", "'", "“", "‘"]
        while let first = trimmed.first, openers.contains(first) { trimmed = trimmed.dropFirst() }
        guard trimmed.last == "." else { return false }
        // "wait..." — the thought trails off; what follows need not start a sentence.
        if trimmed.hasSuffix("..") { return true }
        let lowered = trimmed.lowercased()
        if words.contains(lowered) { return true }
        return isInitialism(lowered)
    }

    /// The word ending at `index` (inclusive) in `characters`, back to the
    /// previous whitespace.
    static func isNonTerminal(_ characters: [Character], endingAt index: Int) -> Bool {
        var start = index
        while start > 0, !characters[start - 1].isWhitespace { start -= 1 }
        return isNonTerminal(Substring(String(characters[start...index])))
    }

    /// Single letters each followed by a dot, two or more: "u.s.", "e.g.".
    private static func isInitialism(_ word: String) -> Bool {
        let characters = Array(word)
        guard characters.count >= 4, characters.count.isMultiple(of: 2) else { return false }
        for (offset, character) in characters.enumerated() {
            if offset.isMultiple(of: 2) {
                guard character.isLetter else { return false }
            } else {
                guard character == "." else { return false }
            }
        }
        return true
    }
}
