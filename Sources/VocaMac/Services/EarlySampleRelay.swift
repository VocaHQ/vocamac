// EarlySampleRelay.swift
// VocaMac
//
// Holds what a microphone opened early hears until the dictation that takes
// it over can use it.

import Foundation
import os

/// Buffers the samples of a microphone opened before its dictation could
/// start (the speech model is loading, or the previous dictation is still
/// being delivered), then hands them, and everything after them, to that
/// dictation's live session in order.
///
/// Without it such a dictation had no live session: it was decoded whole
/// after the key came up. In four days of real use that was 4 dictations in
/// 10, and the wait grew with their length (71.6 s of speech: 4.7 s).
final class EarlySampleRelay: Sendable {
    typealias Sink = @Sendable ([Float], Int) -> Void

    /// Most audio held for a replay. A live session refuses a longer backlog
    /// (`IncrementalAudioTranscriber.maxBacklogSeconds`), so holding more
    /// would only cost memory while a first model load takes minutes.
    static let maxHeldSamples = Int(IncrementalAudioTranscriber.maxBacklogSeconds) * 16_000

    private enum Phase: Sendable {
        case holding([Float])
        case connected(Sink)
        /// Too much audio, or a gap in it: there is nothing whole to replay.
        case closed
    }

    private let phase = OSAllocatedUnfairLock(initialState: Phase.holding([]))

    /// Called on the audio tap's thread.
    func receive(_ samples: [Float], at offset: Int) {
        phase.withLock { phase in
            switch phase {
            case .holding(var held):
                guard offset == held.count, held.count + samples.count <= Self.maxHeldSamples else {
                    phase = .closed
                    return
                }
                // Out of the enum first, so appending never copies the lot.
                phase = .closed
                held.append(contentsOf: samples)
                phase = .holding(held)
            case .connected(let sink):
                sink(samples, offset)
            case .closed:
                break
            }
        }
    }

    /// Whether everything heard so far is held, so a session can start on it.
    var canReplay: Bool {
        phase.withLock { if case .holding = $0 { return true } else { return false } }
    }

    /// Hand `sink` what was held as one chunk, then each new buffer as it
    /// comes. The replay happens under the lock, so a buffer arriving
    /// meanwhile waits its turn instead of overtaking it. Nil lets go of the
    /// audio. A relay that can't replay gives the sink nothing.
    func connect(_ sink: Sink?) {
        phase.withLock { phase in
            guard case .holding(let held) = phase, let sink else {
                phase = .closed
                return
            }
            phase = .connected(sink)
            if !held.isEmpty { sink(held, 0) }
        }
    }
}
