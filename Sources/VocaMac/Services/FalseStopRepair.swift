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
/// - The sentence before ends on a word no sentence ends on, written in
///   lowercase ("the", "my", "and"): "check the. Logs" → "check the logs".
///   Not "option A." or "the OR.": a capital letter is a label or an acronym.
/// - The sentence after is a short dependent clause with nothing after it
///   ("Because the server was down."), after a sentence of three words or
///   more: joined, with a comma before "although" and "whereas". Not
///   "Which": "Which is best depends on the task." is a full sentence, so that
///   case goes to the model.
/// - The sentence after opens with "and", "but", "or" or a preposition, is
///   short, has no verb and no comma, and is not a set phrase ("On to the
///   next one.", "By the way, …"): joined.
/// - The engine itself wrote the next word in lowercase ("and I. are all
///   on") while starting its other sentences with a capital: it did not
///   start a sentence there, so the stop goes.
///
/// A full clause after "And" or "But" is ordinary spoken English and stays;
/// `hasUnsettledStop` hands that case to the cleanup model instead, which can
/// join it and whose lowercase `EditMerge` keeps. A question or an
/// exclamation is never touched, nor is a stop after an abbreviation.
enum FalseStopRepair {

    struct Result: Equatable {
        let text: String
        /// Stops removed or turned into commas.
        let joined: Int
    }

    /// Repair `text`. English prose only; the caller decides that.
    ///
    /// - Parameters:
    ///   - isKnownWord: Whether a lowercase word is ordinary vocabulary. A
    ///     word after a removed stop is lowercased only when it is one, and
    ///     the name tagger doesn't read it as a name.
    ///   - terms: The speaker's Dictionary and on-screen terms. One of them
    ///     after a removed stop keeps its capital ("the. Slack channel").
    ///   - pauses: The engine's word timings. A stop spoken straight through
    ///     is never joined by a word rule (`PauseEvidence`).
    static func repair(
        _ text: String, terms: [String] = [], pauses: PauseEvidence? = nil, isKnownWord: (String) -> Bool
    ) -> Result {
        let keptTerms = Set(terms.flatMap { $0.split(separator: " ").map { $0.lowercased() } })
        var current = text
        var joined = 0
        var searchFrom = 0
        // Left to right on the text as repaired so far, so in "milk. And
        // eggs. And bread." the second stop sees "milk and eggs" before it.
        // Found again only after a join: a text whose stops all stay would
        // otherwise be searched and aligned once per stop.
        var stops = candidateStops(in: current)
        var gaps = pauses?.gaps(in: current)
        while let stop = stops.first(where: { $0.markOffset >= searchFrom }) {
            // The engine's own lowercase needs no pause: it says no sentence
            // started there whatever the timing.
            let vetoed = !stop.nextIsLowercase
                && gaps.map { PauseEvidence.spokeThrough($0, wordEndingAt: stop.mark.upperBound) } == true
            guard !vetoed, let join = decide(stop, in: current, terms: keptTerms, isKnownWord: isKnownWord) else {
                searchFrom = stop.markOffset + 1
                continue
            }
            let result = NSMutableString(string: current)
            let nextRange = NSRange(stop.next, in: current)
            let gap = NSRange(stop.mark.lowerBound..<stop.next.lowerBound, in: current)
            result.replaceCharacters(in: nextRange, with: join.next)
            result.replaceCharacters(in: gap, with: join.separator)
            current = result as String
            searchFrom = stop.markOffset + (join.separator as NSString).length
            joined += 1
            stops = candidateStops(in: current)
            gaps = pauses?.gaps(in: current)
        }
        return Result(text: current, joined: joined)
    }

    /// Whether a stop is left that might be a pause the rules couldn't
    /// settle: a statement that opens with a joining word ("But the line was
    /// busy."). The cleanup model judges it. A question or an exclamation
    /// ("Got it. But why?") is the speaker's own sentence.
    static func hasUnsettledStop(_ text: String, pauses: PauseEvidence? = nil) -> Bool {
        let gaps = pauses?.gaps(in: text) ?? [:]
        return candidateStops(in: text).contains { stop in
            // Spoken straight through: the engine's sentence end, not a pause.
            guard !PauseEvidence.spokeThrough(gaps, wordEndingAt: stop.mark.upperBound) else { return false }
            let opener = String(text[stop.next]).lowercased()
            guard coordinators.contains(opener) || subordinators[opener] != nil
                    || modelOnlyOpeners.contains(opener) else { return false }
            let terminator = sentence(after: stop, in: text).terminator
            return terminator == "." || terminator == nil
        }
    }

    // MARK: - Finding stops

    private struct Stop {
        /// The `.` itself, and its UTF-16 offset.
        let mark: Range<String.Index>
        let markOffset: Int
        /// The word before it, as written.
        let previous: String
        /// The word after it.
        let next: Range<String.Index>
        /// Whether the engine wrote the next word in lowercase.
        let nextIsLowercase: Bool
    }

    /// A single full stop after a word, spaces or tabs, then a word with no
    /// capital past its first letter ("The" or "the", not "THE" or "iOS").
    /// The next word sits in a look-ahead, so a one-word sentence's own stop
    /// is found too ("Okay. Fine. But…").
    private static let stopExpression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{M}\p{N}.'’-])([\p{L}\p{M}\p{N}'’-]+)\.[ \t]+(?=([\p{L}][\p{Ll}\p{M}'’]*)(?![\p{L}\p{M}\p{N}]))"#
    )

    private static func candidateStops(in text: String) -> [Stop] {
        guard let stopExpression else { return [] }
        let ns = text as NSString
        return stopExpression.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard let previous = Range(match.range(at: 1), in: text),
                  let next = Range(match.range(at: 2), in: text) else { return nil }
            let word = String(text[previous])
            // "Dr. Patel", "etc. And": the dot is the abbreviation's.
            guard !SentenceAbbreviations.isNonTerminal(Substring(word + ".")),
                  !SentenceAbbreviations.titles.contains(word.lowercased()) else { return nil }
            let markOffset = NSMaxRange(match.range(at: 1))
            guard markOffset < ns.length,
                  let mark = Range(NSRange(location: markOffset, length: 1), in: text) else { return nil }
            let first = text[next].first
            return Stop(mark: mark, markOffset: markOffset, previous: word, next: next,
                        nextIsLowercase: first?.isLowercase == true)
        }
    }

    // MARK: - Deciding

    private static func decide(
        _ stop: Stop, in text: String, terms: Set<String>, isKnownWord: (String) -> Bool
    ) -> (separator: String, next: String)? {
        let nextWord = String(text[stop.next])
        let opener = nextWord.lowercased()
        let before = sentence(before: stop, in: text)
        let after = sentence(after: stop, in: text)
        let previous = stop.previous

        if stop.nextIsLowercase {
            return engineDidNotStartSentence(stop, opener: opener, in: text)
        }

        // The sentence before ends on a word no sentence ends on, written in
        // lowercase: "option A." and "the OR." are a label and an acronym.
        if previous == previous.lowercased(), unendingWords.contains(previous) {
            // "I checked the. The logs": a restart, not a pause. The model's job.
            guard !(restartWords.contains(previous) && restartWords.contains(opener)) else { return nil }
            // "Oh my." is a whole remark.
            if possessives.contains(previous), wordCount(before) < 3 { return nil }
            return (" ", lowercasedIfSafe(nextWord, in: before + " " + after.body, terms: terms, isKnownWord: isKnownWord))
        }
        // Only a statement: a "?" or "!" says the speaker meant it on its own.
        guard after.terminator == "." || after.terminator == nil else { return nil }
        // "No. Because…", "2. Because…": a remark or a list marker before.
        guard previous.contains(where: \.isLetter), wordCount(before) >= 3,
              !after.body.contains(","), !startsSetPhrase(after.body) else { return nil }
        let length = wordCount(after.body)

        if let comma = subordinators[opener] {
            // A lone dependent clause is short; a longer one probably holds a
            // main clause the engine didn't mark with a comma.
            guard length <= 8 else { return nil }
            return (comma ? ", " : " ", opener)
        }
        guard coordinators.contains(opener) || prepositions.contains(opener),
              length <= 6, !hasVerb(after.body) else { return nil }
        return (opener == "but" || opener == "yet" ? ", " : " ", opener)
    }

    /// "and I. are all on": the engine wrote the next word in lowercase, so it
    /// did not start a sentence there. Trusted only when the engine starts
    /// its other sentences with a capital (two or more) and this is its only
    /// lowercase start; an engine that writes no capitals proves nothing.
    private static func engineDidNotStartSentence(
        _ stop: Stop, opener: String, in text: String
    ) -> (separator: String, next: String)? {
        guard stop.previous.contains(where: \.isLetter) else { return nil }
        let starts = sentenceStarts(in: text)
        guard starts.lowercase == 1, starts.capitalised >= 2 else { return nil }
        // "see them. so can you" → "see them, so can you"; "a long time.
        // right?" → "a long time, right?".
        return (commaOpeners.contains(opener) ? ", " : " ", String(text[stop.next]))
    }

    /// The first letter of the text and of each sentence after a full stop,
    /// "?" or "!", counted by case.
    private static func sentenceStarts(in text: String) -> (capitalised: Int, lowercase: Int) {
        var capitalised = 0, lowercase = 0
        var awaiting = true
        var previousWasTerminator = false
        var characters = Array(text)
        characters.append(" ")
        for (index, character) in characters.enumerated() {
            if awaiting, character.isLetter {
                if character.isUppercase { capitalised += 1 } else { lowercase += 1 }
                awaiting = false
            }
            if ".!?".contains(character) {
                previousWasTerminator = !(character == "."
                    && SentenceAbbreviations.isNonTerminal(characters, endingAt: index))
            } else if character.isWhitespace {
                if previousWasTerminator { awaiting = true }
                previousWasTerminator = false
            } else {
                previousWasTerminator = false
            }
        }
        return (capitalised, lowercase)
    }

    /// The sentence that starts at the stop's next word: its text up to the
    /// next sentence end or line break, and that end's mark. A dot ends it
    /// only where a word ends ("5 p.m. we", "version 2.1 ships" go on), and
    /// only when that word is not an abbreviation.
    private static func sentence(after stop: Stop, in text: String) -> (body: String, terminator: Character?) {
        let start = stop.next.lowerBound
        var index = start
        while index < text.endIndex {
            let character = text[index]
            if character.isNewline { return (String(text[start..<index]), nil) }
            if "!?".contains(character) { return (String(text[start..<index]), character) }
            if character == ".", endsWord(at: index, in: text) {
                let wordStart = text[..<index].lastIndex(where: \.isWhitespace).map { text.index(after: $0) }
                    ?? text.startIndex
                if !SentenceAbbreviations.isNonTerminal(text[wordStart...index]) {
                    return (String(text[start..<index]), ".")
                }
            }
            index = text.index(after: index)
        }
        return (String(text[start...]), nil)
    }

    /// Whether the character after `index` closes the word: whitespace, a
    /// closing quote or bracket, or the end of the text.
    private static func endsWord(at index: String.Index, in text: String) -> Bool {
        let next = text.index(after: index)
        guard next < text.endIndex else { return true }
        let character = text[next]
        return character.isWhitespace || "\"'”’)]}".contains(character)
    }

    /// The sentence that ends at the stop, back to the previous sentence end
    /// or line break.
    private static func sentence(before stop: Stop, in text: String) -> String {
        let head = text[..<stop.mark.lowerBound]
        let start = head.lastIndex { ".!?\n\r".contains($0) }.map { head.index(after: $0) } ?? head.startIndex
        return String(head[start...])
    }

    private static func wordCount(_ text: String) -> Int {
        text.split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") }.count
    }

    /// Whether `body` opens with a phrase that is a remark of its own ("On
    /// to the next one.", "By the way…", "Yet another delay.").
    private static func startsSetPhrase(_ body: String) -> Bool {
        let words = body.lowercased().split { !($0.isLetter || $0 == "'" || $0 == "’") }.map(String.init)
        return setPhrases.contains { phrase in
            phrase.count <= words.count && Array(words.prefix(phrase.count)) == phrase
        }
    }

    /// Whether the tagger finds a verb in `sentence`, read as English with its
    /// first word in lowercase (a capitalised opener reads as a noun).
    private static func hasVerb(_ sentence: String) -> Bool {
        let lowered = sentence.prefix(1).lowercased() + sentence.dropFirst()
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = lowered
        // A short fragment may be too little to identify the language, and
        // "nothing tagged" must not read as "no verb".
        tagger.setLanguage(.english, range: lowered.startIndex..<lowered.endIndex)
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
    /// as a name in its sentence and the speaker doesn't list as a term; as
    /// spoken otherwise ("the. Priya" → "the Priya").
    private static func lowercasedIfSafe(
        _ word: String, in context: String, terms: Set<String>, isKnownWord: (String) -> Bool
    ) -> String {
        let lowered = word.lowercased()
        let base = lowered.replacingOccurrences(of: "’", with: "'").split(separator: "'").first.map(String.init) ?? lowered
        guard base != "i", !EditMerge.keepsCapital.contains(base), !terms.contains(lowered) else { return word }
        if coordinators.contains(base) || subordinators[base] != nil || prepositions.contains(base)
            || unendingWords.contains(base) { return lowered }
        guard isKnownWord(lowered) else { return word }
        // Tagged in the sentence it joins, which says more than the fragment.
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = context
        tagger.setLanguage(.english, range: context.startIndex..<context.endIndex)
        guard let range = context.range(of: word, options: .backwards) else { return word }
        let (tag, _) = tagger.tag(at: range.lowerBound, unit: .word, scheme: .nameType)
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

    /// Possessives, which also close a remark ("Oh my.", "Yours."), so they
    /// need a sentence of some length before them.
    private static let possessives: Set<String> = ["my", "your", "our", "their", "its"]

    /// Openers that make "the. The logs" a restart rather than a pause.
    private static let restartWords: Set<String> = [
        "a", "an", "the", "my", "your", "our", "their", "its", "this", "that", "these", "those",
    ]

    /// Openers that join with no comma ("and oranges") or, for "but" and
    /// "yet", after one.
    static let coordinators: Set<String> = ["and", "but", "or", "nor", "yet"]

    /// Openers that take a comma when the engine's own lowercase joins them.
    private static let commaOpeners: Set<String> = ["but", "yet", "so", "right"]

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

    /// Phrases that open a remark of their own, never the end of the
    /// sentence before.
    private static let setPhrases: [[String]] = [
        ["on", "to"], ["on", "it"], ["by", "the", "way"], ["in", "short"], ["in", "fact"],
        ["in", "other", "words"], ["in", "any", "case"], ["for", "example"], ["for", "instance"],
        ["for", "now"], ["of", "course"], ["at", "least"], ["at", "last"], ["about", "time"],
        ["until", "then"], ["until", "next", "time"], ["yet", "another"], ["because", "of"],
        ["with", "pleasure"], ["for", "sure"], ["to", "be", "honest"], ["in", "the", "meantime"],
    ]
}
