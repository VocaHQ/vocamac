// SoundManager.swift
// VocaMac
//
// Plays bundled start/stop dictation cues for the selected tone.

import Foundation
import AppKit
import os

final class SoundManager: NSObject, NSSoundDelegate, @unchecked Sendable {

    // MARK: - Properties

    private struct Settings {
        var volume: Float = 0.5
        var toneOverride: DictationTone?
    }

    /// Set from the main actor, read by the async players on other threads.
    private let settings = OSAllocatedUnfairLock(initialState: Settings())

    /// Volume for sound effects (0.0 to 1.0)
    var volume: Float {
        get { settings.withLock { $0.volume } }
        set { settings.withLock { $0.volume = newValue } }
    }

    /// Test hook. When set, playback uses this tone instead of the saved preference.
    var toneOverride: DictationTone? {
        get { settings.withLock { $0.toneOverride } }
        set { settings.withLock { $0.toneOverride = newValue } }
    }

    /// Queue used because NSSound can block while Core Audio wakes or fails.
    private let soundQueue = DispatchQueue(label: "com.vocamac.sound-playback", qos: .utility)

    /// Lock for thread-safe access to continuation, cache, and retained sounds.
    private let continuationLock = NSLock()

    /// Callers waiting for a sound to end, by the sound they wait for: with
    /// two cues overlapping, one ending must not answer for the other.
    private var completions: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]

    /// Keeps in-flight `NSSound` instances alive until they finish.
    private var activeSounds: [NSSound] = []

    /// Cached WAV bytes keyed by `tone-cue`.
    private var wavCache: [String: Data] = [:]

    private var currentTone: DictationTone {
        if let toneOverride { return toneOverride }
        let stored = UserDefaults.standard.string(forKey: PreferenceKey.dictationTone)
        return DictationTone.resolved(stored: stored)
    }

    // MARK: - Public API

    /// Play the recording-started sound (synchronous, fire-and-forget)
    func playStartSound() {
        playCue(.start)
    }

    /// Play the recording-started sound and wait for completion
    /// Ensures the sound finishes before returning, preventing mic capture of the sound.
    func playStartSoundAsync() async {
        await playCueAsync(.start)
    }

    /// Gap between the two chimes of the Command Mode cue: close enough to
    /// read as one "double" cue, far enough apart to hear both.
    static let commandCueGap: TimeInterval = 0.11

    /// Command Mode's start cue: the start tone twice in quick succession.
    func playCommandStartSound() {
        playCue(.start)
        soundQueue.asyncAfter(deadline: .now() + Self.commandCueGap) { [weak self] in
            self?.playCue(.start)
        }
    }

    /// Command Mode's start cue, waiting for it to finish (used when other
    /// audio is muted, so the mute doesn't swallow the cue).
    func playCommandStartSoundAsync() async {
        playCue(.start)
        try? await Task.sleep(nanoseconds: UInt64(Self.commandCueGap * 1_000_000_000))
        await playCueAsync(.start)
    }

    /// Play the recording-stopped sound (synchronous, fire-and-forget)
    func playStopSound() {
        playCue(.stop)
    }

    /// Play the recording-stopped sound and wait for completion
    func playStopSoundAsync() async {
        await playCueAsync(.stop)
    }

    // MARK: - Private

    private func wavData(for kind: DictationCueKind) -> Data? {
        let tone = currentTone
        guard tone.playsCues else { return nil }
        let key = "\(tone.rawValue)-\(kind.rawValue)"
        continuationLock.lock()
        if let cached = wavCache[key] {
            continuationLock.unlock()
            return cached
        }
        continuationLock.unlock()

        guard let data = tone.audioData(for: kind) else {
            VocaLogger.warning(.soundManager, "Missing bundled dictation tone: \(tone.rawValue) \(kind.rawValue)")
            return nil
        }
        continuationLock.lock()
        wavCache[key] = data
        continuationLock.unlock()
        return data
    }

    private func playCue(_ kind: DictationCueKind) {
        guard let data = wavData(for: kind) else { return }
        let volume = self.volume

        soundQueue.async { [weak self] in
            guard let self else { return }
            guard let sound = NSSound(data: data) else {
                VocaLogger.warning(.soundManager, "Could not load dictation tone: \(self.currentTone.rawValue) \(kind.rawValue)")
                return
            }

            sound.volume = volume
            sound.delegate = self
            self.retain(sound)
            if !sound.play() {
                VocaLogger.warning(.soundManager, "Could not play dictation tone: \(self.currentTone.rawValue) \(kind.rawValue)")
                self.release(sound)
            }
        }
    }

    private func playCueAsync(_ kind: DictationCueKind) async {
        guard let data = wavData(for: kind) else { return }
        guard let sound = NSSound(data: data) else {
            VocaLogger.warning(.soundManager, "Could not load dictation tone: \(currentTone.rawValue) \(kind.rawValue)")
            return
        }

        sound.volume = volume
        sound.delegate = self
        retain(sound)

        let id = ObjectIdentifier(sound)
        return await withCheckedContinuation { continuation in
            continuationLock.withLock { completions[id] = continuation }

            if !sound.play() {
                VocaLogger.warning(.soundManager, "Could not play dictation tone: \(currentTone.rawValue) \(kind.rawValue)")
                release(sound)
                finishWaiting(for: id)
                return
            }

            // Timeout after 1 second to prevent stuck sounds from blocking
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                // Holding the sound until now keeps its identifier from
                // passing to a later cue, which this would then cut short.
                guard let self, self.finishWaiting(for: ObjectIdentifier(sound)) else { return }
                VocaLogger.warning(.soundManager, "Sound playback timeout for: \(kind.rawValue)")
            }
        }
    }

    /// Resume the caller waiting for this sound. False when none is.
    @discardableResult
    private func finishWaiting(for id: ObjectIdentifier) -> Bool {
        guard let completion = continuationLock.withLock({ completions.removeValue(forKey: id) }) else { return false }
        completion.resume()
        return true
    }

    /// Longest a sound is kept past its own length. macOS doesn't always
    /// report the end, such as when the output device goes away mid-cue, and
    /// each of those sounds then stayed in memory for good.
    static let retentionGrace: TimeInterval = 5

    var activeSoundCount: Int { continuationLock.withLock { activeSounds.count } }

    /// Internal so tests can keep a sound that never plays.
    func retain(_ sound: NSSound, grace: TimeInterval = SoundManager.retentionGrace) {
        continuationLock.withLock { activeSounds.append(sound) }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, sound.duration) + grace) { [weak self] in
            self?.release(sound)
        }
    }

    private func release(_ sound: NSSound) {
        continuationLock.lock()
        activeSounds.removeAll { $0 === sound }
        continuationLock.unlock()
    }

    // MARK: - NSSoundDelegate

    nonisolated func sound(_ sound: NSSound, didFinishPlaying FinishedPlaying: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.release(sound)
            self.finishWaiting(for: ObjectIdentifier(sound))
        }
    }
}

// MARK: - SoundPlaying Conformance

extension SoundManager: SoundPlaying {}
