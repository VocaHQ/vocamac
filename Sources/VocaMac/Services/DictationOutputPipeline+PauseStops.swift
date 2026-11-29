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
            let joined = previous.text + slice.separatorBefore + slice.text
            let seamIsUnsettled = !slice.separatorBefore.contains(where: \.isNewline)
                && FalseStopRepair.hasUnsettledStop(joined)
                && !FalseStopRepair.hasUnsettledStop(previous.text)
                && !FalseStopRepair.hasUnsettledStop(slice.text)
            if seamIsUnsettled {
                merged[merged.count - 1] = TextSlice(text: joined, separatorBefore: previous.separatorBefore)
            } else {
                merged.append(slice)
            }
        }
        return merged
    }
}
