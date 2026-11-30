// PauseEvidence.swift
// VocaMac
//
// Whether the speaker paused where the engine wrote a full stop.

import Foundation

/// The engine's word timings, read at a full stop.
///
/// `FalseStopRepair` joins sentences the engine split at a thinking pause.
/// A stop with no pause behind it was not written at a pause: the engine put
/// it there from the words, and is usually right. So a stop the timings show
/// was spoken straight through is never joined by a word rule, and never
/// sent to the model as a possible pause stop. A pause alone proves nothing
/// (real sentences end in one too), so it never causes a join.
///
/// Calibrated on one user's Parakeet History: words inside a sentence are
/// 0 s apart at the median and 0.16 s at the 75th percentile, in 80 ms
/// steps; a full stop the engine wrote had a gap of 0.08 s or less one time
/// in ten. A gap of at most `noPauseSeconds` is read as no pause.
struct PauseEvidence: Sendable {
    /// The timed words in order, across segments.
    let timed: [TimedWord]

    /// The longest gap still read as speaking straight through.
    static let noPauseSeconds = 0.1

    /// Nil when the engine gave no word timings.
    init?(segments: [TimedSegment]) {
        let words = segments.flatMap(\.words).filter { !$0.word.trimmingCharacters(in: .whitespaces).isEmpty }
        guard words.count >= 2 else { return nil }
        timed = words
    }

    init(timed: [TimedWord]) {
        self.timed = timed
    }

    /// For each word of `text` the timings line up with, the gap after it in
    /// seconds, keyed by where the word ends in `text`. A word the timings
    /// can't be placed against has no entry: no evidence either way.
    func gaps(in text: String) -> [String.Index: Double] {
        let words = PauseParagraphs.words(in: text)
        guard !words.isEmpty else { return [:] }
        var result: [String.Index: Double] = [:]
        for (timedIndex, wordIndex) in PauseParagraphs.alignedBoundaries(timed: timed, textWords: words) {
            result[words[wordIndex].range.upperBound] = timed[timedIndex + 1].start - timed[timedIndex].end
        }
        return result
    }

    /// Whether the speaker went straight on after the word ending at `end`:
    /// true when the timings show no pause there, false when they show one
    /// or say nothing.
    static func spokeThrough(_ gaps: [String.Index: Double], wordEndingAt end: String.Index) -> Bool {
        guard let gap = gaps[end] else { return false }
        return gap <= noPauseSeconds
    }
}
