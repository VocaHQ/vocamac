// DictationOutputPipeline+PauseStops.swift
// VocaMac
//
// Keeps a possible pause stop inside one model request.

import Foundation

extension DictationOutputPipeline {

    /// `slices` with neighbours merged where they meet at a stop the rules
    /// left for the model ("…call her." + "But the line was busy.").
    ///
    /// With "Process while speaking" the text reaches the model piece by
    /// piece. The whole text had a possible pause stop, so the model was
    /// loaded, but each piece on its own had none and was judged clean, and
    /// nothing was done. Sent together, the model sees the stop it was
    /// loaded for.
    nonisolated static func mergingUnsettledSeams(_ slices: [TextSlice], enabled: Bool) -> [TextSlice] {
        guard enabled, slices.count > 1 else { return slices }
        var merged: [TextSlice] = [slices[0]]
        for slice in slices.dropFirst() {
            let previous = merged[merged.count - 1]
            // Only the sentences that meet at the seam: other stops inside
            // either slice, or a seam merged before, don't decide this one.
            let seam = lastSentence(of: previous.text) + slice.separatorBefore + firstSentence(of: slice.text)
            if !slice.separatorBefore.contains(where: \.isNewline), FalseStopRepair.hasUnsettledStop(seam) {
                merged[merged.count - 1] = TextSlice(
                    text: previous.text + slice.separatorBefore + slice.text, separatorBefore: previous.separatorBefore
                )
            } else {
                merged.append(slice)
            }
        }
        return merged
    }

    /// Sentence ends inside a text: a mark followed by whitespace.
    private static let sentenceBreak = try? NSRegularExpression(pattern: #"[.!?]["'”’)\]]*\s+"#)

    nonisolated private static func lastSentence(of text: String) -> String {
        let ns = text as NSString
        guard let last = sentenceBreak?.matches(in: text, range: NSRange(location: 0, length: ns.length)).last else {
            return text
        }
        return ns.substring(from: NSMaxRange(last.range))
    }

    nonisolated private static func firstSentence(of text: String) -> String {
        let ns = text as NSString
        guard let first = sentenceBreak?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return text
        }
        return ns.substring(to: first.range.location + 1)
    }
}
