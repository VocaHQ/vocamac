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

    /// "i", "i'm", "i'll", "i've", "i'd", "i'd've" as whole words. Not
    /// "i.e.", "i)", "i-th", a path ("src/i"), an identifier ("i_count",
    /// "arr[i]") or an address ("i@…"); `namesTheLetter` rules out the rest.
    private static let expression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}.'’\-/_\[@])i(?=(?:['’](?:m|ll|ve|d(?:['’]ve)?))?(?![\p{L}\p{N}'’\-/_)\]@])(?!\.\p{L}))"#
    )

    /// Words that name the letter or a variable before it: "the variable i".
    private static let letterWordsBefore: Set<String> = ["variable", "letter", "vowel", "iterator", "subscript"]
    /// Words that make a bare "i" a variable after it: "i equals zero".
    /// "is" too: "I is" is never the pronoun.
    private static let letterWordsAfter: Set<String> = ["equals", "plus", "minus", "is"]

    /// `text` with each standalone lowercase "i" capitalised, and how many.
    static func capitalizingPronoun(_ text: String) -> (text: String, count: Int) {
        guard text.contains("i"), let expression else { return (text, 0) }
        let result = NSMutableString(string: text)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let ns = text as NSString
        var count = 0
        for match in matches.reversed() where !namesTheLetter(match.range, in: ns) {
            result.replaceCharacters(in: match.range, with: "I")
            count += 1
        }
        return (result as String, count)
    }

    /// The letter, not the pronoun: "the variable i", "i equals 0", a quoted
    /// letter (`"i"`), or a list marker at the start of a line ("i. first").
    private static func namesTheLetter(_ range: NSRange, in text: NSString) -> Bool {
        let head = text.substring(to: range.location)
        let tail = text.substring(from: NSMaxRange(range))
        // Neighbouring words count only within the same phrase: across a
        // comma or a full stop ("the letter, i think", "you and i. Is that
        // right?") they belong to something else.
        if let before = adjacentWord(in: head, atEnd: true), letterWordsBefore.contains(before) { return true }
        guard range.length == 1 else { return false }
        let quotes: Set<Character> = ["\"", "'", "“", "”", "‘", "’"]
        if let previous = head.last, let next = tail.first, quotes.contains(previous), quotes.contains(next) {
            return true
        }
        let lineStart = head.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
        if lineStart.allSatisfy(\.isWhitespace), tail.first == "." { return true }
        return adjacentWord(in: tail, atEnd: false).map(letterWordsAfter.contains) ?? false
    }

    /// The word right next to the "i", lowercased: the last word of `text`
    /// (`atEnd`) or its first, when only spaces separate it from the "i".
    private static func adjacentWord(in text: String, atEnd: Bool) -> String? {
        let pattern = atEnd ? #"(\p{L}+)[ \t]+$"# : #"^[ \t]+(\p{L}+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return text[range].lowercased()
    }
}
