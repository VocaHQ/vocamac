// EditMerge.swift
// VocaMac
//
// Applies a cleanup model's answer one edit at a time: every safe edit is
// kept, every risky one is put back as spoken. A cleanup is never thrown
// away whole.

import Foundation

/// A small model's cleanup is usually right in most places and wrong in one:
/// it removes the fillers, fixes a spelling, punctuates — and changes "15" to
/// "10" or drops a sentence. Judging the answer as a whole forces a choice
/// between keeping the damage and losing every good edit.
///
/// This lines the answer up against the original and decides each difference
/// on its own. Kept:
///
/// - punctuation, including a spoken "comma" / "period" written as a mark
/// - a capital at the start of a sentence, and "i" → "I"
/// - a misspelling corrected to a real word ("expender" → "expander")
/// - "do not" ↔ "don't" and other contractions
/// - a misheard word respelled as a name or term the speaker listed ("ask
///   cloud" → "ask Claude" when Claude is in the glossary), spelled close to
///   what was heard
/// - hesitations, fillers, stutters ("if if", "what what what", "you can
///   see you can see", "diff different"), and
///   restarts the speaker abandoned; "scratch that" at the High level
///
/// Everything else — a changed number, name, or word, an added word, a dropped
/// sentence, a dropped question mark — stays as the user said it. The Light
/// level keeps every spoken word and takes punctuation and capitals only.
enum EditMerge {

    struct Result: Equatable {
        let text: String
        /// Edits taken from the model.
        let applied: Int
        /// Edits the model made that were left as spoken.
        let skipped: Int
    }

    static func merge(
        original: String,
        candidate: String,
        level: CleanupLevel,
        allowsEnglishGrammar: Bool = false,
        names: Set<String> = [],
        glossary: [String] = [],
        lowConfidenceWords: Set<String>? = nil,
        isKnownWord: (String) -> Bool
    ) -> Result {
        let source = tokens(in: original)
        let target = tokens(in: candidate)
        guard !source.isEmpty else {
            return Result(text: original, applied: 0, skipped: 0)
        }
        if source.count * max(target.count, 1) > 4_000_000 {
            // Bound alignment memory on long dictations. Pair sentences only
            // when their structure survived; never guess a missing boundary.
            let originals = CleanupContext.sentences(original)
            let candidates = CleanupContext.sentences(candidate)
            guard originals.count > 1, originals.count == candidates.count else {
                return Result(text: original, applied: 0, skipped: 1)
            }
            var parts: [String] = []
            var applied = 0, skipped = 0
            for (sourcePart, targetPart) in zip(originals, candidates) {
                let result = merge(original: sourcePart, candidate: targetPart, level: level,
                                   allowsEnglishGrammar: allowsEnglishGrammar, names: names,
                                   glossary: glossary, lowConfidenceWords: lowConfidenceWords,
                                   isKnownWord: isKnownWord)
                parts.append(TranscriptCleanup.preservingOuterWhitespace(of: sourcePart, in: result.text))
                applied += result.applied
                skipped += result.skipped
            }
            return Result(text: parts.joined(), applied: applied, skipped: skipped)
        }
        let operations = align(source, target)
        // An answer that adds more new words than a cleanup ever would, or
        // adds words while keeping under half of the user's, isn't an edit —
        // the model answered or rewrote — so take nothing from it, not even
        // punctuation. An answer that only removes words can't be an answer;
        // the per-edit rules below decide which removals are safe.
        let sourceWords = source.filter(\.isWord).count
        let keptWords = operations.filter {
            if case .match(let o, _) = $0 { return source[o].isWord } else { return false }
        }.count
        let newWords = operations.filter {
            if case .insert(let c) = $0 { return target[c].isWord } else { return false }
        }.count
        guard sourceWords == 0 || (newWords <= max(3, sourceWords / 2)
                                   && (newWords <= 1 || Double(keptWords) / Double(sourceWords) >= minimumSharedWords)) else {
            return Result(text: original, applied: 0, skipped: 1)
        }

        var output: [Emitted] = []
        // Line breaks that belonged to removed words: the next word written
        // keeps the deepest break among them and its own, so "Heading\num
        // then" becomes "Heading\nthen" and a deletion spanning a paragraph
        // break still leaves the paragraph break.
        var pendingLineBreak: String?
        func write(_ token: Token, leading: String) {
            output.append(Emitted(token: token, leading: pendingLineBreak.map { mergedLeading(carried: $0, own: leading) } ?? leading))
            pendingLineBreak = nil
        }
        var applied = 0
        var skipped = 0
        var index = 0
        while index < operations.count {
            if case .match(let o, let c) = operations[index] {
                let openedSentence = o == 0 || [".", "!", "?"].contains(source[o - 1].text)
                write(matchedCase(source[o], target[c], sentenceStart: endsSentence(output),
                                  joinsSentence: o > 0 && openedSentence && !endsSentence(output)
                                      && joinsLowercase(source[o], target[c], names: names, glossary: glossary,
                                                        isKnownWord: isKnownWord)),
                      leading: source[o].leading)
                if source[o].text != output[output.count - 1].token.text { applied += 1 }
                index += 1
                continue
            }
            // A hunk: everything up to the next match.
            var removed: [Int] = []
            var added: [Int] = []
            while index < operations.count {
                switch operations[index] {
                case .delete(let o): removed.append(o)
                case .insert(let c): added.append(c)
                case .match: break
                }
                if case .match = operations[index] { break }
                index += 1
            }
            let nextMatch = operations[index...].first { if case .match = $0 { return true } else { return false } }
            var following: [Token] = []
            var next: Token?
            if case .match(let o, _) = nextMatch {
                following = source[o...].filter(\.isWord)
                next = source[o]
            }
            let sentence = output.reversed().prefix { ![".", "!", "?"].contains($0.token.text) }.reversed().map(\.token)
            let hunk = Hunk(
                removed: removed.map { source[$0] }, added: added.map { target[$0] },
                preceding: output.map(\.token).filter(\.isWord),
                precedingInSentence: sentence.filter(\.isWord),
                following: following, sentenceStart: endsSentence(output),
                previous: output.last?.token, next: next
            )
            // A name is spelled the way the speaker's engine heard it. The
            // spell checker doesn't know "Priya", so it must never be the
            // judge of a "fix" to one.
            let respellsName = hunk.addedWords.count == 1 && hunk.removedWords.count == 1
                && names.contains(hunk.removedWords[0].key)
            // A listed term is spelled the way the speaker said to spell it,
            // so it may respell even a name.
            let respellsToListedTerm = level != .light && isGlossaryRespelling(
                hunk, glossary: glossary, lowConfidenceWords: lowConfidenceWords, isKnownWord: isKnownWord
            )
            if respellsToListedTerm || !respellsName && (isSafe(hunk, level: level, isKnownWord: isKnownWord)
                || (level == .grammar && allowsEnglishGrammar && isGrammarRepair(hunk, isKnownWord: isKnownWord))) {
                pendingLineBreak = deepestBreak(hunk.removed.map(\.leading) + [pendingLineBreak].compactMap { $0 })
                for token in hunk.added { write(token, leading: token.leading) }
                applied += 1
            } else if let mark = dictatedMark(replacedIn: hunk) {
                // "hi Dana comma thanks" → the model wrote "Hi Dana. Thanks".
                // The speaker asked for a comma, so that is the mark written.
                write(Token(text: mark, leading: "", key: mark, isWord: false), leading: "")
                applied += 1
            } else {
                // A refused word change can still end the sentence: keep the
                // punctuation the model put after it ("expender" →
                // "expander." keeps "expender" and the period).
                var trailing: [Token] = []
                // Never at the very start: a refused "I'm late, " before
                // the first word would leave the text opening with a comma.
                if !hunk.removedWords.isEmpty || !hunk.addedWords.isEmpty,
                   hunk.removed.last?.isWord ?? !output.isEmpty {
                    // A period or comma only: a "?" or "!" from a refused
                    // rewrite would change what kind of sentence it is.
                    trailing = hunk.added.reversed().prefix { [".", ","].contains($0.text) }.reversed()
                }
                if let opener = openingConjunction(in: hunk, before: trailing) {
                    // "next sprint and the last thing" → the model wrote "next
                    // sprint. The last thing". The "and" it dropped opens the
                    // new sentence; "next sprint and." would end the old one
                    // on a word that can't end it.
                    for token in trailing { write(token, leading: token.leading) }
                    for (offset, token) in hunk.removed[opener...].enumerated() {
                        let starts = offset == 0 && endsSentence(output)
                        write(starts ? capitalised(token) : token,
                              leading: offset == 0 && token.leading.isEmpty ? " " : token.leading)
                    }
                } else {
                    for token in hunk.removed { write(token, leading: token.leading) }
                    // After words the model only dropped, a comma is a guess:
                    // "Actually I think this is" answered with "Actually,
                    // this is" would read "Actually I think, this is". A
                    // period still marks a sentence end that is really there.
                    if hunk.addedWords.isEmpty { trailing.removeAll { $0.text == "," } }
                    for token in trailing { write(token, leading: token.leading) }
                }
                skipped += 1
            }
        }
        // Grammar edits can depend on one another. If any edit is unsafe,
        // retry without grammar rather than applying half a grammatical rewrite.
        if level == .grammar, allowsEnglishGrammar, skipped > 0 {
            return merge(original: original, candidate: candidate, level: level,
                         allowsEnglishGrammar: false, names: names, glossary: glossary,
                         lowConfidenceWords: lowConfidenceWords, isKnownWord: isKnownWord)
        }
        return Result(text: render(output), applied: applied, skipped: skipped)
    }

    /// The deeper line break of the two, followed by the indentation of the
    /// line the word actually starts: its own when it began a line ("\n    "
    /// keeps its four spaces), otherwise the removed word's.
    private static func mergedLeading(carried: String, own: String) -> String {
        guard let breaks = deepestBreak([carried, own]), let lastBreak = breaks.lastIndex(of: "\n") else { return own }
        let indentationSource = own.contains("\n") ? own : carried
        let indentation = indentationSource.lastIndex(of: "\n")
            .map { indentationSource[indentationSource.index(after: $0)...] } ?? ""
        return String(breaks[...lastBreak]) + indentation
    }

    /// The whitespace with the most line breaks, or nil when none has one.
    private static func deepestBreak(_ candidates: [String]) -> String? {
        candidates.filter { $0.contains("\n") }.max { lhs, rhs in
            lhs.filter { $0 == "\n" }.count < rhs.filter { $0 == "\n" }.count
        }
    }

    /// Share of the user's words the answer must keep to count as an edit.
    static let minimumSharedWords = 0.5

    // MARK: - Deciding one edit

    private struct Hunk {
        let removed: [Token]
        let added: [Token]
        let preceding: [Token]
        /// Words already written in the current sentence.
        let precedingInSentence: [Token]
        let following: [Token]
        let sentenceStart: Bool
        /// The token written just before the edit, and the one right after.
        let previous: Token?
        let next: Token?

        var removedWords: [Token] { removed.filter(\.isWord) }
        var addedWords: [Token] { added.filter(\.isWord) }
    }

    private static func isSafe(_ hunk: Hunk, level: CleanupLevel, isKnownWord: (String) -> Bool) -> Bool {
        // A protected technical span or snippet is never edited.
        guard !hunk.removed.contains(where: \.isProtected), !hunk.added.contains(where: \.isProtected) else {
            return false
        }
        guard preservesStructuralPunctuation(hunk) else { return false }
        // A question stays a question.
        let questionsBefore = hunk.removed.filter { $0.text == "?" }.count
        guard hunk.added.filter({ $0.text == "?" }).count >= questionsBefore else { return false }

        let removedWords = hunk.removedWords
        let addedWords = hunk.addedWords

        // Punctuation only. A new "?" needs a sentence that opens like a
        // question: "can you send it" earns one, "we might ship today" —
        // which the model reworded to "Will we ship today?" — does not.
        if removedWords.isEmpty, addedWords.isEmpty {
            guard hunk.added.allSatisfy({ allowedPunctuation.contains($0.text) }) else { return false }
            // Emphasis and word-internal punctuation carry meaning too.
            guard hunk.added.filter({ $0.text == "!" }).count == hunk.removed.filter({ $0.text == "!" }).count else { return false }
            if hunk.previous?.isWord == true, hunk.next?.isWord == true,
               hunk.removed.contains(where: { ["-", "–", "—"].contains($0.text) && $0.leading.isEmpty }),
               hunk.next?.leading.isEmpty == true { return false }
            // Nor is a new dash stuck to the word before it: "option B—build"
            // is a compound, not punctuation, and "option B— build" is
            // malformed. The next word keeps the user's space either way, so
            // only a spaced dash ("works — mostly") reads right.
            if hunk.previous?.isWord == true, hunk.next?.isWord == true,
               hunk.added.contains(where: { ["-", "–", "—"].contains($0.text) && $0.leading.isEmpty }) { return false }
            // "well water" must not become "Well, water". An unmarked
            // opener may be part of the sentence, not a discourse filler.
            if hunk.removed.isEmpty, hunk.precedingInSentence.count == 1,
               let previous = hunk.previous?.key,
               CleanupSalvage.openingFillers.union(["like", "now", "right"]).contains(previous),
               hunk.next?.isWord == true,
               hunk.added.contains(where: { [",", ".", ";", ":", "—", "–"].contains($0.text) }) { return false }
            if hunk.added.contains(where: { $0.text == "?" }), questionsBefore == 0 {
                let sentence = hunk.precedingInSentence.map(\.key)
                // "can you…", or "hey, can you…" / "so what…" after an opener.
                let start = sentence.first.map { questionLeadIns.contains($0) } == true ? 1 : 0
                return sentence.count > start && questionOpeners.contains(sentence[start])
            }
            return true
        }
        // New words are new content.
        if removedWords.isEmpty { return false }

        if addedWords.isEmpty {
            // "comma" → "," — also when the mark is already written beside it.
            let spoken = removedWords.map(\.key).joined(separator: " ")
            if let mark = spokenPunctuation[spoken],
               hunk.added.contains(where: { $0.text == mark }) || hunk.previous?.text == mark || hunk.next?.text == mark {
                return true
            }
            return level != .light && isSafeDeletion(hunk, level: level, isKnownWord: isKnownWord)
        }

        // Light promises punctuation and capitals only: no word changes.
        guard level != .light else { return false }
        // One word for one word: a spelling fix.
        if removedWords.count == 1, addedWords.count == 1 {
            let before = removedWords[0].key, after = addedWords[0].key
            if isSpellingFix(before, after, isKnownWord: isKnownWord) { return true }
        }
        // "do not" ↔ "don't"
        if expandContractions(removedWords.map(\.key)) == expandContractions(addedWords.map(\.key)) {
            return true
        }
        return false
    }

    private static func isSafeDeletion(_ hunk: Hunk, level: CleanupLevel, isKnownWord: (String) -> Bool) -> Bool {
        let words = hunk.removedWords.filter { !WritingStyleEngine.isHesitationWord($0.key) }
        guard let first = words.first else { return true }
        let keys = words.map(\.key)
        let phrase = keys.joined(separator: " ")
        let commaNearby = hunk.removed.contains { $0.text == "," }
            || hunk.previous?.text == "," || hunk.next?.text == ","

        if CleanupSalvage.openingFillers.contains(phrase) || phrase == "like", hunk.sentenceStart, commaNearby {
            return true
        }
        if CleanupSalvage.commaFillers.contains(phrase), commaNearby {
            return true
        }
        // "if if", "what what what", "you can see you can see": the same
        // words sit right beside the deletion.
        if CleanupSalvage.repeatedPhraseLength(
            keys,
            following: hunk.following.prefix(CleanupSalvage.longestRepeatedPhrase).map(\.key),
            preceding: hunk.preceding.suffix(CleanupSalvage.longestRepeatedPhrase).map(\.key)
        ) != nil {
            return true
        }
        // "diff different", "sor sorry", "S see", "sn scan", "web website": a
        // cut-off start of the next word, with nothing between them. A lone letter only
        // opens a sentence: mid-sentence it is usually a label ("option B
        // build", "use x xcode").
        if keys.count == 1, hunk.removed.count == 1, let next = hunk.following.first,
           hunk.next?.isWord == true, hunk.previous.map({ $0.isWord || [".", "!", "?", ","].contains($0.text) }) ?? true,
           isCutOffStart(first.key, of: next.key, allowsLetter: hunk.sentenceStart, isKnownWord: isKnownWord)
            || isClippedWord(first.key, of: next.key) {
            return true
        }
        // "I want to, I need to": an abandoned start the next words redo.
        if (2...6).contains(keys.count), let next = hunk.following.first, next.key == first.key,
           keys.last.map({ CleanupSalvage.unfinishedEndings.contains($0) }) == true,
           hunk.removed.contains(where: { [",", "—", "-"].contains($0.text) }) {
            return true
        }
        // "send it to John, no, Mary": the model resolved a correction the
        // rules don't cover. High only, with an explicit cue, a short first
        // value that matches the replacement in form, and never in a
        // negative sentence ("I can't do John, no, …" isn't a correction).
        if level == .high, isModelResolvedCorrection(keys: keys, words: words, hunk: hunk) {
            return true
        }
        // "…, scratch that, …": the speaker asked for it.
        if level == .high, keys.count <= 40, phrase.hasSuffix("scratch that") || phrase.hasSuffix("never mind") {
            return true
        }
        return false
    }

    private static func isModelResolvedCorrection(keys: [String], words: [Token], hunk: Hunk) -> Bool {
        guard let cueLength = SpokenCorrectionResolver.cues
            .map({ $0.split(separator: " ").map(String.init) })
            .first(where: { cue in cue.count < keys.count && Array(keys.suffix(cue.count)) == cue })?.count
        else { return false }
        let first = Array(words.dropLast(cueLength))
        // A correction stays inside one sentence, as in the rule-based
        // resolver: "meet on Thursday. Actually, wait, Friday morning works
        // better." is a second sentence, and dropping the first value from it
        // left "meet on Friday morning works better".
        guard !hunk.removed.contains(where: { [".", "!", "?"].contains($0.text) }) else { return false }
        guard (1...3).contains(first.count), let replacement = hunk.following.first,
              !hunk.precedingInSentence.contains(where: {
                  SpokenCorrectionResolver.negations.contains($0.key) || $0.key.hasSuffix("n't")
              }) else { return false }
        // "the red one" / "the blue one": same opening word.
        if first.count >= 2, first[0].key == replacement.key { return true }
        // "John" / "Mary": two names.
        let isName = { (token: Token) in token.text.first?.isUppercase == true && token.text != "I" }
        return first.count == 1 && isName(first[0]) && isName(replacement)
    }

    private static func isSpellingFix(_ before: String, _ after: String, isKnownWord: (String) -> Bool) -> Bool {
        guard before.allSatisfy(\.isLetter), after.allSatisfy(\.isLetter),
              before.first == after.first,
              !negations.contains(before), !negations.contains(after),
              !isKnownWord(before), isKnownWord(after) else { return false }
        let distance = editDistance(before, after)
        return distance <= (before.count <= 4 ? 1 : 2)
    }

    /// Grammar is opt-in and deliberately bounded. A nearby explicit subject
    /// permits agreement, never a tense change. Articles require a recognized
    /// construction; arbitrary added function words can reverse meaning.
    private static func isGrammarRepair(_ hunk: Hunk, isKnownWord: (String) -> Bool) -> Bool {
        guard !hunk.removed.contains(where: \.isProtected), !hunk.added.contains(where: \.isProtected),
              preservesStructuralPunctuation(hunk),
              hunk.added.filter({ !$0.isWord }).allSatisfy({ allowedPunctuation.contains($0.text) }),
              hunk.removed.filter({ $0.text == "?" }).count == hunk.added.filter({ $0.text == "?" }).count,
              hunk.added.filter({ $0.text == "!" }).count == hunk.removed.filter({ $0.text == "!" }).count else { return false }
        return CleanupGrammar.accepts(
            removed: hunk.removedWords.map(\.key), added: hunk.addedWords.map(\.key),
            preceding: hunk.precedingInSentence.map(\.key), following: hunk.following.map(\.key),
            isKnownWord: isKnownWord
        )
    }

    /// Whether the edit writes a listed term, exactly as listed, over the
    /// words that were heard for it: spelled close ("cloud" → "Claude",
    /// "Prya" → "Priya") or the same letters ("open ai" → "OpenAI"). Even
    /// a name may be respelled this way: the speaker said how it is spelled.
    ///
    /// Respelling real words as a term that only sounds like them ("cloud"
    /// → "Claude") needs the same evidence `DictionaryCorrector` asks for
    /// when the engine reports confidence: one of the words was decoded
    /// unsure (`lowConfidenceWords`). A word the engine was sure of stays.
    /// With no confidence reported (nil), spelling closeness decides, as
    /// before. The same letters ("open ai" → "OpenAI") never need it.
    private static func isGlossaryRespelling(
        _ hunk: Hunk, glossary: [String], lowConfidenceWords: Set<String>?, isKnownWord: (String) -> Bool
    ) -> Bool {
        guard !glossary.isEmpty,
              (1...3).contains(hunk.removedWords.count), (1...3).contains(hunk.addedWords.count),
              !hunk.removed.contains(where: \.isProtected), !hunk.added.contains(where: \.isProtected),
              preservesStructuralPunctuation(hunk),
              hunk.added.filter({ !$0.isWord }).allSatisfy({ allowedPunctuation.contains($0.text) }),
              hunk.added.filter({ $0.text == "?" }).count >= hunk.removed.filter({ $0.text == "?" }).count,
              hunk.added.filter({ $0.text == "!" }).count == hunk.removed.filter({ $0.text == "!" }).count
        else { return false }
        // "not in" is spelled close to "Notion", but dropping a negation
        // is never a respelling.
        guard !hunk.removedWords.contains(where: { negations.contains($0.key) || $0.key.hasSuffix("n't") })
        else { return false }
        let written = hunk.addedWords.map(\.text)
        guard let term = glossary.first(where: {
            $0 == written.joined(separator: " ") || $0 == written.joined()
        }) else { return false }
        let heard = DictionaryCorrector.normalized(hunk.removedWords.map(\.text).joined())
        let listed = DictionaryCorrector.normalized(term)
        if heard == listed { return true }
        guard ParakeetVocabularyBoost.isSpelledClose(heard: heard, term: listed) else { return false }
        return hasMishearingEvidence(hunk.removedWords.map(\.text), lowConfidenceWords: lowConfidenceWords, isKnownWord: isKnownWord)
    }

    /// Whether `words` may have been misheard: the engine reports no
    /// confidence, one of them isn't a word, or it was decoded unsure.
    static func hasMishearingEvidence(
        _ words: [String], lowConfidenceWords: Set<String>?, isKnownWord: (String) -> Bool
    ) -> Bool {
        guard let lowConfidenceWords else { return true }
        let keys = words.map(DictionaryCorrector.normalized).filter { !$0.isEmpty }
        return keys.contains { !isKnownWord($0) || lowConfidenceWords.contains($0) }
    }

    /// The mark the speaker dictated, when the model replaced the spoken word
    /// with a different one ("comma" → "."). The same mark is `isSafe`'s to
    /// accept.
    private static func dictatedMark(replacedIn hunk: Hunk) -> String? {
        guard hunk.addedWords.isEmpty, !hunk.added.isEmpty, hunk.removed.allSatisfy(\.isWord),
              hunk.added.allSatisfy({ allowedPunctuation.contains($0.text) }),
              let mark = spokenPunctuation[hunk.removedWords.map(\.key).joined(separator: " ")],
              hunk.previous?.isWord == true else { return nil }
        return mark
    }

    /// Where the kept words of a refused deletion start, when they open with
    /// a conjunction and the model put `trailing` punctuation in their place.
    /// Punctuation the speaker had before the conjunction gives way to the
    /// model's, so "fine, and then" with "fine. Then" reads "fine. And then".
    private static func openingConjunction(in hunk: Hunk, before trailing: [Token]) -> Int? {
        guard !trailing.isEmpty, hunk.addedWords.isEmpty,
              let index = hunk.removed.firstIndex(where: \.isWord),
              openingConjunctions.contains(hunk.removed[index].key),
              hunk.removed[..<index].allSatisfy({ [",", ";", ":", "—", "–", "-"].contains($0.text) })
        else { return nil }
        return index
    }

    /// Conjunctions that open a clause and never close one. "So", "then",
    /// and "also" are left out: "I think so." and "see you then." end there.
    private static let openingConjunctions: Set<String> = ["and", "but", "or", "because", "plus", "just"]

    private static func capitalised(_ token: Token) -> Token {
        guard token.isWord, token.text == token.text.lowercased() else { return token }
        return Token(text: token.text.prefix(1).uppercased() + token.text.dropFirst(),
                     leading: token.leading, key: token.key, isWord: true)
    }

    /// Quotes, brackets, and other structural symbols are literal data, not
    /// punctuation for the model to add or remove as part of a word edit.
    private static func preservesStructuralPunctuation(_ hunk: Hunk) -> Bool {
        let original = hunk.removed.filter { !$0.isWord && !allowedPunctuation.contains($0.text) }.map(\.text)
        let proposed = hunk.added.filter { !$0.isWord && !allowedPunctuation.contains($0.text) }.map(\.text)
        return original == proposed
    }

    // MARK: - Tables

    private static let allowedPunctuation: Set<String> = [",", ".", "!", "?", ";", ":", "—", "–", "-", "…"]

    private static let spokenPunctuation: [String: String] = [
        "comma": ",", "period": ".", "full stop": ".", "question mark": "?",
        "exclamation mark": "!", "exclamation point": "!", "colon": ":", "semicolon": ";",
    ]

    private static let negations: Set<String> = ["not", "no", "never", "nor", "neither", "without", "cannot"]

    private static let realOneLetterWords: Set<String> = ["a", "i", "o"]

    /// Whether `fragment` is a clipped start of `next`: "diff" of "different",
    /// "S" of "see", or a two- or three-letter slur of its opening such as
    /// "sn" of "scan". `next` must be an ordinary word, so identifiers
    /// ("ts tsx") are never shortened. A single letter counts only where the
    /// caller allows it, and "a", "I", and "o" are words; the system spell
    /// checker accepts every letter, so letters are judged by that list alone.
    static func isCutOffStart(
        _ fragment: String, of next: String, allowsLetter: Bool, isKnownWord: (String) -> Bool
    ) -> Bool {
        guard !fragment.isEmpty, fragment.allSatisfy(\.isLetter), next.allSatisfy(\.isLetter),
              next.count > fragment.count, fragment.first == next.first, isKnownWord(next) else { return false }
        if fragment.count == 1 {
            guard allowsLetter, !realOneLetterWords.contains(fragment) else { return false }
            // A clipped "code" isn't heard as the letter C, so "C code" is the language.
            if fragment == "c" || fragment == "g" {
                return next.dropFirst().first.map { "eiy".contains($0) } ?? false
            }
            return true
        }
        guard !isKnownWord(fragment) else { return false }
        if next.hasPrefix(fragment) { return true }
        guard fragment.count <= 3 else { return false }
        var remaining = next[...]
        for letter in fragment {
            guard let index = remaining.firstIndex(of: letter) else { return false }
            remaining = remaining[remaining.index(after: index)...]
        }
        return true
    }

    /// Whether `fragment`, a real word, is still a clipped start of `next`
    /// when the model removed it: "web website", "sub substantial". Only for
    /// words of three or more letters that `next` goes well past, and never
    /// an inflection ("view views", "run running") or a word that commonly
    /// comes before a longer one on purpose ("add address", "use user").
    static func isClippedWord(_ fragment: String, of next: String) -> Bool {
        guard fragment.count >= 3, next.count >= fragment.count + 3, next.hasPrefix(fragment),
              fragment.allSatisfy(\.isLetter), next.allSatisfy(\.isLetter),
              !wordsBeforeLongerWords.contains(fragment) else { return false }
        var rest = next.dropFirst(fragment.count)
        if rest.first == fragment.last, rest.count > 1 { rest = rest.dropFirst() }
        return !inflections.contains(String(rest)) && !inflections.contains(String(next.dropFirst(fragment.count)))
    }

    private static let inflections: Set<String> = [
        "s", "es", "ed", "d", "ing", "ings", "er", "ers", "est", "ly", "y", "ies", "ied", "ment", "ments",
        "ness", "able", "ful", "less", "ion", "ions", "ation", "ations", "ity", "al", "ally", "ive",
    ]

    private static let wordsBeforeLongerWords: Set<String> = [
        "add", "use", "run", "set", "get", "put", "pass", "port", "test", "check", "build", "log", "list",
        "load", "read", "start", "stop", "push", "pull", "sort", "find", "open", "close", "save", "show",
        "view", "edit", "make", "take", "type", "call", "print", "copy", "move", "fix", "mark", "sign",
        "form", "help", "back", "over", "under", "out", "down", "any", "some", "every", "all", "can",
        "not", "for", "the", "and", "but", "are", "was", "his", "her", "our", "you", "new", "now", "own",
        "one", "two", "see", "too", "off", "end", "top", "key", "man", "car", "air", "sun", "day", "way",
        "work", "home", "line", "time", "water", "fire", "book", "hand", "head", "side", "land", "light",
    ]

    private static let questionLeadIns: Set<String> = ["hey", "hi", "so", "okay", "ok", "well", "and", "but", "also", "oh"]

    private static let questionOpeners: Set<String> = [
        "can", "could", "would", "will", "should", "shall", "may", "might", "must", "is", "are", "am",
        "was", "were", "do", "does", "did", "have", "has", "had", "what", "why", "how", "when", "where",
        "who", "whom", "whose", "which", "isn't", "aren't", "don't", "doesn't", "didn't", "can't", "won't",
        "what's", "where's", "who's", "how's", "when's", "why's", "wouldn't", "couldn't", "shouldn't",
        "haven't", "hasn't", "wasn't", "weren't",
    ]

    private static let pronouns: Set<String> = [
        "i", "you", "he", "she", "it", "we", "they", "me", "him", "her", "us", "them",
    ]

    private static let contractions: [String: [String]] = [
        "don't": ["do", "not"], "doesn't": ["does", "not"], "didn't": ["did", "not"],
        "isn't": ["is", "not"], "aren't": ["are", "not"], "wasn't": ["was", "not"], "weren't": ["were", "not"],
        "can't": ["can", "not"], "cannot": ["can", "not"], "won't": ["will", "not"], "wouldn't": ["would", "not"],
        "shouldn't": ["should", "not"], "couldn't": ["could", "not"], "haven't": ["have", "not"],
        "hasn't": ["has", "not"], "hadn't": ["had", "not"],
        // 'd can mean had/would and 's can mean is/has; do not expand them
        // without parsing tense and the rest of the clause.
        "i'm": ["i", "am"], "i've": ["i", "have"], "i'll": ["i", "will"],
        "let's": ["let", "us"], "we're": ["we", "are"], "you're": ["you", "are"], "they're": ["they", "are"],
        "we'll": ["we", "will"], "you'll": ["you", "will"], "they'll": ["they", "will"],
        "we've": ["we", "have"], "you've": ["you", "have"], "they've": ["they", "have"],
    ]

    private static func expandContractions(_ words: [String]) -> [String] {
        words.flatMap { contractions[$0.replacingOccurrences(of: "’", with: "'")] ?? [$0] }
    }

    // MARK: - Tokens

    fileprivate struct Token {
        let text: String
        /// Whitespace before it in its own text.
        let leading: String
        /// Lowercased word, or the punctuation itself; what alignment compares.
        let key: String
        let isWord: Bool

        /// `RewriteProtectedText` placeholders and masked snippets.
        var isProtected: Bool {
            text.contains("VOCAKEEP") || text.unicodeScalars.contains { (0xE000...0xF8FF).contains($0.value) }
        }
    }

    private struct Emitted {
        let token: Token
        let leading: String
    }

    private static let tokenExpression = try? NSRegularExpression(
        pattern: #"(\s*)(VOCAKEEPX*\d+END|[\p{L}\p{M}\p{N}]+(?:['’][\p{L}\p{M}]+)*|\S)"#
    )

    private static func tokens(in text: String) -> [Token] {
        guard let tokenExpression else { return [] }
        let ns = text as NSString
        return tokenExpression.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            let word = ns.substring(with: match.range(at: 2))
            let isWord = word.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
            return Token(
                text: word, leading: ns.substring(with: match.range(at: 1)),
                key: isWord ? word.lowercased().replacingOccurrences(of: "’", with: "'") : word,
                isWord: isWord
            )
        }
    }

    /// The model's capital for a sentence start or "I"; the user's otherwise,
    /// so "iPhone", "GitHub", and names keep their casing. The one lowercase
    /// taken is `joinsSentence`: a word that opened a sentence the model
    /// joined to the one before.
    private static func matchedCase(_ original: Token, _ candidate: Token, sentenceStart: Bool,
                                    joinsSentence: Bool = false) -> Token {
        guard original.text != candidate.text, original.isWord else { return original }
        if original.text == "i", candidate.text == "I" { return candidate }
        if joinsSentence {
            return Token(text: original.text.lowercased(), leading: original.leading, key: original.key, isWord: true)
        }
        if sentenceStart, original.text == original.text.lowercased(),
           candidate.text == candidate.text.prefix(1).uppercased() + candidate.text.dropFirst() {
            // The model's capital on the user's own spelling: "let's" becomes
            // "Let's", not the "Let’s" a model writes with a curly apostrophe.
            return capitalised(original)
        }
        return original
    }

    /// Whether the model lowercased a capitalised sentence opener that it
    /// joined to the sentence before ("call her. But the line" → "call her,
    /// but the line"). Taking the comma but not the lowercase left "her,
    /// But". Only for an ordinary word that is not a name the speaker said
    /// ("Will", "May", "Mark" read as names stay capitalised), "I", or a
    /// word with a capital inside it.
    private static func joinsLowercase(
        _ original: Token, _ candidate: Token, names: Set<String>, glossary: [String], isKnownWord: (String) -> Bool
    ) -> Bool {
        // A term the speaker listed ("Notion") is spelled as listed.
        guard !glossary.contains(where: { $0.caseInsensitiveCompare(original.text) == .orderedSame }) else { return false }
        let lowered = original.text.lowercased()
        guard candidate.text == lowered, original.text != lowered,
              original.text.dropFirst() == lowered.dropFirst() else { return false }
        let base = original.key.split(separator: "'").first.map(String.init) ?? original.key
        guard base != "i", !names.contains(original.key), !keepsCapital.contains(base) else { return false }
        return isKnownWord(lowered)
    }

    /// Words that are names (of people, months, days or apps) often enough to
    /// keep their capital mid-sentence.
    static let keepsCapital: Set<String> = [
        "may", "will", "mark", "bill", "pat", "sue", "rose", "june", "april", "august", "grace", "hope",
        "joy", "faith", "frank", "jack", "max", "art", "ray", "dawn", "summer", "victor", "chase",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "september", "october", "november", "december",
        // Apps whose names are words; the tagger reads "Zoom" after "and then" as a verb.
        "zoom", "slack", "signal", "teams", "notion", "linear", "excel", "stripe", "discord", "outlook", "keynote",
        "safari",
    ]

    private static func endsSentence(_ output: [Emitted]) -> Bool {
        guard let last = output.last?.token.text else { return true }
        return [".", "!", "?", "…"].contains(last)
    }

    /// Every token keeps the spacing it had in its own text, so "re-review"
    /// and "one-day" stay joined and "," hugs its word. Two words that end up
    /// side by side after a deletion get a space between them.
    private static func render(_ output: [Emitted]) -> String {
        var text = ""
        for (index, item) in output.enumerated() {
            if index == 0 {
                if item.leading.contains("\n") { text += item.leading }
            } else if item.leading.isEmpty, item.token.isWord, output[index - 1].token.isWord {
                text += " "
            } else {
                text += item.leading
            }
            text += item.token.text
        }
        return text
    }

    // MARK: - Alignment

    private enum Operation {
        case match(Int, Int)
        case delete(Int)
        case insert(Int)
    }

    /// Longest common subsequence on the keys; among equal alignments,
    /// earlier words are dropped first, so a repeat loses its first copy.
    private static func align(_ source: [Token], _ target: [Token]) -> [Operation] {
        let rows = source.count, columns = target.count
        var lengths = [[Int32]](repeating: [Int32](repeating: 0, count: columns + 1), count: rows + 1)
        if columns > 0 {
            for i in stride(from: rows - 1, through: 0, by: -1) {
                for j in stride(from: columns - 1, through: 0, by: -1) {
                    lengths[i][j] = source[i].key == target[j].key
                        ? lengths[i + 1][j + 1] + 1
                        : max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
        }
        var operations: [Operation] = []
        var i = 0, j = 0
        while i < rows || j < columns {
            if i < rows, j < columns, lengths[i + 1][j] != lengths[i][j], source[i].key == target[j].key {
                operations.append(.match(i, j)); i += 1; j += 1
            } else if i < rows, j >= columns || lengths[i + 1][j] >= lengths[i][j + 1] {
                operations.append(.delete(i)); i += 1
            } else {
                operations.append(.insert(j)); j += 1
            }
        }
        return operations
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var previous = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...max(b.count, 1) where !b.isEmpty {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return a.isEmpty ? b.count : previous[b.count]
    }
}
