// FalseStopRepair.swift
// VocaMac
//
// Joins a sentence the speech engine split at a thinking pause.

import Foundation
import NaturalLanguage

/// Parakeet and Apple Speech write a pause in the middle of a clause as a
/// full stop: "I was going to call her. But the line was busy." The skip
/// check then saw a punctuated, capitalised text and the cleanup model was
/// never asked (docs/ACCURACY.md, "pause stops").
///
/// This repairs the stops the words alone prove wrong, and leaves the rest:
///
/// - The sentence before ends on a word no sentence ends on ("the", "my",
///   "and"): "check the. Logs" → "check the logs".
/// - The sentence after is a dependent clause with nothing after it ("Because
///   the server was down."): joined, with a comma before "although" and
///   "whereas". Not "Which": "Which is best depends on the task." is a full
///   sentence, so that case goes to the model.
/// - The sentence after opens with "and", "but", "or" or a preposition and
///   has no verb ("And oranges.", "But not today.", "On the table."): joined.
///
/// A full clause after "And" or "But" is ordinary spoken English and stays;
/// `hasUnsettledStop` hands that case to the cleanup model instead, which can
/// join it and whose lowercase `EditMerge` now keeps. A question or an
/// exclamation is never touched, nor is a stop after an abbreviation.
enum FalseStopRepair {

    struct Result: Equatable {
        let text: String
        /// Stops removed or turned into commas.
        let joined: Int
    }

    /// Repair `text`. English prose only; the caller decides that.
    ///
    /// - Parameter isKnownWord: Whether a lowercase word is ordinary
    ///   vocabulary. A word after a removed stop is lowercased only when it
    ///   is one, and the name tagger doesn't read it as a name.
    static func repair(_ text: String, isKnownWord: (String) -> Bool) -> Result {
        let stops = candidateStops(in: text)
        guard !stops.isEmpty else { return Result(text: text, joined: 0) }
        let result = NSMutableString(string: text)
        var joined = 0
        // From the end, so earlier offsets stay valid; each decision reads
        // the text as spoken.
        for stop in stops.reversed() {
            guard let join = decide(stop, in: text, isKnownWord: isKnownWord) else { continue }
            let nextRange = NSRange(stop.next, in: text)
            let gap = NSRange(stop.mark.lowerBound..<stop.next.lowerBound, in: text)
            result.replaceCharacters(in: nextRange, with: join.next)
            result.replaceCharacters(in: gap, with: join.separator)
            joined += 1
        }
        return Result(text: result as String, joined: joined)
    }

    /// Whether a stop is left that might be a pause the rules couldn't
    /// settle: a sentence that opens with a joining word ("But the line was
    /// busy."). The cleanup model judges it.
    static func hasUnsettledStop(_ text: String) -> Bool {
        candidateStops(in: text).contains { stop in
            let opener = String(text[stop.next]).lowercased()
            return coordinators.contains(opener) || subordinators[opener] != nil || modelOnlyOpeners.contains(opener)
        }
    }

    // MARK: - Finding stops

    private struct Stop {
        /// The `.` itself.
        let mark: Range<String.Index>
        /// The word before it, and the capitalised word after it.
        let previous: String
        let next: Range<String.Index>
    }

    /// Every ". Word" inside a line: a single full stop after a word that is
    /// not an abbreviation, spaces, then a word with a capital first letter
    /// only ("The", not "THE" or "iOS").
    private static func candidateStops(in text: String) -> [Stop] {
        let pattern = #"(?<![\p{L}\p{N}.'’-])([\p{L}\p{N}'’-]+)\.[ \t]+(\p{Lu}[\p{Ll}'’]*)(?![\p{L}\p{N}])"#
        let ns = text as NSString
        return matchGroups(pattern, in: text).compactMap { groups -> Stop? in
            guard groups.count == 3,
                  let previous = Range(groups[1], in: text),
                  let next = Range(groups[2], in: text) else { return nil }
            let word = String(text[previous])
            // "Dr. Patel", "etc. And": the dot is the abbreviation's.
            guard !SentenceAbbreviations.isNonTerminal(Substring(word + ".")),
                  !SentenceAbbreviations.titles.contains(word.lowercased()) else { return nil }
            let markLocation = NSMaxRange(groups[1])
            guard markLocation < ns.length,
                  let mark = Range(NSRange(location: markLocation, length: 1), in: text) else { return nil }
            return Stop(mark: mark, previous: word, next: next)
        }
    }

    private static func matchGroups(_ pattern: String, in text: String) -> [[NSRange]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { match.range(at: $0) }
        }
    }

    // MARK: - Deciding

    private static func decide(
        _ stop: Stop, in text: String, isKnownWord: (String) -> Bool
    ) -> (separator: String, next: String)? {
        let nextWord = String(text[stop.next])
        let opener = nextWord.lowercased()
        let after = sentence(after: stop, in: text)

        // The sentence before ends on a word no sentence ends on.
        if unendingWords.contains(stop.previous.lowercased()) {
            return (" ", lowercasedIfSafe(nextWord, in: after.body, isKnownWord: isKnownWord))
        }
        // Only a sentence that ends in a full stop (or the text's end): a "?"
        // or "!" says the speaker meant it on its own.
        guard after.terminator == "." || after.terminator == nil else { return nil }

        if let comma = subordinators[opener] {
            // "Because the server was down, we waited." is a full sentence:
            // its main clause follows the comma. Only a lone clause joins.
            guard !after.body.contains(",") else { return nil }
            return (comma ? ", " : " ", opener)
        }
        // "That's it. And thanks." is two remarks; a phrase finishing a
        // sentence needs a sentence of some length before it to finish.
        guard coordinators.contains(opener) || prepositions.contains(opener),
              wordCount(sentence(before: stop, in: text)) >= 3, !hasVerb(after.body) else { return nil }
        return (opener == "but" || opener == "yet" ? ", " : " ", opener)
    }

    /// The sentence that starts at the stop's next word: its text up to the
    /// next sentence end or line break, and that end's mark.
    private static func sentence(after stop: Stop, in text: String) -> (body: String, terminator: Character?) {
        var index = stop.next.lowerBound
        while index < text.endIndex {
            let character = text[index]
            if character.isNewline { return (String(text[stop.next.lowerBound..<index]), nil) }
            if "!?".contains(character) { return (String(text[stop.next.lowerBound..<index]), character) }
            if character == "." {
                let wordStart = text[..<index].lastIndex(where: \.isWhitespace).map { text.index(after: $0) }
                    ?? text.startIndex
                if !SentenceAbbreviations.isNonTerminal(text[wordStart...index]) {
                    return (String(text[stop.next.lowerBound..<index]), ".")
                }
            }
            index = text.index(after: index)
        }
        return (String(text[stop.next.lowerBound...]), nil)
    }

    /// The sentence that ends at the stop, back to the previous sentence end
    /// or line break.
    private static func sentence(before stop: Stop, in text: String) -> String {
        let head = text[..<stop.mark.lowerBound]
        let start = head.lastIndex { ".!?\n\r".contains($0) }.map { head.index(after: $0) } ?? head.startIndex
        return String(head[start...])
    }

    private static func wordCount(_ text: String) -> Int {
        text.split { !($0.isLetter || $0.isNumber || $0 == "'") }.count
    }

    /// Whether the tagger finds a verb in `sentence`, read with its first
    /// word in lowercase (a capitalised opener reads as a noun).
    private static func hasVerb(_ sentence: String) -> Bool {
        let lowered = sentence.prefix(1).lowercased() + sentence.dropFirst()
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = lowered
        var found = false
        tagger.enumerateTags(
            in: lowered.startIndex..<lowered.endIndex, unit: .word, scheme: .lexicalClass,
            options: [.omitWhitespace, .omitPunctuation]
        ) { tag, _ in
            if tag == .verb { found = true }
            return !found
        }
        return found
    }

    /// `word` lowercased when it is an ordinary word the tagger doesn't read
    /// as a name in its sentence; as spoken otherwise ("the. Priya" →
    /// "the Priya").
    private static func lowercasedIfSafe(_ word: String, in sentence: String, isKnownWord: (String) -> Bool) -> String {
        let lowered = word.lowercased()
        let base = lowered.replacingOccurrences(of: "’", with: "'").split(separator: "'").first.map(String.init) ?? lowered
        guard base != "i", !EditMerge.keepsCapital.contains(base) else { return word }
        if coordinators.contains(base) || subordinators[base] != nil || prepositions.contains(base)
            || unendingWords.contains(base) { return lowered }
        guard isKnownWord(lowered) else { return word }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        let (tag, _) = tagger.tag(at: sentence.startIndex, unit: .word, scheme: .nameType)
        guard tag != .personalName, tag != .placeName, tag != .organizationName else { return word }
        return lowered
    }

    // MARK: - Word lists

    /// Words a sentence never ends on. Not "to", "in", "on", "of" or "is":
    /// "log in.", "what it is." and "the one I was thinking of." are real
    /// endings. Not "her" ("call her.") or "though" ("thanks, though.").
    static let unendingWords: Set<String> = [
        "a", "an", "the", "my", "your", "our", "their", "its",
        "and", "but", "or", "nor", "because", "although", "unless", "whereas", "than", "very",
    ]

    /// Openers that join with no comma ("and oranges") or, for "but" and
    /// "yet", after one.
    static let coordinators: Set<String> = ["and", "but", "or", "nor", "yet"]

    /// Openers of a dependent clause, and whether a comma goes before them.
    static let subordinators: [String: Bool] = [
        "because": false, "unless": false, "than": false,
        "although": true, "whereas": true,
    ]

    /// Openers that may join the sentence before but may as well start one
    /// ("Which is best depends on the task."). Only the model decides.
    static let modelOnlyOpeners: Set<String> = ["which"]

    /// Prepositions that open a phrase finishing the sentence before ("I
    /// left it. On the table.").
    static let prepositions: Set<String> = [
        "of", "to", "in", "on", "at", "for", "with", "from", "by", "into", "about", "until", "without",
    ]
}
