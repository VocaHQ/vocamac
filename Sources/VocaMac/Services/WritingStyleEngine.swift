// WritingStyleEngine.swift
// VocaMac
//
// Shapes a finished utterance for the app that is about to receive it.
// Pure and deterministic: same input plus same rules always yields the same
// output, so a misformatted result is reproducible from a bug report.

import Foundation

/// Applies a `WritingStyleRules` pipeline to one dictated utterance.
enum WritingStyleEngine {

    // MARK: - Entry point

    /// Format `text` for a style.
    ///
    /// Pipeline order matters. Structural commands run before symbol
    /// substitution so "new line" has already split the text, and the
    /// capitalization / punctuation / spacing polish runs last on the final
    /// shape.
    ///
    /// - Parameters:
    ///   - text: The trimmed utterance from the transcription engine. Spans
    ///     that must not be reshaped (an expanded snippet) may arrive masked
    ///     as `TextPlaceholder` scalars; they pass through untouched.
    ///   - rules: The resolved rules for the target app.
    ///   - globalAutoCapitalize: The Dictation preference, used by `.inherit`.
    ///   - globalTrailingSpace: The Dictation preference, used by `.inherit`.
    ///   - startsInLowercase: A lowercase start learned for the app, applied
    ///     after the rules' own capitalization, whatever it is.
    ///   - isKnownWord: Whether a lowercase word is ordinary vocabulary, for
    ///     a lowercase start. Without it the first word keeps its capital.
    static func format(
        _ text: String,
        rules: WritingStyleRules,
        globalAutoCapitalize: Bool,
        globalTrailingSpace: Bool,
        startsInLowercase: Bool = false,
        isKnownWord: ((String) -> Bool)? = nil
    ) -> String {
        guard !text.isEmpty else { return text }

        var result = text

        // 1. Leading filler.
        if rules.filler == .trimLeading {
            result = trimLeadingFiller(result)
        }

        // 2. Structural commands.
        if rules.newlineCommands {
            result = applyNewlineCommands(result)
        }
        if rules.listMarkers {
            result = applyListMarkers(result)
        }

        // 3. Symbols, identifiers, and paths. Everything this pass produces
        //    stays masked until the polish below has run, so sentence case
        //    cannot rewrite a filename into a different filename.
        let symbols = SpokenSymbolTransformer.applyMasking(
            result,
            tiers: rules.spokenSymbols,
            pathStitching: rules.pathStitching,
            caseCommandsEnabled: rules.caseCommands
        )
        result = symbols.text

        // 4. Emphasis markup.
        if rules.emphasisDialect != .none {
            result = applyEmphasis(result, dialect: rules.emphasisDialect)
        }

        // 5. Capitalization.
        let shouldCapitalize: Bool
        switch rules.capitalization {
        case .inherit, .lowercaseStart: shouldCapitalize = globalAutoCapitalize
        case .off:                      shouldCapitalize = false
        case .sentences:                shouldCapitalize = true
        }
        if shouldCapitalize {
            // Passthrough rules promise the pre-writing-styles pipeline byte
            // for byte — that is both what the master toggle reverts to and
            // what the Plain style is. The style-aware capitalization is an
            // improvement, but it is still a change, so it belongs only to
            // styles that shape their output. "Start in lowercase" changes
            // only the first letter, so it keeps the legacy pass.
            var shaping = rules
            if shaping.capitalization == .lowercaseStart { shaping.capitalization = .inherit }
            result = DictationOutputFormatter.capitalizeSentences(
                result,
                scope: shaping == .passthrough ? .legacy : .styleAware
            )
        }
        if rules.capitalization == .lowercaseStart || startsInLowercase, let isKnownWord {
            result = LearnedCasing.lowercasingStart(result, isKnownWord: isKnownWord)
        }

        // 6. Terminal punctuation.
        switch rules.terminalPunctuation {
        case .leaveAsIs:
            break
        case .stripTrailingPeriod:
            // Styles for commands (Code, Terminal: paths, and no sentence
            // capitals): there "etc." is a name with a dot added.
            let isForCommands = rules.pathStitching && rules.capitalization == .off
            result = DictationOutputFormatter.stripTrailingPeriod(result, keepsAbbreviations: !isForCommands)
        case .ensurePeriod:
            result = DictationOutputFormatter.ensureTerminalPeriod(result)
        }

        // 7. Trailing space.
        let shouldAppendSpace: Bool
        switch rules.trailingSpace {
        case .inherit: shouldAppendSpace = globalTrailingSpace
        case .on:      shouldAppendSpace = true
        case .off:     shouldAppendSpace = false
        }
        if shouldAppendSpace {
            result = DictationOutputFormatter.appendTrailingSpace(result)
        }

        // 8. Unmask the spans from step 3. Masks the caller supplied (snippet
        //    expansions) are left in place for the caller to restore.
        return symbols.restore(in: result)
    }

    /// Convenience overload taking a style rather than pre-resolved rules.
    static func format(
        _ text: String,
        style: WritingStyle,
        globalAutoCapitalize: Bool,
        globalTrailingSpace: Bool
    ) -> String {
        format(
            text,
            rules: style.defaultRules,
            globalAutoCapitalize: globalAutoCapitalize,
            globalTrailingSpace: globalTrailingSpace
        )
    }

    // MARK: - Filler

    /// Drop filler words from the start of an utterance only.
    ///
    /// Position-locked on purpose: "so" mid-sentence is almost always real,
    /// while a leading "um, so" is almost always not.
    static func trimLeadingFiller(_ text: String) -> String {
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var removed = 0

        while words.count > 1 {
            let candidate = words[0]
            if candidate.isEmpty {
                words.removeFirst()
                removed += 1
                continue
            }
            let (core, _) = SpokenSymbolTransformer.splitTrailingPunctuation(candidate)
            guard SpokenSymbolTransformer.leadingFillers.contains(core.lowercased()) else { break }
            words.removeFirst()
            removed += 1
        }

        // Never strip the whole utterance — "ok" on its own is a real answer.
        guard removed > 0, !words.isEmpty else { return text }
        return words.joined(separator: " ")
    }

    // MARK: - Hesitations

    /// "um", "umm", "uh", "uhh", "uhm", "erm", "hm", "hmm" — sounds, not words.
    /// Deliberately narrow: "like", "so", and "you know" are real words often
    /// enough that only the model may judge them, and "mm" is millimetres.
    ///
    /// Matched as a whole word, with the punctuation right after it.
    /// Letters, digits, or an apostrophe on either side mean it is part of a
    /// longer word ("humming", "um's"), so it is left alone.
    private static let hesitationWordExpression = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’])(u+m+|u+h+m*|e+r+m+|h+m+)(?![\p{L}\p{N}'’])([,.!?;:…]*)"#,
        options: [.caseInsensitive]
    )

    private static let bareHesitationExpression = try? NSRegularExpression(
        pattern: #"^(?:u+m+|u+h+m*|e+r+m+|h+m+)$"#, options: [.caseInsensitive]
    )

    /// Whether a bare, lowercased word ("umm") is a hesitation sound.
    static func isHesitationWord(_ word: String) -> Bool {
        guard let bareHesitationExpression else { return false }
        return bareHesitationExpression.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil
    }

    /// Remove hesitation sounds anywhere in English text, without a model, and
    /// repair what they leave behind: "Hello, um, how are you?" → "Hello, how
    /// are you?", "you? Um I hope" → "you? I hope", "hello world um." →
    /// "hello world.". An utterance that was nothing but hesitation becomes
    /// empty, so an accidental "uh" types nothing.
    static func removeHesitations(_ text: String, prose: Bool = true) -> (text: String, removed: Bool) {
        guard let expression = hesitationWordExpression else { return (text, false) }
        let ranges = expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
        guard !ranges.isEmpty else { return (text, false) }
        return (removeWordRuns(ranges, from: text, prose: prose, isEnglish: true), true)
    }

    // MARK: - Hesitations in other languages

    /// Sounds that are not a word in any language VocaMac's models write,
    /// so they can go even when the language is unknown: "uh", "uhm", "umm",
    /// "hmm", "ehm", "ähm". Plain "um" is excluded (a word in Portuguese and
    /// German), as are "ah", "eh", "em", "am", and "mm".
    private static let universalHesitationPattern =
        #"u+h+m*|u+m{2,}|h+m+|e+h{2,}|e+h+m+|a+h+m+|ä+h+m*|m{3,}|х+м+|м{3,}"#

    /// Hesitations that are only safe with evidence for the language.
    static func languageHesitations(for language: String?) -> [String] {
        switch language?.split(separator: "-").first.map(String.init) {
        case "de": return ["öh", "öhm"]
        case "fr": return ["euh", "heu"]
        // "hum" and "ãh" are not Portuguese words; "um" and "é" are, so
        // they stay.
        case "pt": return ["hum", "ãh", "hã"]
        default: return []
        }
    }

    /// Remove hesitation sounds from text that is not English: the universal
    /// sounds always, plus the language's own when it is known.
    static func removeOtherLanguageHesitations(
        _ text: String, language: String?, prose: Bool = true
    ) -> (text: String, removed: Bool) {
        let extras = languageHesitations(for: language).map(NSRegularExpression.escapedPattern(for:))
        let alternatives = ([universalHesitationPattern] + extras).joined(separator: "|")
        guard let expression = try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}'’])("# + alternatives + #")(?![\p{L}\p{N}'’])([,.!?;:…]*)"#,
            options: [.caseInsensitive]
        ) else { return (text, false) }
        let ranges = expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
        guard !ranges.isEmpty else { return (text, false) }
        return (removeWordRuns(ranges, from: text, prose: prose), true)
    }

    // MARK: - Stutters

    /// Collapse a sound repeated three or more times to one: "I I I think" →
    /// "I think", "wh wh wh where" → "wh where". Only single letters and
    /// fragments that are not words; "no no no" and "very very very" are
    /// said on purpose.
    static func collapseStutters(_ text: String, isKnownWord: (String) -> Bool) -> (text: String, removed: Int) {
        guard let expression = cutOffTokenExpression else { return (text, 0) }
        let ns = text as NSString
        let tokens = expression.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (range: $0.range, word: ns.substring(with: $0.range))
        }
        var removals: [NSRange] = []
        var index = 0
        while index < tokens.count {
            let key = tokens[index].word.lowercased()
            var end = index + 1
            while end < tokens.count, tokens[end].word.lowercased() == key { end += 1 }
            let count = end - index
            let isStutter = key.allSatisfy(\.isLetter)
                && (key.count == 1 || !isKnownWord(key))
            if count >= 3, isStutter {
                removals += tokens[(index + 1)..<end].map(\.range)
            }
            index = end
        }
        guard !removals.isEmpty else { return (text, 0) }
        return (removeWordRuns(removals, from: text, prose: false), removals.count)
    }

    // MARK: - Repeated phrases

    /// Remove a phrase said twice in a row, without a model, keeping the last
    /// copy: "you can see you can see the result" → "you can see the result",
    /// "voice to voice to text", "the the text". A small cleanup model often
    /// leaves these in, and Smart Cleanup may be off.
    ///
    /// Deliberately narrow, since nothing checks it afterwards:
    ///
    /// - A phrase of two to six words, or one of the small words that are
    ///   never doubled in a sentence ("the the", "to to"). "had had", "that
    ///   that", and "bye bye" are left for the model to judge; "what what
    ///   what" is not grammar, so three copies go.
    /// - Copies of plain words only, with nothing between them: "thank you,
    ///   thank you" is set off by a comma, so it was meant.
    /// - Never a phrase opening with a word people double on purpose ("no no
    ///   no", "come on come on"), one with a capital in the copy kept ("New
    ///   York New York"), or one with a number in it ("four two four two").
    /// - Never inside a run of copies refused as a whole: "come on come on
    ///   come on" is meant, so "on come on come" in it is not a repeat.
    /// - Prose only. In Code and Terminal a repeated word may be a command
    ///   argument ("cat the the and other files"), and losing one breaks the
    ///   command, so only a deletion the model points at goes there.
    /// - Parameter minimumLength: The shortest phrase that counts. One word
    ///   said twice is often meant ("muy muy", "sehr sehr"), and only the
    ///   English lists know which, so other languages pass 2: a phrase of two
    ///   or more words said twice in a row ("vamos a vamos a comer") is a slip
    ///   in any language.
    static func removeRepeatedPhrases(_ text: String, minimumLength: Int = 1) -> (text: String, removed: Int) {
        guard let expression = cutOffTokenExpression else { return (text, 0) }
        let ns = text as NSString
        let tokens = expression.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (range: $0.range, word: ns.substring(with: $0.range))
        }
        func isPlain(_ index: Int) -> Bool {
            let word = tokens[index].word
            return word.first?.isLetter == true && word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" }
        }
        // The copy kept may end the sentence: "… you can see you can see."
        let keys = tokens.map {
            String($0.word.lowercased().replacingOccurrences(of: "’", with: "'")
                .reversed().drop { ",.!?;:…".contains($0) }.reversed())
        }
        var removals: [NSRange] = []
        var index = 0
        // The end of the last run of copies refused as meant.
        var refusedUntil = 0
        while index < tokens.count {
            var matched = false
            let refusedBefore = refusedUntil
            let longest = min(CleanupSalvage.longestRepeatedPhrase, (tokens.count - index) / 2)
            for length in stride(from: longest, through: max(1, minimumLength), by: -1) {
                let unit = Array(keys[index..<(index + length)])
                guard (index..<(index + length)).allSatisfy(isPlain),
                      Array(keys[(index + length)..<(index + 2 * length)]) == unit else { continue }
                // Further copies go too; the last one stays.
                var last = index + length
                while last + 2 * length <= tokens.count,
                      (last..<(last + length)).allSatisfy(isPlain),
                      Array(keys[(last + length)..<(last + 2 * length)]) == unit {
                    last += length
                }
                let removedWords = Array(keys[index..<last])
                let kept = last..<(last + length)
                // English knows which repeats are meant; elsewhere only number
                // words are ("uno dos uno dos" is counting), and a unit that is
                // a shorter phrase said twice is matched at that length.
                let phraseLength = minimumLength > 1
                    ? otherLanguagePhraseLength(unit)
                    : CleanupSalvage.repeatedPhraseLength(removedWords, following: unit, preceding: [])
                let isMeant = phraseLength == nil
                    || !kept.allSatisfy({ !tokens[$0].word.contains(where: \.isUppercase) || keys[$0] == "i" || keys[$0].hasPrefix("i'") })
                if isMeant {
                    refusedUntil = max(refusedUntil, last + length)
                    continue
                }
                // The unit is a shorter phrase said twice: matched at that length below.
                guard phraseLength == length else { continue }
                guard length > 1 || neverDoubled.contains(unit[0])
                        || (CleanupSalvage.grammaticalDoubles.contains(unit[0]) && removedWords.count >= 2),
                      (index..<last).allSatisfy(isPlain) else { continue }
                removals.append(NSUnionRange(tokens[index].range, tokens[last - 1].range))
                // A copy dropped here is no part of a run refused at this word.
                refusedUntil = refusedBefore
                index = last
                matched = true
                break
            }
            if !matched { index = max(index + 1, refusedUntil) }
        }
        guard !removals.isEmpty else { return (text, 0) }
        return (removeWordRuns(removals, from: text), removals.count)
    }

    /// For a phrase said twice outside English: its length, or nil when it is
    /// counting or a shorter phrase said twice.
    private static func otherLanguagePhraseLength(_ unit: [String]) -> Int? {
        guard !unit.contains(where: otherLanguageNumberWords.contains) else { return nil }
        for period in 1..<unit.count where unit.count % period == 0 {
            let piece = Array(unit.prefix(period))
            if stride(from: period, to: unit.count, by: period).allSatisfy({ Array(unit[$0..<($0 + period)]) == piece }) {
                return period
            }
        }
        return unit.count
    }

    /// Number words in the languages VocaMac's rules know, so counting
    /// ("probando uno dos uno dos") keeps every copy.
    private static let otherLanguageNumberWords: Set<String> = [
        "cero", "uno", "una", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez",
        "zéro", "zero", "un", "une", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix",
        "null", "eins", "ein", "eine", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn",
        "um", "uma", "dois", "duas", "três", "quatro", "sete", "oito", "nove", "dez",
        "due", "tre", "quattro", "sei", "sette", "otto", "dieci",
        "ek", "do", "teen", "char", "paanch", "chhe", "saat", "aath", "nau", "das",
        "ноль", "один", "одна", "два", "две", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять",
    ]

    /// Small words a sentence never says twice in a row.
    private static let neverDoubled: Set<String> = [
        "the", "a", "an", "to", "of", "for", "and", "or", "with", "from", "at", "my", "your", "our", "their",
    ]

    // MARK: - Cut-off words

    /// Remove a word the speaker cut off and then said in full, without a
    /// model: "can you ple please install it", "we supp are supporting
    /// streaming", "what we can im improve". A small cleanup model often
    /// leaves these in, and Code and Terminal styles only take deletions the
    /// model makes.
    ///
    /// A fragment is a lowercase, letters-only word with a vowel that isn't a
    /// real word, and a real, longer word starting with it follows — right
    /// after it, or one word later when the fragment has three or more
    /// letters ("supp are supporting"). A fragment that leads to a removed
    /// fragment goes too ("supp supp are supporting"). A sentence end in
    /// between breaks the link. English only.
    ///
    /// Deliberately narrow, since nothing checks it afterwards: "diff
    /// different" and "them theme" stay because both halves are words;
    /// capitalized words may be names; vowel-less abbreviations ("pkg
    /// package", "js javascript") are usually meant; and a word the speaker
    /// also uses on its own elsewhere ("the addr field … addr address") is
    /// theirs, not a slip.
    ///
    /// Three slips go even though a piece of them is a real word or a letter,
    /// because the shape gives them away:
    ///
    /// - a lowercase letter between two words, starting the second one
    ///   ("please s see", "the n next"), unless the word before it names a
    ///   label or key ("option b", "command s save")
    /// - a chain of ever longer starts of the same word ("ex extract extracted")
    /// - two words said again with the second one finished ("less clutter less
    ///   cluttery")
    ///
    /// In Code and Terminal text these only go when the text reads as
    /// sentences (`readsAsProse`). A missed slip costs a word of polish; a
    /// removed command argument breaks the command, so any doubt keeps it.
    /// - Parameter fragmentsOnly: Only the rule that needs nothing but the
    ///   spell checker: a piece that is no word, followed by a word it starts
    ///   ("por fav favor"). The other rules lean on English word lists, so
    ///   other languages pass true.
    static func removeCutOffWords(
        _ text: String, prose: Bool = true, fragmentsOnly: Bool = false, isKnownWord: (String) -> Bool
    ) -> (text: String, removed: Int) {
        guard let wordExpression = cutOffTokenExpression else { return (text, 0) }
        let ns = text as NSString
        let tokens = wordExpression.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            let text = ns.substring(with: match.range)
            let trailing = String(text.reversed().prefix { ",.!?;:…—–-".contains($0) }.reversed())
            return (range: match.range, word: String(text.dropLast(trailing.count)), trailing: trailing)
        }
        let keys = tokens.map { $0.word.lowercased() }
        // A word used where nothing starting with it follows is intended.
        var standalone = Set<String>()
        for (index, key) in keys.enumerated()
        where !keys[(index + 1)..<min(index + 3, keys.count)].contains(where: { $0.hasPrefix(key) }) {
            standalone.insert(key)
        }
        let sentenceLike = prose || readsAsProse(text)
        /// A lowercase word of letters only, with nothing stuck to its end.
        func isPlainWord(_ index: Int) -> Bool {
            index < tokens.count && tokens[index].trailing.isEmpty && !tokens[index].word.isEmpty
                && tokens[index].word == keys[index] && keys[index].allSatisfy(\.isLetter)
        }
        // Back to front, so a fragment can see whether the one after it went.
        var removed = Set<Int>()
        for index in tokens.indices.reversed() {
            let token = tokens[index]
            let fragment = keys[index]
            // The words after this one that are staying, so a slip removed
            // later in the text doesn't hide the pattern it sat in.
            let ahead = Array(((index + 1)..<tokens.count).lazy.filter { !removed.contains($0) }.prefix(3))
            // "ex extract extracted": each word a longer start of the next.
            // Never from a one-letter word ("cp a an animal" names two
            // files), and in Code and Terminal only in sentences.
            if !fragmentsOnly, sentenceLike, fragment.count >= 2, ahead.count >= 2, isPlainWord(index), isPlainWord(ahead[0]),
               keys[ahead[1]].allSatisfy(\.isLetter), isKnownWord(keys[ahead[1]]),
               fragment.count < keys[ahead[0]].count, keys[ahead[0]].count < keys[ahead[1]].count,
               keys[ahead[0]].hasPrefix(fragment), keys[ahead[1]].hasPrefix(keys[ahead[0]]) {
                removed.formUnion([index, ahead[0]])
                continue
            }
            // "less clutter less cluttery": the same two words again, the
            // second one finished this time. The repeated word is the signal;
            // the finished one needn't be in the dictionary ("cluttery"), and
            // may be another form of it ("cluttered"). Two things are named
            // instead after a repeated article, preposition, or pronoun ("the
            // work the workers finished") or when the second is the plural
            // ("big change big changes").
            if !fragmentsOnly, sentenceLike, ahead.count == 3, isPlainWord(index), isPlainWord(ahead[0]),
               keys[ahead[1]] == fragment, tokens[ahead[1]].trailing.isEmpty,
               !CleanupSalvage.intentionalRepeats.contains(fragment), !restartFunctionWords.contains(fragment),
               keys[ahead[0]].count >= 3,
               keys[ahead[2]].count > keys[ahead[0]].count, keys[ahead[2]].hasPrefix(keys[ahead[0]]),
               keys[ahead[2]].allSatisfy(\.isLetter),
               !["s", "es"].contains(String(keys[ahead[2]].dropFirst(keys[ahead[0]].count))) {
                removed.formUnion([index, ahead[0]])
                continue
            }
            // "please s see": a letter between two words, starting the second.
            if !fragmentsOnly, sentenceLike, fragment.count == 1, fragment != "x", isPlainWord(index), index > 0,
               let next = ahead.first, tokens[next].word == keys[next], keys[next].count >= 3,
               keys[next].allSatisfy(\.isLetter), !standalone.contains(fragment),
               tokens[index - 1].trailing.isEmpty, !removed.contains(index - 1),
               keys[index - 1].allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }),
               !letterLabels.contains(keys[index - 1]),
               EditMerge.isCutOffStart(fragment, of: keys[next], allowsLetter: true, isKnownWord: isKnownWord) {
                removed.insert(index)
                continue
            }
            guard fragment.count >= (fragmentsOnly ? 3 : 2), token.word == fragment, fragment.allSatisfy(\.isLetter),
                  fragmentsOnly || fragment.contains(where: { "aeiouy".contains($0) }),
                  !standalone.contains(fragment),
                  !".!?…".contains(where: token.trailing.contains), !isKnownWord(fragment) else { continue }
            for distance in 1...2 where index + distance < tokens.count {
                let candidate = tokens[index + distance]
                let word = keys[index + distance]
                if word.hasPrefix(fragment),
                   removed.contains(index + distance)
                    || (word.count > fragment.count && word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" }
                        && isKnownWord(word)) {
                    removed.insert(index)
                    break
                }
                // Only a plain word may sit between a fragment and its word.
                guard distance == 1, fragment.count >= 3, candidate.trailing.isEmpty,
                      candidate.word.allSatisfy(\.isLetter) else { break }
            }
        }
        guard !removed.isEmpty else { return (text, 0) }
        return (removeWordRuns(removed.map { tokens[$0].range }, from: text, prose: prose), removed.count)
    }

    /// Words that repeat in ordinary sentences: "the work the workers".
    private static let restartFunctionWords: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "my", "your", "our", "their", "his", "her",
        "its", "some", "any", "every", "each", "no", "in", "on", "at", "to", "for", "of", "with",
        "from", "by", "and", "or", "but", "i", "you", "we", "they", "he", "she", "it",
    ]

    /// Words a letter after them is a name for, not the start of the next
    /// word: "option b build", "plan b backup", "command s save".
    static let letterLabels: Set<String> = [
        "option", "plan", "type", "grade", "class", "tier", "level", "version", "phase", "step", "part",
        "section", "item", "model", "series", "drive", "column", "row", "key", "keys", "letter", "letters",
        "press", "hit", "button", "point", "figure", "appendix", "exhibit", "size", "unit", "block",
        "gate", "platform", "floor", "room", "wing", "zone", "lot", "route", "track", "variable", "var",
        "flag", "dash", "minus", "hyphen", "command", "cmd", "control", "ctrl", "shift", "alt", "fn",
        "meta", "super", "plus", "vitamin", "called", "named",
    ]

    /// Whether Code or Terminal text reads as sentences rather than a command:
    /// several words, at least two of the small words sentences are made of,
    /// no command-line tool named anywhere, and no command syntax such as a
    /// path, flag, pipe, or `key=value`. Dictation to a coding assistant
    /// usually does; "git add the docs and s staging" does not. A sentence
    /// that only mentions a tool ("see why git failed") is judged a command
    /// too: the rules can't tell where its arguments are.
    static func readsAsProse(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 6 else { return false }
        let keys = Set(words.map { $0.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } })
        return keys.intersection(sentenceWords).count >= 2 && keys.isDisjoint(with: commandTools)
            && !hasCommandSyntax(words)
    }

    /// A path, flag, pipe, `key=value`, dotted name, or other piece of
    /// syntax that ordinary sentences don't contain.
    private static func hasCommandSyntax(_ words: [Substring]) -> Bool {
        words.contains { word in
            let body = word.drop { "\"'(“‘".contains($0) }
            let core = body.reversed().drop { ",.!?;:…\"')”’".contains($0) }.reversed()
            return body.first == "-" || core.contains(where: { "/\\=_{}[]<>|$`~@#*".contains($0) })
                || core.contains(".")
        }
    }

    private static let sentenceWords: Set<String> = [
        "the", "a", "an", "is", "are", "was", "be", "to", "of", "and", "that", "this", "it", "can",
        "you", "we", "i", "please", "what", "why", "how", "so", "if", "should", "would", "could",
        "have", "has", "do", "does", "not", "but", "because", "there", "where", "when", "will",
        "with", "for", "in", "on", "me", "my", "our", "it's", "let's",
    ]

    /// Tool names that mean the text is (or quotes) a command. Ones that are
    /// also ordinary English ("make", "open", "cat") aren't here.
    private static let commandTools: Set<String> = [
        "git", "gh", "npm", "npx", "pnpm", "yarn", "pip", "pip3", "pipx", "brew", "docker", "kubectl",
        "cargo", "rustup", "sudo", "ssh", "scp", "rsync", "curl", "wget", "chmod", "chown", "mkdir",
        "rmdir", "rm", "mv", "cp", "ls", "cd", "grep", "rg", "sed", "awk", "tar", "xcodebuild",
        "python", "python3", "node", "deno", "bun", "uv", "poetry", "conda", "apt", "systemctl",
    ]

    /// Whitespace-separated tokens. One joined to symbols ("--sup",
    /// "src/supp") isn't all letters, so it is never a fragment or its word.
    private static let cutOffTokenExpression = try? NSRegularExpression(pattern: #"\S+"#)

    /// Delete whole words and repair what they leave behind. Each range
    /// covers one or more words and the punctuation stuck to them; ranges
    /// separated only by spaces are removed together ("uh uh").
    ///
    /// Only the words, their punctuation, and one run of spaces beside them
    /// go — after them, or before them at the end of a line — so indentation,
    /// repeated spaces, and line breaks elsewhere are untouched. A sentence
    /// end the words carried moves to the word before ("hello, um." →
    /// "hello."), and a capitalized sentence opener hands its capital to the
    /// next word ("Um I hope" → "I hope").
    ///
    /// With `prose` off (Code and Terminal) nothing but the deletion happens:
    /// a command's case and punctuation are data, so "Um git push" becomes
    /// "git push", never "Git push".
    ///
    /// `isEnglish` also drops a comma that only set the removed word off
    /// (`OrphanedComma`). Its rules are English: German "was" is no verb, and
    /// the comma after it is required.
    static func removeWordRuns(
        _ ranges: [NSRange], from text: String, prose: Bool = true, isEnglish: Bool = false
    ) -> String {
        let result = NSMutableString(string: text)
        func character(_ index: Int) -> Character {
            Character(UnicodeScalar(result.character(at: index)) ?? " ")
        }
        // Merge neighbours so a run is removed and repaired once.
        var runs: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = runs.last {
                var gap = NSMaxRange(last)
                while gap < range.location, isHorizontalSpace(result.character(at: gap)) { gap += 1 }
                if gap >= range.location {
                    runs[runs.count - 1] = NSUnionRange(last, range)
                    continue
                }
            }
            runs.append(range)
        }

        // Back to front: a repair only touches text before its run, which no
        // earlier run overlaps, and text after it, which is already done.
        for run in runs.reversed() {
            let words = result.substring(with: run)
            let trailing = String(words.reversed().prefix { ",.!?;:…".contains($0) }.reversed())

            var previous = run.location - 1
            while previous >= 0, isHorizontalSpace(result.character(at: previous)) { previous -= 1 }
            let atSentenceStart = previous < 0 || ".!?…\n\r".contains(character(previous))

            var end = NSMaxRange(run)
            while end < result.length, isHorizontalSpace(result.character(at: end)) { end += 1 }
            let start = end == NSMaxRange(run) ? previous + 1 : run.location
            result.deleteCharacters(in: NSRange(location: start, length: end - start))

            guard prose else { continue }
            if atSentenceStart {
                if words.first?.isUppercase == true {
                    var next = start
                    while next < result.length, isHorizontalSpace(result.character(at: next)) { next += 1 }
                    if next < result.length {
                        let range = NSRange(location: next, length: 1)
                        let letter = result.substring(with: range)
                        if letter != letter.uppercased() {
                            result.replaceCharacters(in: range, with: letter.uppercased())
                        }
                    }
                }
            } else if let terminal = trailing.last(where: { ".!?…".contains($0) }), previous >= 0 {
                var last = previous
                while last >= 0, ",;:".contains(character(last)) {
                    result.deleteCharacters(in: NSRange(location: last, length: 1))
                    last -= 1
                }
                if last >= 0, !".!?…".contains(character(last)) {
                    result.insert(String(terminal), at: last + 1)
                }
            } else if isEnglish, previous > 0, character(previous) == ",",
                      commaBelongedToRemovedWord(at: previous, in: result) {
                // "to,uh, water" leaves no space beside the comma.
                let next = previous + 1
                let spaced = next < result.length && isHorizontalSpace(result.character(at: next))
                result.replaceCharacters(in: NSRange(location: previous, length: 1), with: spaced ? "" : " ")
            }
        }
        return result as String
    }

    /// Whether the comma at `index` only set off a word just removed: "for
    /// this, uh, cupboard" is "for this cupboard", not "for this, cupboard".
    private static func commaBelongedToRemovedWord(at index: Int, in text: NSMutableString) -> Bool {
        func isWordUnit(_ unit: unichar) -> Bool {
            guard let scalar = UnicodeScalar(unit) else { return true }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "’"
        }
        func word(from start: Int) -> (text: String, end: Int) {
            var end = start
            while end < text.length, isWordUnit(text.character(at: end)) { end += 1 }
            return (text.substring(with: NSRange(location: start, length: end - start)).lowercased(), end)
        }
        func skipSpaces(from start: Int) -> Int {
            var next = start
            while next < text.length, isHorizontalSpace(text.character(at: next)) { next += 1 }
            return next
        }
        var wordStart = index
        while wordStart > 0, isWordUnit(text.character(at: wordStart - 1)) { wordStart -= 1 }
        let next = word(from: skipSpaces(from: index + 1))
        let following = word(from: skipSpaces(from: next.end))
        let third = word(from: skipSpaces(from: following.end))
        return OrphanedComma.isOrphaned(
            before: word(from: wordStart).text, next: next.text, following: following.text,
            rest: [third.text, word(from: skipSpaces(from: third.end)).text]
        )
    }

    private static func isHorizontalSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09
    }

    // MARK: - Structural commands

    /// Words that turn a following "new line" / "new paragraph" into a noun
    /// phrase rather than a command.
    ///
    /// A determiner in front is the clearest evidence prose offers: nobody
    /// dictating a break says "the new line". Same shape of guard the symbol
    /// transformer uses — decide from the immediate neighbours, never from
    /// evidence elsewhere in the utterance.
    private static let structuralDeterminers: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "each", "every",
        "another", "my", "your", "our", "their", "its", "his", "her",
        "some", "any", "per", "no", "same", "whole", "entire", "single",
        "blank", "empty"
    ]

    // Ordinals ("one", "first", "second") are deliberately absent: "line one
    // new line line two" is numbering, not "one new line".

    /// Words that, immediately after the phrase, make it the sentence's
    /// subject rather than a break in one.
    ///
    /// Deliberately small: only words that essentially cannot open the content
    /// dictated *after* a line break. "in", "at" and "for" are excluded on
    /// purpose — "new line in the config" is a real command with real content.
    private static let structuralContinuations: Set<String> = [
        "of", "between", "across", "through", "versus", "vs",
        "is", "was", "are", "were", "has", "have", "had",
        "reads", "read", "looks", "seems", "means", "works", "counts"
    ]

    /// "new line" → a line break, "new paragraph" → a blank line.
    ///
    /// Both phrases are ordinary English as well as commands, so every match
    /// is checked against its immediate neighbours before it fires.
    static func applyNewlineCommands(_ text: String) -> String {
        var result = text
        // Longest phrase first so "new paragraph" is not eaten by "new line".
        let replacements: [(pattern: String, replacement: String)] = [
            (#"(?i)\s*\bnew paragraph\b[,.]?\s*"#, "\n\n"),
            (#"(?i)\s*\bnext paragraph\b[,.]?\s*"#, "\n\n"),
            (#"(?i)\s*\bnew line\b[,.]?\s*"#, "\n"),
            (#"(?i)\s*\bnewline\b[,.]?\s*"#, "\n"),
            (#"(?i)\s*\bnext line\b[,.]?\s*"#, "\n")
        ]
        for (pattern, replacement) in replacements {
            result = regexReplace(result, pattern: pattern) { match, source in
                isStructuralCommand(match, in: source) ? replacement : nil
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: " "))
    }

    /// Whether a "new line" / "new paragraph" match is a command.
    ///
    /// Rejects a match introduced by a determiner ("draw a new line") or
    /// followed by a word that makes the phrase the subject ("new line of
    /// thinking"). Anything else fires, so a bare "new line" between two
    /// clauses still works.
    private static func isStructuralCommand(_ match: NSTextCheckingResult, in source: NSString) -> Bool {
        if let previous = wordBefore(match.range, in: source),
           structuralDeterminers.contains(previous) {
            return false
        }
        if let following = wordAfter(match.range, in: source),
           structuralContinuations.contains(following) {
            return false
        }
        return true
    }

    /// Keywords that open a spoken list item, longest first so "bullet point"
    /// is not matched as a bare "bullet".
    private static let listMarkerKeywords = ["bullet point", "new bullet", "list item", "bullet"]

    /// A line starting with a list keyword becomes a `- ` list item.
    ///
    /// Gated on structure, not on the keyword alone. "bullet proof vest" and
    /// "list item pricing was wrong" are ordinary sentences, and a single
    /// keyword at the start of a single-line utterance is not evidence that
    /// the user is dictating a list. Two or more marked lines, on the other
    /// hand, cannot be a coincidence — and dictating a list is exactly how
    /// they arise, via "bullet buy milk new line bullet buy eggs".
    static func applyListMarkers(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let candidates = lines.filter { listMarkerKeyword(for: $0) != nil }
        guard candidates.count > 1 else { return text }

        let marked = lines.map { line -> String in
            guard let keyword = listMarkerKeyword(for: line) else { return line }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return "- " + String(trimmed.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces)
        }
        return marked.joined(separator: "\n")
    }

    /// The list keyword this line opens with, if it opens with one and has a
    /// body after it.
    private static func listMarkerKeyword(for line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        for keyword in listMarkerKeywords where lowered.hasPrefix(keyword + " ") {
            let body = String(trimmed.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces)
            return body.isEmpty ? nil : keyword
        }
        return nil
    }

    // MARK: - Emphasis

    /// Words that make an opening "bold" / "italic" / "strikethrough" part of
    /// the sentence rather than a command.
    ///
    /// Two groups, both keyed off the word immediately after the command:
    ///
    /// - a copula or conjunction means the command word is the subject —
    ///   "strikethrough is a formatting option";
    /// - a noun these adjectives habitually modify means it is a modifier —
    ///   "bold move by the team", "italic text is hard to read".
    ///
    /// A denylist is the honest tool here: the distinction is "adjective or
    /// imperative", which grammar alone cannot settle. Same trade-off, and the
    /// same failure mode, as `SpokenSymbolTransformer.gluedSplitDenylist` —
    /// when it is unsure it leaves the words spoken, which is recoverable.
    private static let emphasisBlockers: Set<String> = [
        // Command word as subject.
        "is", "was", "are", "were", "means", "looks", "seems", "works",
        "and", "or", "but", "so", "because", "which", "that",
        // Command word as adjective.
        "move", "moves", "claim", "claims", "statement", "statements",
        "choice", "choices", "decision", "decisions", "strategy", "prediction",
        "predictions", "stance", "guess", "bet", "step", "play", "call",
        "text", "font", "fonts", "type", "typeface", "style", "styles",
        "formatting", "markup", "letters", "letter", "words", "word",
        "colours", "colors", "flavour", "flavor", "print", "face"
    ]

    /// Wrap the words after "bold" / "italic" / "strikethrough" in the
    /// dialect's markers.
    ///
    /// The span runs to an explicit "end bold" or the end of the line,
    /// whichever comes first. No state is carried between utterances.
    static func applyEmphasis(_ text: String, dialect: EmphasisDialect) -> String {
        guard dialect != .none else { return text }

        let markers: [(command: String, marker: String)]
        switch dialect {
        case .markdown:
            markers = [("bold", "**"), ("italic", "*"), ("italics", "*"), ("strikethrough", "~~")]
        case .slackMrkdwn:
            markers = [("bold", "*"), ("italic", "_"), ("italics", "_"), ("strikethrough", "~")]
        case .none:
            return text
        }

        var result = text
        for (command, marker) in markers {
            // Explicit span: "start bold … end bold". Safe anywhere in a line
            // because the closing command proves the user meant markup, so it
            // needs no denylist.
            let explicitStart = #"(?i)\bstart (?:a |an )?\#(command)\b[,:]?\s+(.+?)\s*\bend \#(command)\b[,.]?"#
            result = regexReplace(result, pattern: explicitStart, with: "\(marker)$1\(marker)")

            let bounded = #"(?i)\b\#(command)\b[,:]?\s+(.+?)\s*\bend \#(command)\b[,.]?"#
            result = regexReplace(result, pattern: bounded, with: "\(marker)$1\(marker)")

            // Implicit span to end of line, and only when the command opens
            // the line — without that anchor "that was a bold move" would
            // become "that was a **move**". The anchor alone is not enough,
            // though: an opening "bold move by the team" is still prose, so
            // the word after the command has to clear the denylist too.
            let toEnd = #"(?i)^\s*\#(command)\b[,:]?\s+(\S.*?)([.!?]?)\s*$"#
            result = regexReplace(result, pattern: toEnd, multiline: true) { match, source in
                guard let following = firstWord(of: match.range(at: 1), in: source),
                      !emphasisBlockers.contains(following) else { return nil }
                return "\(marker)$1\(marker)$2"
            }
        }
        return result
    }

    // MARK: - Neighbour lookup

    /// The bare word immediately before `range`, lowercased and stripped of
    /// punctuation, or `nil` when `range` starts the text.
    private static func wordBefore(_ range: NSRange, in source: NSString) -> String? {
        let prefix = source.substring(to: range.location)
        return prefix.split(whereSeparator: { $0.isWhitespace }).last.map { normalizedWord(String($0)) }
    }

    /// The bare word immediately after `range`, lowercased and stripped of
    /// punctuation, or `nil` when `range` ends the text.
    private static func wordAfter(_ range: NSRange, in source: NSString) -> String? {
        let end = range.location + range.length
        guard end < source.length else { return nil }
        let suffix = source.substring(from: end)
        return suffix.split(whereSeparator: { $0.isWhitespace }).first.map { normalizedWord(String($0)) }
    }

    /// The first bare word inside `range`.
    private static func firstWord(of range: NSRange, in source: NSString) -> String? {
        guard range.location != NSNotFound else { return nil }
        return source.substring(with: range)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map { normalizedWord(String($0)) }
    }

    private static func normalizedWord(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    // MARK: - Regex helper

    private static func regexReplace(
        _ text: String,
        pattern: String,
        with template: String,
        multiline: Bool = false
    ) -> String {
        regexReplace(text, pattern: pattern, multiline: multiline) { _, _ in template }
    }

    /// Replace only the matches `template` accepts.
    ///
    /// The closure receives each match and the string it was found in, and
    /// returns a template or `nil` to leave that match alone — which is how a
    /// command phrase is checked against its neighbours before it fires.
    /// Matches are applied last-first so earlier ranges stay valid.
    private static func regexReplace(
        _ text: String,
        pattern: String,
        multiline: Bool = false,
        template: (NSTextCheckingResult, NSString) -> String?
    ) -> String {
        var options: NSRegularExpression.Options = []
        if multiline { options.insert(.anchorsMatchLines) }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            VocaLogger.warning(.general, "Writing style regex failed to compile: \(pattern)")
            return text
        }
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }

        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            guard let template = template(match, source) else { continue }
            let replacement = regex.replacementString(for: match, in: text, offset: 0, template: template)
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }
}
