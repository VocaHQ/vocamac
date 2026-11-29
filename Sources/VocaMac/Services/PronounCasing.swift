// PronounCasing.swift
// VocaMac
//
// Writes the English pronoun "I" with its capital.

import Foundation

/// "i think i'll go" → "I think I'll go", without the model.
///
/// A lowercase "i" used to be a reason on its own to run the cleanup model
/// (`CleanupNeed`), and with Smart Cleanup off it was never fixed. English
/// prose only: the caller decides that, and Code and Terminal keep "i" as a
/// loop variable.
enum PronounCasing {

    /// "i", "i'm", "i'll", "i've", "i'd" as whole words. Not "i.e.", "i)" (a
    /// list marker), "i-th", a path ("src/i") or an identifier ("i_count").
    private static let expression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}.'’\-/_])i(?=(?:['’](?:m|ll|ve|d))?(?![\p{L}\p{N}'’\-/_)])(?!\.\p{L}))"#
    )

    /// `text` with each standalone lowercase "i" capitalised, and how many.
    static func capitalizingPronoun(_ text: String) -> (text: String, count: Int) {
        guard text.contains("i"), let expression else { return (text, 0) }
        let result = NSMutableString(string: text)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            result.replaceCharacters(in: match.range, with: "I")
        }
        return (result as String, matches.count)
    }
}
