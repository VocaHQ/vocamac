// SpokenNumberFigures.swift
// VocaMac
//
// The other half of `SpokenNumbers`: figures the speech engine wrote itself.
// Some engines write "20 percent" and "2 ideas", some "twenty percent" and
// "two ideas", and one engine does both in one sentence. These passes make
// the result follow the user's setting either way. English only: callers
// check the language, since "5 euros" is also French.

import Foundation

extension SpokenNumbers {
    // MARK: - Asked for while speaking

    /// "three in words" and "one in digits": the speaker chooses how one
    /// number is written, whatever the setting. The choice goes through
    /// `protect`, so no later pass rewrites it, and the instruction goes.
    static func applyingSpokenChoices(in text: String, protect: (String) -> String) -> String {
        guard let choicePattern, text.contains("in ") else { return text }
        let ns = text as NSString
        var result = ""
        var copied = 0
        for match in choicePattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let number = ns.substring(with: match.range(at: 1))
            let asWords = ns.substring(with: match.range(at: 2)).lowercased() == "words"
            let written: String
            if number.first?.isNumber == true {
                // "23", "3.5", "2 million".
                let parts = number.split(separator: " ", maxSplits: 1).map(String.init)
                guard let words = asWords ? spelledOut(figure: parts[0]) : parts[0] else { continue }
                written = ([words] + parts.dropFirst()).joined(separator: " ")
            } else {
                // "a hundred in digits" is 100.
                let counted = number.lowercased().hasPrefix("a ") ? "one " + number.dropFirst(2) : number
                written = asWords ? number : digits(in: counted)
                // "six seven in digits" isn't one number: leave what was said.
                guard asWords || written.contains(where: \.isNumber) else { continue }
            }
            result += ns.substring(with: NSRange(location: copied, length: match.range.location - copied))
            result += protect(written)
            copied = match.range.upperBound
        }
        return copied == 0 ? text : result + ns.substring(from: copied)
    }

    /// A number, then "in words" or "in digits" where the phrase ends. "ten in
    /// words of one syllable" is a sentence.
    private static let choicePattern: NSRegularExpression? = {
        let openers = (Array(units.keys) + Array(teens.keys) + Array(tens.keys)).sorted().joined(separator: "|")
        let scales = "thousand|million|billion|trillion|lakh|crore"
        return try? NSRegularExpression(
            pattern: #"(?i)(?<![\p{L}\p{N}.,-])((?:\#(openers)|(?<!quarter of )(?<!third of )(?:half )?a (?:hundred|\#(scales)))(?:[ -](?:and |point )?(?:\#(openers)|hundred|\#(scales)))*"#
                + #"|(?:\d{1,3}(?:,\d{2,3})+|\d+)(?:\.\d+)?(?: (?:\#(scales)))?)"#
                + #",? in (words|digits)\b(?! (?:of|with|that|like|and|form|format)\b)"#
        )
    }()

    // MARK: - Names

    /// "3 JS" and "3.js" back to "Three JS" and "Three.js": the speaker said
    /// a name and the engine heard a count. "3 JS files" is a count.
    static func names(forFiguresIn text: String) -> String {
        guard let threeJSPattern, text.contains("3") else { return text }
        let ns = text as NSString
        var result = text
        for match in threeJSPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let following = String(ns.substring(from: match.range.upperBound).dropFirst().prefix { $0.isLetter })
            let separator = ns.substring(with: match.range(at: 1))
            if separator == " ", countsFiles(following.lowercased()) { continue }
            // Written as one word there is only the name: "Three.js".
            let name = separator == " " ? "Three " + ns.substring(with: match.range(at: 2)) : "Three.js"
            if let range = Range(match.range, in: result) { result.replaceSubrange(range, with: name) }
        }
        return result
    }

    private static let threeJSPattern = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}.,:/$_-])3([ .]?)(js)(?![\p{L}\p{N}_])"#
    )

    // MARK: - Symbols

    /// "20 percent" → "20%", "5 dollars and 50 cents" → "$5.50", "5 to 10
    /// dollars" → "$5 to $10": what `digits(in:symbols:)` does for number
    /// words, for figures.
    static func symbols(forFiguresIn text: String) -> String {
        guard text.contains(where: \.isNumber) else { return text }
        var result = text
        for (pattern, template) in figureSymbols {
            guard let pattern else { continue }
            result = pattern.stringByReplacingMatches(
                in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: template
            )
        }
        return result
    }

    /// "2 point 5" → "2.5", where the engine wrote only the figures.
    static func decimals(forFiguresIn text: String) -> String {
        guard let decimalPattern, text.contains(" point ") else { return text }
        return decimalPattern.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "$1.$2"
        )
    }

    private static let decimalPattern = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}.,])(\d+) point (\d+)\b"#
    )

    private static let figureSymbols: [(NSRegularExpression?, String)] = {
        let free = #"(?<![\p{L}\p{N}.,$€£¥₹])"#
        let unsigned = #"(?<![\p{L}\p{N}.,$€£¥₹-])"#
        let number = #"(\d[\d,]*(?:\.\d+)?)"#
        let scale = #"((?: (?:thousand|million|billion|trillion|lakhs?|crores?))?)"#
        var rules: [(String, String)] = [
            (free + number + " (to|or) " + number + #" per ?cent\b"#, "$1% $2 $3%"),
            (free + number + #" per ?cent\b"#, "$1%"),
            (unsigned + #"(\d[\d,]*) pounds(?: and)? (\d\d) pence\b"#, "£$1.$2"),
            (unsigned + number + scale + #" pounds sterling\b"#, "£$1$2"),
        ]
        for (symbol, name) in [("\\$", "dollars?"), ("€", "euros?"), ("₹", "rupees?"), ("¥", "yen")] {
            rules.append((unsigned + number + " (to|or) " + number + " " + name + #"\b"#, "\(symbol)$1 $2 \(symbol)$3"))
            rules.append((unsigned + number + scale + " " + name + #"\b"#, "\(symbol)$1$2"))
            // The engine wrote both: "$5 dollars".
            rules.append(("(" + symbol + number + scale + ") " + name + #"\b"#, "$1"))
        }
        rules.append((#"([$€]\d[\d,]*)(?: and)? (\d\d) cents\b"#, "$1.$2"))
        rules.append((#"([$€]\d[\d,]*)(?: and)? ([1-9]) cents\b"#, "$1.0$2"))
        return rules.map { (try? NSRegularExpression(pattern: "(?i)" + $0.0), $0.1) }
    }()

    // MARK: - Figures as words

    /// Words for figures an engine wrote. With a `limit` of 9 this is
    /// newspaper style (`NumberWriting.automatic` in prose): Parakeet Unified
    /// writes "2 ideas" where Whisper writes "two ideas", and the setting asks
    /// for the second. With 99 it is `NumberWriting.spelledOut`, where "20
    /// minutes" becomes "twenty minutes" too.
    ///
    /// Deliberately narrow, since a wrong word is worse than a kept figure:
    /// only a lone figure in running text. Never part of a decimal, time,
    /// date, range, code or amount ("2.5", "3:30", "1/2", "$5", "v2", "50%"),
    /// a list number ("1. Buy milk"), or after a numbering word, capitalised
    /// word, month or weekday ("version 2", "Python 3", "May 5"), wherever it
    /// stands in the sentence.
    static func words(forFiguresIn text: String, upTo limit: Int = 9) -> String {
        guard let figurePattern, text.contains(where: \.isNumber) else { return text }
        // Newspaper style is for prose: a dictation that is only a number is one.
        if limit < 10, isOnlyPunctuation(text.filter { !$0.isNumber }) { return text }
        let ns = text as NSString
        let units = limit > 9 ? figureUnits : quantifyingUnits
        let kept = seriesInFigures(in: ns, limit: limit + 1)
        var result = text
        // Back to front, so earlier ranges stay valid.
        for match in figurePattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard let value = Int(ns.substring(with: match.range)), value <= limit,
                  let spelled = spelledOut(value),
                  !kept.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
            let before = ns.substring(to: match.range.location)
            let after = ns.substring(from: match.range.upperBound)
            let previous = lastWord(in: before), next = firstWord(in: after)
            // A name or a date: "Python 3", "Windows 8", "May 5", also at
            // the start of a sentence, where a capital proves nothing either
            // way and a kept figure is the safe side.
            if let previous, previous.joinedBySpace,
               previous.isCapitalised || calendarWords.contains(previous.word.lowercased()) { continue }
            if let next, next.joinedBySpace, units.contains(next.word.lowercased()) { continue }
            if let previous, previous.joinedBySpace, numberingWords.contains(previous.word.lowercased()) { continue }
            // "2 ideas" at the start of a sentence becomes "Two ideas", but
            // "1. Buy milk" and "2) Call Sam" are list numbers.
            let atSentenceStart = previous.map { $0.word.isEmpty && $0.startsSentence } ?? true
            if atSentenceStart, after.first == "." || after.first == ")" { continue }
            let replacement = atSentenceStart ? spelled.prefix(1).uppercased() + spelled.dropFirst() : spelled
            if let range = Range(match.range, in: result) { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }

    /// Units that read badly after a word, so their figure stays even when
    /// numbers are spelled out: "5 pm", "8 GB".
    private static let figureUnits: Set<String> = [
        "am", "pm", "a", "p", "kg", "mg", "km", "cm", "mm", "ml", "lb", "lbs", "oz", "kb", "mb", "gb", "tb",
        "hz", "khz", "mhz", "ghz", "kbps", "mbps", "gbps", "fps", "px", "mph", "kmph", "mah",
    ]

    /// A figure from 1 to 99 not touching letters, other digits, or the marks
    /// that make a figure part of something else (a decimal point, a time's
    /// colon, a slash, a currency or percent sign, a hyphenated code).
    private static let figurePattern = try? NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}.,:/$€£¥₹#+\-–_@'’°%])[1-9][0-9]?(?![\p{L}\p{N}%°$€£¥:/_@'’+\-–]|[.,]\p{N})"#
    )

    /// Months and weekdays, which a figure after them dates ("may 5").
    private static let calendarWords: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep",
        "sept", "oct", "nov", "dec", "monday", "tuesday", "wednesday", "thursday", "friday",
        "saturday", "sunday",
    ]

    /// "two", "twenty-three".
    private static func spelledOut(_ value: Int) -> String? {
        spellOut.string(from: NSNumber(value: value))
    }

    /// Words for "1,200" or "3.50". Decimals are read digit by digit, so a
    /// final zero is kept. Nil past what the formatter writes exactly.
    private static func spelledOut(figure: String) -> String? {
        let parts = figure.replacingOccurrences(of: ",", with: "").split(separator: ".").map(String.init)
        guard let first = parts.first, let value = Int(first), value < 1_000_000_000_000_000, let whole = spelledOut(value) else {
            return nil
        }
        guard parts.count > 1 else { return whole }
        let decimals = parts[1].compactMap { $0.wholeNumberValue.flatMap { spelledOut($0) } }
        return whole + " point " + decimals.joined(separator: " ")
    }

    private static var spellOut: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        return formatter
    }

    private struct Neighbour {
        let word: String
        /// Only a single space separates it from the figure.
        let joinedBySpace: Bool
        var isCapitalised: Bool { word.first?.isUppercase == true }
        /// Nothing but sentence punctuation, or the start of the text, before
        /// it. With no word (`word` empty), whether the figure starts one.
        let startsSentence: Bool
    }

    /// The word right before the figure, with what sits between them.
    private static func lastWord(in before: String) -> Neighbour? {
        let trimmed = before.reversed().drop { $0 == " " }
        let gap = before.count - trimmed.count
        let word = String(trimmed.prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
        let rest = trimmed.dropFirst(word.count).drop { $0 == " " }
        // No word right before: a sentence break, or the start of the text.
        guard !word.isEmpty, gap == 1 else {
            let start = trimmed.first.map { ".!?\n".contains($0) } ?? true
            return Neighbour(word: "", joinedBySpace: false, startsSentence: start)
        }
        let startsSentence = rest.first.map { ".!?\n".contains($0) } ?? true
        return Neighbour(word: word, joinedBySpace: true, startsSentence: startsSentence)
    }

    /// The word right after the figure.
    private static func firstWord(in after: String) -> Neighbour? {
        guard after.first == " " else { return nil }
        let word = String(after.dropFirst().prefix { $0.isLetter || $0 == "'" || $0 == "’" })
        guard !word.isEmpty else { return nil }
        return Neighbour(word: word, joinedBySpace: true, startsSentence: false)
    }

    /// Figures listed or paired with one another: "5 and 12", "3, 10, or 20".
    private static let seriesPattern = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}.,])\w+(?:(?:, (?:and |or )?| and | or | to )(?:\d+|\#(largeWords))(?![\p{L}\p{N}]))+"#
    )

    private static let largeWords = (Array(teens.keys) + Array(tens.keys)).sorted().joined(separator: "|")

    /// Series that hold a number of `limit` or more, or follow a numbering
    /// word ("question 1, 2 and 3"): their small numbers stay figures too, so
    /// one series is written one way.
    private static func seriesInFigures(in text: NSString, limit: Int) -> [NSRange] {
        guard let seriesPattern else { return [] }
        return seriesPattern.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .map(\.range)
            .filter { range in
                if let before = lastWord(in: text.substring(to: range.location)), before.joinedBySpace,
                   numberingWords.contains(before.word.lowercased()) { return true }
                let parts = text.substring(with: range).lowercased()
                    .split { !($0.isLetter || $0.isNumber) }.map(String.init)
                // "Room 5 and 12" starts with a word; it isn't in the series.
                return parts.contains { part in
                    (Int(part) ?? teens[part] ?? tens[part] ?? 0) >= limit
                }
            }
    }
}
