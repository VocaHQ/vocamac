// AudioEngine.swift
// VocaMac
//
// Real-time microphone audio capture using AVAudioEngine.
// Captures audio in the format required by whisper.cpp (16kHz, mono, Float32 PCM).

import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio
import os
import VocaMacObjC

enum ApplicationInputMuteRecovery: Equatable {
    case noAction
    case clearMute
    case unavailable
}

enum AudioCapturePhase: Equatable {
    case stopped
    case preparing
    case recording

    var acceptsInputBuffers: Bool { self != .stopped }
    var evaluatesStopConditions: Bool { self == .recording }
}

/// Reuses the sample-rate converter while the microphone format is stable,
/// and keeps its filter state from one tap buffer to the next so a recording
/// is resampled as one continuous signal. A route change replaces it; a new
/// tap (`resetForNextCapture`) starts it from silence again.
///
/// Resetting it for every 4,096-frame buffer restarted the resampling filter
/// cold about twelve times a second and rounded each buffer's fractional
/// output length on its own, leaving a small seam in the audio at every
/// buffer boundary.
final class AudioConverterCache {
    private var converter: AVAudioConverter?
    private(set) var creationCount = 0
    /// Set off the tap thread before a capture; applied by the tap.
    private let resetPending = OSAllocatedUnfairLock(initialState: false)

    /// Start the next conversion from a clean filter state.
    func resetForNextCapture() {
        resetPending.withLock { $0 = true }
    }

    func converter(from source: AVAudioFormat, to destination: AVAudioFormat) -> AVAudioConverter? {
        let reset = resetPending.withLock { pending -> Bool in
            defer { pending = false }
            return pending
        }
        if let converter,
           converter.inputFormat == source,
           converter.outputFormat == destination {
            if reset { converter.reset() }
            return converter
        }
        converter = AVAudioConverter(from: source, to: destination)
        if converter != nil { creationCount += 1 }
        return converter
    }
}

/// Tap-owned scratch buffers. A format/size change replaces storage; callers must
/// consume the contents before the next callback reuses them.
final class AudioPCMBufferCache {
    private var storage: AVAudioPCMBuffer?
    private(set) var creationCount = 0

    func buffer(format: AVAudioFormat, capacity: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        if let storage, storage.format == format, storage.frameCapacity >= capacity {
            storage.frameLength = 0
            return storage
        }
        storage = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        if storage != nil { creationCount += 1 }
        return storage
    }
}

/// Tracks continuous silence independently of total recording time.
///
/// The user's threshold is a level, and microphones differ: a low-gain USB or
/// Bluetooth headset can keep normal speech under it, so a hands-free
/// recording stopped mid-sentence, while steady noise in a loud room stayed
/// over it and the recording never stopped. The level is therefore also
/// judged against what this recording has heard: the loudest recent sound
/// (speech) and the quietest (the room).
struct SilenceDetector {
    private(set) var lastSoundTime: Date
    private(set) var hasReportedSilence = false
    /// Loudest recent chunk, decaying, which is speech once the user talks.
    private(set) var speechPeak: Float = 0
    /// Quietest recent chunk, rising slowly, which is the room's noise.
    private(set) var noiseFloor: Float?

    init(now: Date = Date()) {
        lastSoundTime = now
    }

    mutating func reset(at now: Date = Date()) {
        lastSoundTime = now
        hasReportedSilence = false
        speechPeak = 0
        noiseFloor = nil
    }

    /// The loudest recent sound only lowers the threshold once it is this far
    /// over the room's noise: steady noise on its own is not speech. Once
    /// lowered, the noise rule still keeps the threshold at least 1.25 times
    /// the floor, so noise that varies by a quarter never counts as sound.
    /// Speech three times the room's level clears it even after the floor
    /// has crept up during a few seconds of talking; a ratio of 3 did not.
    static let speechEvidenceRatio: Float = 2.5

    /// Per chunk; about twelve seconds to halve at 85 ms chunks.
    static let peakDecay: Float = 0.995
    /// Per chunk; the floor follows louder sound only very slowly, so speech
    /// does not become the floor.
    static let floorRise: Float = 0.001
    /// Speech this far under the loudest recent sound still counts as sound.
    static let speechRatio: Float = 0.25
    /// Sound must be this far over the room's noise.
    static let noiseMargin: Float = 2
    /// The noise rule never asks for more than this share of the speech peak.
    static let noiseCapRatio: Float = 0.5
    /// Below this, nothing counts as sound however quiet the microphone.
    static let minimumThreshold: Float = 0.0003

    /// The level above which a chunk is sound, given the user's `threshold`
    /// and what the recording has heard.
    static func soundThreshold(user threshold: Float, speechPeak: Float, noiseFloor: Float?) -> Float {
        var level = threshold
        // Only once something clearly louder than the room has been heard:
        // otherwise steady noise under the setting set its own threshold
        // and counted as sound for ever.
        let heardSpeech = speechPeak > 0 && speechPeak >= (noiseFloor ?? 0) * speechEvidenceRatio
        if heardSpeech {
            level = min(level, max(minimumThreshold, speechPeak * speechRatio))
        }
        if let noiseFloor {
            level = max(level, min(noiseFloor * noiseMargin, speechPeak * noiseCapRatio))
        }
        return level
    }

    mutating func observe(
        energy: Float,
        threshold: Float,
        duration: TimeInterval,
        at now: Date
    ) -> Bool {
        let level = Self.soundThreshold(user: threshold, speechPeak: speechPeak, noiseFloor: noiseFloor)
        speechPeak = max(energy, speechPeak * Self.peakDecay)
        if let floor = noiseFloor, energy >= floor {
            noiseFloor = floor + (energy - floor) * Self.floorRise
        } else {
            noiseFloor = energy
        }
        if energy > level {
            lastSoundTime = now
            hasReportedSilence = false
            return false
        }

        guard !hasReportedSilence,
              now.timeIntervalSince(lastSoundTime) >= duration else {
            return false
        }

        hasReportedSilence = true
        return true
    }
}

/// Unchecked: the engine is driven from the main actor and `lifecycleQueue`,
/// and fed by Core Audio's render thread. State the render thread touches is
/// in `OSAllocatedUnfairLock`s (see `capturePhase`); the rest is only used on
/// `lifecycleQueue`. The compiler can't follow that split, so it is
/// documented here instead.
final class AudioEngine: @unchecked Sendable {

    // MARK: - Properties

    /// AVAudioEngine is created lazily when recording starts and torn down soon
    /// after recording stops. Keeping it alive indefinitely while idle holds an
    /// input route on the system mic, which on Bluetooth devices like AirPods
    /// forces the headset (HFP/SCO) profile and breaks remote media controls
    /// (e.g. tap-to-pause) for any other app playing audio.
    private var engine: AVAudioEngine?
    /// The capture used instead of `engine` for a chosen microphone that
    /// isn't the system input (`directCaptureDevice`). Kept, stopped, between
    /// dictations on the same device.
    private var directCapture: DirectInputCapture?
    private var pendingEngineRelease: DispatchWorkItem?
    /// Not private so tests can stand in for a microphone.
    let capturedAudio = OSAllocatedUnfairLock(initialState: [Float]())
    /// A lost input route ended the recording with its audio still in
    /// `capturedAudio`. The next stop hands it back, for a dictation that was
    /// already ending; a start or reset drops it. On `lifecycleQueue`.
    private var holdsInterruptedAudio = false
    private let monoBufferCache = AudioPCMBufferCache()
    private let outputBufferCache = AudioPCMBufferCache()
    private let sampleObserver = OSAllocatedUnfairLock<(@Sendable ([Float], Int) -> Void)?>(initialState: nil)
    var onAudioSamples: (@Sendable ([Float], Int) -> Void)? {
        get { sampleObserver.withLock { $0 } }
        set { sampleObserver.withLock { $0 = newValue } }
    }
    private let converterCache = AudioConverterCache()
    private var _isCurrentlyRecording = false
    /// Realtime-safe capture lifecycle for the input tap.
    ///
    /// The tap runs on Core Audio's render thread and must never wait on
    /// `lifecycleQueue`: `stopRecording` holds that queue while `engine.stop()`
    /// waits for the render thread to finish, so a tap that blocks on the queue
    /// deadlocks the audio graph. The preparing phase keeps the first buffers
    /// without allowing silence/max-duration callbacks before the mic is live.
    private let capturePhase = OSAllocatedUnfairLock(initialState: AudioCapturePhase.stopped)
    /// Set by `cancelPendingStart()` when the user lets go of push-to-talk while
    /// the input route is still being negotiated. Read from the settle loops,
    /// which run inside `lifecycleQueue` — so this cannot live behind that queue.
    private let startCancelled = OSAllocatedUnfairLock(initialState: false)
    /// Set by the input tap the first time Core Audio hands us a buffer.
    ///
    /// `engine.isRunning` only says the graph started, not that the HAL actually
    /// opened an input stream on the configured device. USB headsets (Apple's
    /// USB-C EarPods among them) can report a fully applied route and a running
    /// engine while never pulling a single input buffer, which surfaces as a
    /// recording that silently transcribes nothing. Written from the render
    /// thread, so it must use the same realtime-safe state as `capturePhase`.
    private let firstBufferSeen = OSAllocatedUnfairLock(initialState: false)
    /// Tap callbacks between their phase check and the end of their append.
    /// `stopRecording` hands the audio back before the tap is removed, so it
    /// waits for this to reach zero first: a callback that passed the check
    /// just before the stop would otherwise append after the buffer was
    /// emptied, and its samples (often the end of the last word) would be
    /// lost. Counted before the phase is read, so once the stop has set the
    /// phase and seen zero, any later callback sees the stopped phase.
    /// Not private so tests can stand in for a callback.
    let buffersInFlight = OSAllocatedUnfairLock(initialState: 0)
    private var configuredInputDeviceID: AudioDeviceID?
    /// The engine's I/O unit had its output side turned off to record from a
    /// chosen microphone (`makeInputOnly`). Following the system input needs
    /// a fresh engine again.
    private var engineIsInputOnly = false
    /// Zero-based input channel chosen by the user for multi-channel devices.
    /// Read by the input tap, so it lives in `captureSettings`.
    private var preferredInputChannel: Int {
        get { captureSettings.withLock { $0.preferredInputChannel } }
        set { captureSettings.withLock { $0.preferredInputChannel = newValue } }
    }
    /// Device layout the persisted input-channel index belongs to.
    private var preferredInputChannelDeviceUID: String?
    private var preferredInputChannelCount = 0
    /// Last UID passed to `startRecording`, used to rebuild the graph after a
    /// configuration change without dropping the user's selected microphone.
    private var lastPreferredInputDeviceUID: String?
    private let lifecycleQueue = DispatchQueue(label: "com.vocamac.audio-engine.lifecycle", qos: .userInitiated)
    private let recordingPreparationLock = NSLock()
    private var _isPreparingRecording = false

    static let inputRouteConfigurationTimeout: TimeInterval = 0.25
    /// Bluetooth headsets need longer for the A2DP → HFP/SCO profile switch.
    static let bluetoothInputRouteConfigurationTimeout: TimeInterval = 3.0
    static let inputRoutePollInterval: TimeInterval = 0.05
    /// HFP/SCO typically runs at 8/16/24 kHz; A2DP stays at 44.1/48 kHz.
    static let bluetoothHFPSampleRateThreshold: Double = 44100
    static let startupConfigurationChangeRecoveryWindow: TimeInterval = 1.0
    /// How long to wait for the input tap's first buffer before declaring the
    /// route dead. One 4096-frame buffer is ~85ms at 48kHz and ~256ms at 16kHz,
    /// so this leaves room for a slow first pull without stranding the user.
    static let firstInputBufferTimeout: TimeInterval = 0.75
    static let firstInputBufferPollInterval: TimeInterval = 0.01
    static let idleEngineReleaseDelay: TimeInterval = 3.0
    /// Seconds of audio reserved before a recording starts.
    static let reservedCaptureSeconds: TimeInterval = 50
    /// A nil format asks AVAudioEngine to bind the tap to the input node's live
    /// hardware format. The format can change while USB and Bluetooth routes settle.
    static let inputTapFormat: AVAudioFormat? = nil

    /// Mirrors AVAudioApplication's mute state for the realtime input tap.
    private static let applicationInputMuted = OSAllocatedUnfairLock(initialState: false)

    /// macOS requires an input-mute handler before an app can clear a mute set
    /// by a supported headset gesture or another application-level mute action.
    /// The handler must implement the mute itself, so the input tap zeroes the
    /// captured samples while this state is active.
    private static let inputMuteHandlerInstalled: Bool = {
        do {
            try AVAudioApplication.shared.setInputMuteStateChangeHandler { shouldMute in
                applyApplicationInputMuteChange(shouldMute)
            }
            return true
        } catch {
            VocaLogger.warning(
                .audioEngine,
                "Could not register application input-mute handler: \(error.localizedDescription)"
            )
            return false
        }
    }()

    var isCurrentlyRecording: Bool {
        lifecycleQueue.sync { _isCurrentlyRecording }
    }

    var isEngineAllocatedForTesting: Bool {
        lifecycleQueue.sync { engine != nil }
    }

    /// Holds `graph` as the engine a stop leaves behind before its teardown
    /// runs (running, tapped, not recording), so the release can be tested
    /// on an offline graph without a microphone.
    func holdIdleEngineForTesting(_ graph: AVAudioEngine) {
        lifecycleQueue.sync { engine = graph }
    }

    private var isPreparingRecording: Bool {
        recordingPreparationLock.lock()
        defer { recordingPreparationLock.unlock() }
        return _isPreparingRecording
    }

    // Silence detection
    private let silenceDetector = OSAllocatedUnfairLock(initialState: SilenceDetector())

    /// What the input tap reads on every buffer. `lifecycleQueue` writes it
    /// while the tap runs on Core Audio's thread, so it sits behind a lock
    /// like `capturePhase` rather than in plain properties.
    private struct CaptureSettings {
        var silenceThreshold: Float = 0.01
        var silenceDuration: Double = 2.0
        var maxDuration: TimeInterval = 60.0
        var recordingStartTime = Date()
        /// Whether the max-duration callback has already fired.
        var maxDurationCallbackFired = false
        var preferredInputChannel = 0
    }

    private let captureSettings = OSAllocatedUnfairLock(initialState: CaptureSettings())

    private var silenceThreshold: Float {
        get { captureSettings.withLock { $0.silenceThreshold } }
        set { captureSettings.withLock { $0.silenceThreshold = newValue } }
    }
    private var silenceDuration: Double {
        get { captureSettings.withLock { $0.silenceDuration } }
        set { captureSettings.withLock { $0.silenceDuration = newValue } }
    }
    private var maxDuration: TimeInterval {
        get { captureSettings.withLock { $0.maxDuration } }
        set { captureSettings.withLock { $0.maxDuration = newValue } }
    }
    private var recordingStartTime: Date {
        get { captureSettings.withLock { $0.recordingStartTime } }
        set { captureSettings.withLock { $0.recordingStartTime = newValue } }
    }
    private var maxDurationCallbackFired: Bool {
        get { captureSettings.withLock { $0.maxDurationCallbackFired } }
        set { captureSettings.withLock { $0.maxDurationCallbackFired = newValue } }
    }

    /// Buffers the tap has kept, so a stop can wait for the one in flight.
    private let deliveredBufferCount = OSAllocatedUnfairLock(initialState: 0)
    /// Set while a stop waits for `lifecycleQueue`, so a route-change restart
    /// holding it gives up its settle loops instead of making the stop wait
    /// seconds behind it. Read lock-free for the same reason as `startCancelled`.
    private let stopRequested = OSAllocatedUnfairLock(initialState: false)

    // Audio level throttling
    private var lastLevelReportTime: Date = Date()
    private let levelReportInterval: TimeInterval = 1.0 / 15.0  // ~15 Hz

    /// Target audio format for whisper.cpp
    static let whisperFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16000.0,
        channels: 1,
        interleaved: false
    )!

    // MARK: - Callbacks

    /// Called with the current audio level (0.0 - 1.0) for UI visualization
    var onAudioLevel: ((Float) -> Void)?

    /// Called when silence is detected for the configured duration
    var onSilenceDetected: (() -> Void)?

    /// Called when max recording duration is reached
    var onMaxDurationReached: (() -> Void)?

    /// Called when a recording cannot be recovered after an audio route change
    /// (mic unplugged, Bluetooth disconnect, or a failed in-place restart).
    /// AppState should use this to recover from a stuck recording state.
    var onAudioDeviceChanged: (() -> Void)?

    /// Called when the pinned microphone could not be configured and recording
    /// continued on another device. The argument is a user-facing sentence.
    var onInputDeviceFallback: ((String) -> Void)?

    // MARK: - Initialization

    init() {
        // Note: we intentionally do NOT create the AVAudioEngine here, nor
        // register for AVAudioEngineConfigurationChange. Both actions cause the
        // engine's input node to materialise and claim the system input route,
        // which on Bluetooth headsets forces the HFP profile. The observer is
        // attached as part of `acquireEngine()` instead, and torn down by
        // `releaseEngine()` once the stopped engine has been idle briefly.
    }

    deinit {
        pendingEngineRelease?.cancel()
        // Make sure any active engine and its observer are released. This is a
        // safety net — under normal flows `stopRecording`/`forceReset` will
        // already have torn things down.
        if let engine {
            NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: engine)
        }
    }

    // MARK: - Engine Lifecycle

    /// Lazily create the AVAudioEngine and start observing configuration changes.
    /// Must be called on `lifecycleQueue`.
    private func acquireEngine() -> AVAudioEngine {
        pendingEngineRelease?.cancel()
        pendingEngineRelease = nil

        if let engine { return engine }
        let newEngine = AVAudioEngine()
        engine = newEngine
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioConfigurationChange),
            name: .AVAudioEngineConfigurationChange,
            object: newEngine
        )
        VocaLogger.debug(.audioEngine, "AVAudioEngine instance acquired")
        return newEngine
    }

    /// Tear down the AVAudioEngine, removing its observer and releasing the
    /// underlying input route so other apps (and Bluetooth audio profiles)
    /// aren't affected while we're idle.
    /// Must be called on `lifecycleQueue`.
    private func releaseEngine() {
        pendingEngineRelease?.cancel()
        pendingEngineRelease = nil

        configuredInputDeviceID = nil
        engineIsInputOnly = false
        guard let engine else { return }
        NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: engine)
        self.engine = nil
        VocaLogger.debug(.audioEngine, "AVAudioEngine instance released")
    }

    /// Release the engine after a short idle window so rapid push-to-talk
    /// recordings can reuse a warm input route.
    /// Must be called on `lifecycleQueue`.
    private func scheduleEngineRelease() {
        pendingEngineRelease?.cancel()
        pendingEngineRelease = nil

        let isBluetooth = configuredInputDeviceID.map(Self.isBluetoothDevice) ?? true
        guard Self.releasesEngineWhenIdle(isBluetoothInput: isBluetooth) else {
            VocaLogger.debug(.audioEngine, "AVAudioEngine instance kept for the next recording (not Bluetooth)")
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self._isCurrentlyRecording else { return }
            self.releaseEngine()
        }
        pendingEngineRelease = workItem

        lifecycleQueue.asyncAfter(deadline: .now() + Self.idleEngineReleaseDelay, execute: workItem)
        VocaLogger.debug(.audioEngine, "AVAudioEngine instance scheduled for idle release")
    }

    /// Whether a stopped engine is released after `idleEngineReleaseDelay`.
    ///
    /// Only a Bluetooth input needs it: a stopped engine keeps the headset in
    /// its call (HFP) profile, which degrades its audio and breaks media
    /// controls in other apps. A built-in or USB microphone has no such
    /// profile, and keeping the engine spares the next recording a cold start.
    /// An unknown input is treated as Bluetooth. A route change while idle
    /// still retires the engine (`handleAudioConfigurationChange`).
    static func releasesEngineWhenIdle(isBluetoothInput: Bool) -> Bool {
        isBluetoothInput
    }

    var isConfiguredInputBluetoothForTesting: Bool {
        lifecycleQueue.sync { configuredInputDeviceID.map(Self.isBluetoothDevice) ?? true }
    }

    // MARK: - Audio Configuration Change

    /// Called when macOS detects an audio hardware configuration change.
    /// This happens when a microphone is unplugged/replugged, Bluetooth audio
    /// disconnects, or the default audio device changes (e.g., after sleep).
    ///
    /// Apple stops the engine and posts this notification. Do not deallocate
    /// `AVAudioEngine` from the handler — AVFAudio may still be running
    /// `AVAudioIOUnit` property listeners on another queue.
    /// https://developer.apple.com/documentation/avfaudio/avaudioengineconfigurationchangenotification
    @objc private func handleAudioConfigurationChange(_ notification: Notification) {
        // Capture preparation state on the posting queue. startRecording holds
        // lifecycleQueue during Bluetooth HFP settle, so reading later would race.
        let occurredDuringRecordingPreparation = isPreparingRecording
        let source = (notification.object as AnyObject?).map(ObjectIdentifier.init)

        lifecycleQueue.async { [weak self] in
            guard let self = self else { return }
            // Queued before its engine was retired (a direct capture started
            // meanwhile): it says nothing about the recording now running.
            guard Self.isFromCurrentEngine(source: source, current: self.engine.map(ObjectIdentifier.init)) else {
                VocaLogger.info(.audioEngine, "Ignoring a configuration change from a retired audio engine")
                return
            }
            VocaLogger.info(.audioEngine, "Audio configuration changed (device plug/unplug or route change)")

            let wasRecording = self._isCurrentlyRecording
            let elapsedSinceRecordingStart = Date().timeIntervalSince(self.recordingStartTime)
            let currentInputDeviceID = self.engine?.inputNode.audioUnit.flatMap {
                Self.currentInputDeviceID(for: $0)
            }
            // Preparation notifications are queued behind startRecording's sync work,
            // so by the time we run here preparation has usually finished. Only ignore
            // those delayed notifications when the configured route is still healthy;
            // otherwise a disconnect mid-settle would be silently dropped.
            if Self.shouldIgnoreConfigurationChange(
                occurredDuringRecordingPreparation: occurredDuringRecordingPreparation,
                isStillPreparingRecording: self.isPreparingRecording,
                isRecording: wasRecording,
                engineIsRunning: self.engine?.isRunning == true,
                elapsedSinceRecordingStart: elapsedSinceRecordingStart,
                configuredInputDeviceID: self.configuredInputDeviceID,
                currentInputDeviceID: currentInputDeviceID,
                currentDeviceName: currentInputDeviceID.flatMap(Self.audioDeviceName),
                currentDeviceUID: currentInputDeviceID.flatMap(Self.audioDeviceUID)
            ) {
                VocaLogger.info(.audioEngine, "Configuration change did not disrupt the configured recording route")
                return
            }

            if wasRecording {
                VocaLogger.warning(.audioEngine, "Configuration changed while recording — restarting audio graph")
                self.setIsPreparingRecording(true)
                let recovered = self.restartRecordingGraph()
                self.setIsPreparingRecording(false)
                if recovered {
                    VocaLogger.info(.audioEngine, "Audio graph restarted after configuration change")
                    return
                }

                if self.stopRequested.withLock({ $0 }) {
                    // A stop is waiting behind this restart and gave up its
                    // settle. Leave the recording on for it, with what was
                    // captured before the change, and drop the broken graph.
                    VocaLogger.info(.audioEngine, "Stop arrived during the route-change restart; ending the recording there")
                    self.setCaptureActive(false)
                    self.removeInputTap(reason: "stop during configuration-change restart")
                    self.retireEngineAfterConfigurationChange()
                    return
                }
                VocaLogger.warning(.audioEngine, "Failed to restart audio graph after configuration change")
                self.endInterruptedRecording()
                self.removeInputTap(reason: "audio configuration change")
                self.retireEngineAfterConfigurationChange()
                DispatchQueue.main.async { [weak self] in
                    self?.onAudioDeviceChanged?()
                }
                return
            }

            // Idle engine was invalidated (typical HFP → A2DP fallback after stop).
            // Detach it now so the next recording gets a fresh instance, but keep
            // the old object alive until AVFAudio finishes its callbacks.
            self.retireEngineAfterConfigurationChange()
        }
    }

    /// Detaches the current engine so the next recording creates a new one,
    /// without deallocating the old `AVAudioEngine` on this turn.
    /// Must be called on `lifecycleQueue`.
    private func retireEngineAfterConfigurationChange() {
        pendingEngineRelease?.cancel()
        pendingEngineRelease = nil
        configuredInputDeviceID = nil
        engineIsInputOnly = false

        guard let oldEngine = engine else { return }

        NotificationCenter.default.removeObserver(
            self,
            name: .AVAudioEngineConfigurationChange,
            object: oldEngine
        )
        engine = nil
        VocaLogger.info(.audioEngine, "Audio engine retired after configuration change")

        // Only kept alive here, never used.
        let retired = UncheckedSendableBox(oldEngine)
        lifecycleQueue.asyncAfter(deadline: .now() + Self.idleEngineReleaseDelay) {
            withExtendedLifetime(retired) {}
        }
    }

    /// Rebuilds the input tap and restarts the existing engine after Apple
    /// stops it for a configuration change. Keeps captured audio and does not
    /// notify AppState on success.
    /// Must be called on `lifecycleQueue`.
    private func restartRecordingGraph() -> Bool {
        guard let engine else { return false }

        removeInputTap(reason: "configuration-change restart")
        engine.stop()
        engine.reset()

        let inputNode = engine.inputNode
        guard let configuredInputDeviceID = configureInputRoute(
            preferredInputDeviceID: lastPreferredInputDeviceUID,
            engine: engine,
            inputNode: inputNode
        ) else {
            return false
        }
        self.configuredInputDeviceID = configuredInputDeviceID

        Self.alignInputClientRate(of: inputNode)
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard isValidInputFormat(inputFormat) else {
            VocaLogger.error(
                .audioEngine,
                "Invalid input format after configuration change: sampleRate=\(inputFormat.sampleRate), channels=\(inputFormat.channelCount)"
            )
            return false
        }
        syncPreferredInputChannel(
            with: configuredInputDeviceID,
            channelCount: Int(inputFormat.channelCount)
        )

        if let startFailure = installTapAndStart(engine: engine, inputNode: inputNode, inputFormat: inputFormat) {
            VocaLogger.error(.audioEngine, "Failed to restart audio engine after configuration change: \(startFailure)")
            removeInputTap(reason: "configuration-change restart failure")
            return false
        }

        guard engine.isRunning else { return false }

        // Same trap as a cold start: the rebuilt graph can run without the HAL
        // ever opening an input stream. Treat that as a failed restart so the
        // caller tears down and tells AppState, instead of leaving the user
        // recording into nothing for the rest of the utterance.
        guard waitForFirstInputBuffer() else {
            VocaLogger.warning(
                .audioEngine,
                "Audio graph restarted but no input arrived within \(Self.firstInputBufferTimeout)s"
            )
            setCaptureActive(false)
            removeInputTap(reason: "silent restart")
            engine.stop()
            return false
        }

        // `installTapAndStart` arms the tap in preparing mode. This was already
        // a live recording before the route change, so re-enable silence and
        // max-duration checks once the replacement route proves it can capture.
        setRecordingActive(true)
        return true
    }

    // MARK: - Permission Handling

    /// Check current microphone permission status (tri-state)
    func checkPermissionStatus() -> PermissionStatus {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return .granted
        case .undetermined:
            return .notDetermined
        case .denied:
            return .denied
        @unknown default:
            return .denied
        }
    }

    /// Request microphone permission from the user
    func requestPermission(completion: @escaping @Sendable (Bool) -> Void) {
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }

    // MARK: - Recording Control

    /// Abandon a start that is still negotiating its input route.
    ///
    /// Bluetooth headsets take up to `bluetoothInputRouteConfigurationTimeout`
    /// to switch from A2DP to HFP, and `startRecording` holds `lifecycleQueue`
    /// for that whole time. A user who releases push-to-talk during it would
    /// otherwise wait out the settle and then be handed an empty buffer. This
    /// is deliberately lock-free so it can be called while the queue is busy.
    func cancelPendingStart() {
        startCancelled.withLock { $0 = true }
    }

    /// Whether route negotiation should give up: the start was cancelled,
    /// or a stop is waiting behind a route-change restart.
    private var isStartCancelled: Bool {
        startCancelled.withLock { $0 } || stopRequested.withLock { $0 }
    }

    /// Start recording audio from the microphone
    /// - Parameters:
    ///   - silenceThreshold: RMS energy threshold below which audio is considered silence
    ///   - silenceDuration: Seconds of silence before triggering silence detection callback
    ///   - maxDuration: Maximum recording duration in seconds
    ///   - preferredInputChannel: Zero-based channel to capture from a multi-channel device
    ///   - preferredInputChannelDeviceID: Device UID the saved channel belongs to
    ///   - preferredInputChannelCount: Channel count when the selection was saved
    /// - Returns: `true` when the engine is recording, otherwise `false`.
    @discardableResult
    func startRecording(
        silenceThreshold: Float = 0.01,
        silenceDuration: Double = 2.0,
        maxDuration: TimeInterval = 60.0,
        preferredInputDeviceID: String? = nil,
        preferredInputChannel: Int = 0,
        preferredInputChannelDeviceID: String? = nil,
        preferredInputChannelCount: Int = 0
    ) -> Bool {
        lifecycleQueue.sync {
            guard !self._isCurrentlyRecording else { return true }

            // Before anything can fail: a start that never records must not
            // leave an interrupted recording's audio for its own stop.
            self.clearAudioBuffer()
            self.setIsPreparingRecording(true)
            // Cleared on both ends so a cancel can only ever apply to the start
            // it was meant for: on entry against one that landed with no start in
            // flight, and on exit against one that arrived after the last check
            // (the caller stops the finished recording instead) — either would
            // otherwise poison the next start or a mid-recording route restart.
            self.startCancelled.withLock { $0 = false }
            defer {
                self.setIsPreparingRecording(false)
                self.startCancelled.withLock { $0 = false }
            }

            self.lastPreferredInputDeviceUID = preferredInputDeviceID
            self.silenceThreshold = silenceThreshold
            self.silenceDuration = SilenceDetectionSettings.clampedDuration(silenceDuration)
            self.maxDuration = maxDuration
            self.preferredInputChannel = max(0, preferredInputChannel)
            self.preferredInputChannelDeviceUID = preferredInputChannelDeviceID
            self.preferredInputChannelCount = max(0, preferredInputChannelCount)

            guard Self.prepareApplicationInputForRecording() else {
                return false
            }

            resetRecordingState()

            // The microphone an engine start failed on with an unexplained
            // error, for the second attempt to record without an engine.
            var bypassDevice: AudioDeviceID?

            for attempt in 1...2 {
                if isStartCancelled {
                    return abandonCancelledStart()
                }

                if let device = bypassDevice {
                    VocaLogger.warning(.audioEngine, "Recording the microphone directly after the audio engine failed to start")
                    switch startDirectCapture(on: device, attempt: attempt) {
                    case .started: return true
                    case .cancelled: return abandonCancelledStart()
                    // A fresh engine is the last resort.
                    case .retry, .failed, .useEngine: resetRecordingState()
                    }
                }

                if bypassDevice == nil, let deviceID = Self.directCaptureDevice(forPreferredUID: preferredInputDeviceID) {
                    switch startDirectCapture(on: deviceID, attempt: attempt) {
                    case .started: return true
                    case .cancelled: return abandonCancelledStart()
                    case .retry: continue
                    case .failed: return false
                    case .useEngine: break
                    }
                }
                stopDirectCapture(release: true)
                // An engine made input-only for a chosen microphone can't
                // follow the system input (its output side is off).
                if engineIsInputOnly, Self.followsSystemInput(preferredInputDeviceUID: preferredInputDeviceID) {
                    VocaLogger.info(.audioEngine, "Following the system input again: replacing the engine set up for a chosen microphone")
                    retireEngineAfterConfigurationChange()
                }
                let engine = acquireEngine()
                let inputNode = engine.inputNode
                guard let configuredInputDeviceID = configureInputRoute(
                    preferredInputDeviceID: preferredInputDeviceID,
                    engine: engine,
                    inputNode: inputNode
                ) else {
                    if isStartCancelled {
                        return abandonCancelledStart()
                    }
                    recoverFromStartFailure(notifyAppState: false)
                    return false
                }
                self.configuredInputDeviceID = configuredInputDeviceID

                // The route is up but the user has already let go. Starting now
                // would capture only the silence after they stopped talking.
                if isStartCancelled {
                    return abandonCancelledStart()
                }

                Self.alignInputClientRate(of: inputNode)
                let inputFormat = inputNode.outputFormat(forBus: 0)

                guard isValidInputFormat(inputFormat) else {
                    VocaLogger.error(
                        .audioEngine,
                        "Invalid input format before recording start: sampleRate=\(inputFormat.sampleRate), channels=\(inputFormat.channelCount)"
                    )
                    recoverFromStartFailure(notifyAppState: false)
                    return false
                }
                self.syncPreferredInputChannel(
                    with: configuredInputDeviceID,
                    channelCount: Int(inputFormat.channelCount)
                )

                // A previous failed start can leave a tap installed even when our
                // recording flag is false. Remove any stale tap before installing a
                // fresh one; otherwise AVAudioEngine raises an uncaught NSException.
                removeInputTap(reason: "pre-start cleanup")

                VocaLogger.info(
                    .audioEngine,
                    "Installing input tap: \(inputFormat.sampleRate)Hz, \(inputFormat.channelCount)ch"
                )

                // Keep buffers from the moment the graph starts. The recording
                // flag is only set once the start is confirmed, and the first
                // buffers arrive before that — dropping them clips the start of
                // short push-to-talk utterances. Failure paths clear the buffer.
                // A new recording is a new signal: start the resampler clean.
                converterCache.resetForNextCapture()
                setCaptureActive(true)

                var startError: Error?
                let exception = VocaObjCExceptionCatcher.catchException { [weak self] in
                    guard let self = self else { return }

                    inputNode.installTap(
                        onBus: 0,
                        bufferSize: 4096,
                        format: Self.inputTapFormat
                    ) { [weak self] buffer, _ in
                        self?.processAudioBuffer(buffer, inputFormat: buffer.format)
                    }

                    engine.prepare()

                    do {
                        try engine.start()
                    } catch {
                        startError = error
                    }
                }

                if let exception {
                    VocaLogger.error(.audioEngine, "AVAudioEngine exception while starting recording: \(exception.localizedDescription)")
                    recoverFromStartFailure(notifyAppState: false)
                    return false
                }

                if let startError {
                    VocaLogger.error(
                        .audioEngine,
                        "Failed to start audio engine (attempt \(attempt)): \(Self.describeCoreAudioError(startError))"
                    )
                    recoverFromStartFailure(notifyAppState: false)

                    if Self.shouldRetryStart(after: startError, attempt: attempt) {
                        if Self.bypassesEngine(after: startError), !Self.isBluetoothDevice(configuredInputDeviceID) {
                            bypassDevice = configuredInputDeviceID
                        }
                        VocaLogger.warning(.audioEngine, "Retrying the microphone after a start error a second try can clear")
                        continue
                    }
                    return false
                }

                guard engine.isRunning else {
                    VocaLogger.warning(.audioEngine, "Audio engine stopped during route configuration (attempt \(attempt))")
                    recoverFromStartFailure(notifyAppState: false)
                    if attempt == 1 {
                        continue
                    }
                    return false
                }

                // A running engine on an applied route still isn't capture. Wait
                // for a real buffer before telling AppState the mic is live —
                // otherwise the user talks into a route that never opened and
                // gets back an empty recording with no indication why.
                guard waitForFirstInputBuffer() else {
                    if isStartCancelled {
                        return abandonCancelledStart()
                    }
                    let deviceName = Self.audioDeviceName(for: configuredInputDeviceID) ?? "the input device"
                    VocaLogger.warning(
                        .audioEngine,
                        "No audio arrived from \(deviceName) within \(Self.firstInputBufferTimeout)s of starting (attempt \(attempt)); the route applied but Core Audio never opened an input stream"
                    )
                    // Drops the engine entirely, so the retry cold-acquires a
                    // fresh AUHAL rather than reusing the stuck one.
                    recoverFromStartFailure(notifyAppState: false)
                    if attempt == 1 {
                        continue
                    }
                    return false
                }

                // Anchor max-duration / startup recovery to the moment capture
                // actually begins, not the start of Bluetooth route settling.
                recordingStartTime = Date()
                silenceDetector.withLock { $0.reset() }
                setRecordingActive(true)
                return true
            }

            return false
        }
    }

    /// Stop recording and return the captured audio samples
    /// - Returns: Array of Float32 PCM samples at 16kHz mono
    func stopRecording() -> [Float] {
        // Before queuing: a route-change restart holding `lifecycleQueue`
        // (seconds on Bluetooth) sees this and stops settling.
        stopRequested.withLock { $0 = true }
        return lifecycleQueue.sync {
            defer { stopRequested.withLock { $0 = false } }
            guard _isCurrentlyRecording else {
                guard holdsInterruptedAudio else { return [] }
                holdsInterruptedAudio = false
                _ = waitForBuffersInFlight()
                return capturedSamplesAndResetBuffer()
            }

            collectInputTail()
            setRecordingActive(false)
            // A callback still appending after the bounded wait (a stalled
            // render thread) must not append after the hand-back: tear the
            // capture down first then, as before this change, since
            // stopping the engine waits for the render thread to finish.
            let tornDown = !waitForBuffersInFlight()
            if tornDown { tearDownStoppedCapture() }

            // Hand the audio back first: once the phase is `.stopped` the tap
            // keeps nothing more, so removing it and stopping the engine
            // (which waits for the render thread) need not hold up the
            // transcription. The teardown runs next on this serial queue, so
            // a later start or reset still sees a stopped engine.
            let samples = capturedSamplesAndResetBuffer()
            let duration = Double(samples.count) / Self.whisperFormat.sampleRate
            VocaLogger.info(
                .audioEngine,
                "Captured \(samples.count) samples (\(String(format: "%.2f", duration))s)"
            )

            if !tornDown {
                lifecycleQueue.async { [self] in
                    // Defensive: the queue is serial, so a later start runs
                    // after this, but never tear down an engine that is
                    // recording again.
                    guard !_isCurrentlyRecording else { return }
                    tearDownStoppedCapture()
                }
            }

            return samples
        }
    }

    /// Longest a stop waits for a tap callback already appending.
    static let inFlightBufferWait: TimeInterval = 0.25

    /// Waits until no tap callback is between its phase check and its
    /// append, so the samples handed back include everything it accepted.
    /// Bounded, so a stalled render thread can't hold the stop; false when
    /// a callback was still in flight at the deadline.
    /// Must be called on `lifecycleQueue` after the phase is stopped.
    private func waitForBuffersInFlight() -> Bool {
        let deadline = Date().addingTimeInterval(Self.inFlightBufferWait)
        while buffersInFlight.withLock({ $0 }) > 0 {
            guard Date() < deadline else {
                VocaLogger.warning(.audioEngine, "An audio callback was still running at stop; stopping the engine before taking the audio")
                return false
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return true
    }

    /// Removes the tap and stops the engine after a recording stops.
    /// Must be called on `lifecycleQueue`.
    private func tearDownStoppedCapture() {
        removeInputTap(reason: "stop recording")
        engine?.stop()
        stopDirectCapture(release: false)

        // Keep the stopped engine briefly so rapid push-to-talk recordings
        // don't cold-reacquire a silent input route, then release it so we
        // don't keep forcing Bluetooth headsets into HFP while idle.
        scheduleEngineRelease()
    }

    /// Longest a stop waits for the tap's next buffer.
    static let stopTailWait: TimeInterval = 0.1

    /// Longest a stop keeps listening, in all, when the user let go while
    /// still speaking: the end of the last word ("…and that's final") is
    /// often still sounding when the key comes up.
    static let stopTailExtension: TimeInterval = 0.3

    /// Audio a released key's tail is judged on: its last 100 ms.
    static let stopTailWindow = 1_600

    /// Whether the end of `samples` is still voiced: the RMS energy of the
    /// last `stopTailWindow` samples is above twice `threshold`, the
    /// silence threshold, so room noise alone doesn't hold the stop.
    static func endsInSpeech(_ samples: ArraySlice<Float>, threshold: Float) -> Bool {
        let tail = samples.suffix(stopTailWindow)
        guard tail.count >= stopTailWindow / 2 else { return false }
        let energy = (tail.reduce(Float(0)) { $0 + $1 * $1 } / Float(tail.count)).squareRoot()
        return energy > max(threshold, 0.005) * 2
    }

    /// Wait for the buffer Core Audio is filling when the user stops.
    ///
    /// The tap delivers a buffer every ~85 ms (4,096 frames at 48 kHz).
    /// Removing it at once threw away whatever had been captured since the
    /// last one, often the end of the last word. The tap keeps taking audio
    /// meanwhile, without silence or time-limit checks, until one more buffer
    /// arrives or `stopTailWait` passes. Smaller tap buffers would not help:
    /// AVAudioEngine does not go below about 100 ms on macOS.
    /// Must be called on `lifecycleQueue`.
    private func collectInputTail() {
        guard engine?.isRunning == true || directCapture?.isRunning == true,
              capturePhase.withLock({ $0 == .recording }) else { return }
        capturePhase.withLock { $0 = .preparing }
        let start = Date()
        var delivered = deliveredBufferCount.withLock { $0 }
        var deadline = start.addingTimeInterval(Self.stopTailWait)
        while Date() < deadline, deliveredBufferCount.withLock({ $0 }) == delivered {
            Thread.sleep(forTimeInterval: 0.005)
        }
        // Released mid-word: keep taking buffers while the end of what was
        // captured is still voiced, up to `stopTailExtension` in all. Silent
        // at release, which is most stops, costs nothing more.
        let threshold = silenceThreshold
        let limit = start.addingTimeInterval(Self.stopTailExtension)
        while Date() < limit,
              capturedAudio.withLock({ Self.endsInSpeech($0[...], threshold: threshold) }) {
            delivered = deliveredBufferCount.withLock { $0 }
            deadline = min(limit, Date().addingTimeInterval(Self.stopTailWait))
            while Date() < deadline, deliveredBufferCount.withLock({ $0 }) == delivered {
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard deliveredBufferCount.withLock({ $0 }) != delivered else { break }
        }
        let held = Date().timeIntervalSince(start)
        if held > Self.stopTailWait + 0.02 {
            VocaLogger.debug(.audioEngine, "Kept listening \(Int(held * 1000)) ms after stop: speech was still going")
        }
    }

    /// Drop a stopped engine kept warm for the next dictation (wired and
    /// built-in mics keep one; see `releasesEngineWhenIdle`).
    ///
    /// Called around system sleep: an engine kept across sleep holds Core
    /// Audio state that wake invalidates, and the first start after wake
    /// could deadlock inside AVFAudio (GetHWFormat on our queue against
    /// IOUnitConfigurationChanged on the engine's), leaving the app stuck
    /// "recording" (vocamac#400). Unlike `forceReset` it never touches a
    /// recording that is running or starting.
    func releaseIdleEngine() {
        lifecycleQueue.async { [self] in
            guard engine != nil || directCapture != nil, !_isCurrentlyRecording, !isPreparingRecording else { return }
            stopDirectCapture(release: true)
            guard engine != nil else { return }
            VocaLogger.info(.audioEngine, "Releasing the idle audio engine around system sleep")
            // A stop that was collecting its last buffer when this was queued
            // has not torn its capture down yet: its teardown runs after this
            // and would find no engine. Take the tap off and stop the engine
            // here, or the retired engine keeps feeding the next recording.
            removeInputTap(reason: "release idle engine")
            engine?.stop()
            // Detached, not deallocated here: AVFAudio may still be running
            // its own callbacks for this engine.
            retireEngineAfterConfigurationChange()
        }
    }

    /// Forcibly reset the audio engine to a clean state, regardless of current state.
    /// This is a last-resort recovery mechanism — it unconditionally tears down
    /// taps, stops the engine, clears buffers, and resets all flags.
    /// Use when the engine is suspected to be in an inconsistent state.
    ///
    /// Returns without waiting: a Bluetooth start can hold `lifecycleQueue` for
    /// seconds, and recovery is called from the main thread exactly when the
    /// microphone looks stuck. The start in flight is cancelled first, and any
    /// later start or stop queues behind this reset.
    func forceReset() {
        cancelPendingStart()
        lifecycleQueue.async { [self] in
            VocaLogger.warning(.audioEngine, "Force reset requested (wasRecording=\(_isCurrentlyRecording))")

            setRecordingActive(false)
            silenceDetector.withLock { $0.reset() }
            maxDurationCallbackFired = false

            removeInputTap(reason: "force reset")
            engine?.stop()
            engine?.reset()
            stopDirectCapture(release: true)
            clearAudioBuffer()

            // Drop the engine entirely so the input route is released. The
            // next recording will create a fresh instance.
            releaseEngine()
            // Nothing is starting any more; don't let the cancel hit a later start.
            startCancelled.withLock { $0 = false }

            VocaLogger.info(.audioEngine, "Force reset complete — engine is clean")
        }
    }

    // MARK: - Lifecycle Helpers

    /// Resets per-recording state before a new capture attempt.
    private func resetRecordingState() {
        clearAudioBuffer()
        // Allocate before the tap starts, including room for route preparation.
        // Most dictations are short, so reserve a minute (~4 MB) rather than
        // the whole limit (39 MB at ten minutes); a longer one grows as it goes.
        let seconds = maxDuration.isFinite ? min(Self.reservedCaptureSeconds, max(0, maxDuration)) : 60
        capturedAudio.withLock { $0.reserveCapacity(Int((seconds + 10) * 16_000)) }
        silenceDetector.withLock { $0.reset() }
        recordingStartTime = Date()
        maxDurationCallbackFired = false
    }

    /// Updates the recording flag and its realtime-safe mirror together.
    /// Must be called on `lifecycleQueue`.
    private func setRecordingActive(_ active: Bool) {
        _isCurrentlyRecording = active
        capturePhase.withLock { $0 = active ? .recording : .stopped }
    }

    /// Lets the input tap keep audio before `_isCurrentlyRecording` flips, so
    /// the first buffers after `engine.start()` are not thrown away.
    private func setCaptureActive(_ active: Bool) {
        if active {
            firstBufferSeen.withLock { $0 = false }
            silenceDetector.withLock { $0.reset() }
        }
        capturePhase.withLock { $0 = active ? .preparing : .stopped }
    }

    /// Blocks until the input tap delivers its first buffer, or the timeout
    /// expires. A running engine on an applied route is not proof that Core
    /// Audio opened an input stream; only a delivered buffer is.
    /// Must be called on `lifecycleQueue`.
    private func waitForFirstInputBuffer(
        timeout: TimeInterval = firstInputBufferTimeout
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if firstBufferSeen.withLock({ $0 }) { return true }
            if isStartCancelled { return false }
            Thread.sleep(forTimeInterval: Self.firstInputBufferPollInterval)
        }
        return firstBufferSeen.withLock { $0 }
    }

    private func setIsPreparingRecording(_ isPreparing: Bool) {
        recordingPreparationLock.lock()
        _isPreparingRecording = isPreparing
        recordingPreparationLock.unlock()
    }

    /// Ends a recording whose input route is gone, keeping what it captured
    /// for a stop that is on its way. Must be called on `lifecycleQueue`.
    func endInterruptedRecording() {
        setRecordingActive(false)
        silenceDetector.withLock { $0.reset() }
        maxDurationCallbackFired = false
        holdsInterruptedAudio = true
    }

    /// Clears captured audio samples while preserving buffer capacity.
    private func clearAudioBuffer() {
        holdsInterruptedAudio = false
        capturedAudio.withLock { $0.removeAll(keepingCapacity: true) }
    }

    /// Returns captured samples and clears the backing buffer.
    private func capturedSamplesAndResetBuffer() -> [Float] {
        capturedAudio.withLock { samples in
            // Transfer ownership instead of retaining a second full-capacity array.
            let result = samples
            samples = []
            return result
        }
    }

    /// Checks whether a hardware input format is safe to pass to AVAudioEngine.
    /// Invalid or transient formats can cause installTap to raise NSException.
    private func isValidInputFormat(_ format: AVAudioFormat) -> Bool {
        format.sampleRate.isFinite && format.sampleRate > 0 && format.channelCount > 0
    }

    /// Removes the current input tap while converting AVFoundation NSExceptions
    /// into log messages instead of process aborts. No-op if the engine has
    /// already been released.
    private func removeInputTap(reason: String) {
        guard let engine else { return }
        let exception = VocaObjCExceptionCatcher.catchException {
            engine.inputNode.removeTap(onBus: 0)
        }

        if let exception {
            VocaLogger.warning(.audioEngine, "Ignoring AVAudioEngine exception while removing tap during \(reason): \(exception.localizedDescription)")
        }
    }

    /// Installs the input tap and starts the engine. Returns a description of
    /// the failure, or `nil` when `engine.isRunning` after start.
    private func installTapAndStart(
        engine: AVAudioEngine,
        inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat
    ) -> String? {
        VocaLogger.info(
            .audioEngine,
            "Installing input tap: \(inputFormat.sampleRate)Hz, \(inputFormat.channelCount)ch"
        )
        // A new tap is a new signal: don't carry the resampler's filter state
        // over from the last recording or the route before a restart.
        converterCache.resetForNextCapture()
        // Capture from the first buffer; see the note in `startRecording`.
        setCaptureActive(true)
        var startError: Error?
        let exception = VocaObjCExceptionCatcher.catchException { [weak self] in
            guard let self else { return }
            inputNode.installTap(
                onBus: 0,
                bufferSize: 4096,
                format: Self.inputTapFormat
            ) { [weak self] buffer, _ in
                self?.processAudioBuffer(buffer, inputFormat: buffer.format)
            }
            engine.prepare()
            do {
                try engine.start()
            } catch {
                startError = error
            }
        }
        if let exception {
            return exception.localizedDescription
        }
        if let startError {
            return Self.describeCoreAudioError(startError)
        }
        guard engine.isRunning else {
            return "engine stopped during start"
        }
        return nil
    }

    /// Tears down a start the user abandoned mid-negotiation.
    ///
    /// Unlike a failed start, the engine is kept for the idle window: the route
    /// it just negotiated is the expensive part, and someone who released too
    /// early is about to press again.
    ///
    /// A cancel can land either side of `engine.start()` — the route settle runs
    /// before it, the first-buffer wait after — so the engine may or may not be
    /// running here. Stop it when it is: `releaseEngine()` only drops the
    /// reference and would otherwise leave a live engine holding the input
    /// route (and Bluetooth headsets pinned to HFP) until ARC got to it.
    /// Must be called on `lifecycleQueue`.
    private func abandonCancelledStart() -> Bool {
        setRecordingActive(false)
        silenceDetector.withLock { $0.reset() }
        maxDurationCallbackFired = false
        removeInputTap(reason: "cancelled start")
        if engine?.isRunning == true {
            engine?.stop()
        }
        stopDirectCapture(release: false)
        clearAudioBuffer()
        scheduleEngineRelease()
        VocaLogger.info(.audioEngine, "Start cancelled before capture began — keeping the negotiated route warm")
        return false
    }

    // MARK: - Direct capture

    enum DirectStartOutcome { case started, cancelled, retry, failed, useEngine }

    /// Whether a configuration change came from the engine in use. A
    /// notification without an engine is treated as current, as before.
    static func isFromCurrentEngine(source: ObjectIdentifier?, current: ObjectIdentifier?) -> Bool {
        guard let source else { return true }
        return source == current
    }

    /// The device to record directly, bypassing AVAudioEngine: a chosen,
    /// connected microphone that isn't the system input and isn't Bluetooth.
    /// Bluetooth inputs keep the engine path, which settles their call
    /// profile. Nil means use the engine.
    /// The closures are seams for tests; they default to live Core Audio.
    static func directCaptureDevice(
        forPreferredUID uid: String?,
        deviceForUID: (String) -> AudioDeviceID? = { inputAudioDeviceID(forUID: $0) },
        systemInput: () -> AudioDeviceID? = { defaultInputAudioDeviceID() },
        isBluetooth: (AudioDeviceID) -> Bool = { isBluetoothDevice($0) }
    ) -> AudioDeviceID? {
        guard let uid = uid?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty,
              let deviceID = deviceForUID(uid),
              deviceID != systemInput(),
              !isBluetooth(deviceID) else { return nil }
        return deviceID
    }

    /// Starts recording `deviceID` through its own input-only unit. Any
    /// engine is retired first: it holds the system input, and a headset's
    /// call profile with it. Must be called on `lifecycleQueue`.
    private func startDirectCapture(on deviceID: AudioDeviceID, attempt: Int) -> DirectStartOutcome {
        if engine != nil {
            removeInputTap(reason: "direct capture")
            engine?.stop()
            retireEngineAfterConfigurationChange()
        }
        if directCapture?.deviceID != deviceID {
            stopDirectCapture(release: true)
            directCapture = DirectInputCapture(deviceID: deviceID) { [weak self] buffer, format in
                self?.processAudioBuffer(buffer, inputFormat: format)
            }
            directCapture?.onDeviceLost(queue: lifecycleQueue) { [weak self] lost in
                self?.directCaptureLostDevice(lost)
            }
        }
        let name = Self.audioDeviceName(for: deviceID) ?? "the chosen microphone"
        guard let capture = directCapture else {
            VocaLogger.warning(.audioEngine, "Couldn't record \(name) directly; using the audio engine")
            return .useEngine
        }
        configuredInputDeviceID = deviceID
        syncPreferredInputChannel(with: deviceID, channelCount: Int(capture.format.channelCount))
        if isStartCancelled { return .cancelled }

        converterCache.resetForNextCapture()
        setCaptureActive(true)
        let status = capture.start()
        guard status == noErr else {
            VocaLogger.error(.audioEngine, "Couldn't start \(name) (attempt \(attempt), status \(status))")
            setCaptureActive(false)
            stopDirectCapture(release: true)
            clearAudioBuffer()
            return attempt == 1 ? .retry : .failed
        }
        VocaLogger.info(.audioEngine, "Recording \(name) directly at \(Int(capture.format.sampleRate)) Hz; the system input is untouched")
        guard waitForFirstInputBuffer() else {
            if isStartCancelled { return .cancelled }
            VocaLogger.warning(.audioEngine, "No audio arrived from \(name) within \(Self.firstInputBufferTimeout)s (attempt \(attempt))")
            setCaptureActive(false)
            stopDirectCapture(release: true)
            clearAudioBuffer()
            return attempt == 1 ? .retry : .failed
        }
        recordingStartTime = Date()
        silenceDetector.withLock { $0.reset() }
        setRecordingActive(true)
        return .started
    }

    /// The microphone being recorded directly was unplugged. Without this no
    /// buffer ever arrives again, and with them stop the silence and
    /// time-limit checks: the overlay would go on listening to nothing.
    /// On `lifecycleQueue`.
    private func directCaptureLostDevice(_ lost: DirectInputCapture) {
        guard directCapture === lost else { return }
        let wasRecording = _isCurrentlyRecording
        VocaLogger.warning(.audioEngine, "The microphone being recorded directly was disconnected (recording: \(wasRecording))")
        if wasRecording {
            // Keeps the samples, without a silence or time-limit stop from
            // them arriving before the news that the microphone is gone.
            capturePhase.withLock { $0 = .preparing }
            lost.stopKeepingLastSamples()
            endInterruptedRecording()
        }
        stopDirectCapture(release: true)
        configuredInputDeviceID = nil
        // Called from its own Core Audio listener, which its `deinit`
        // removes: let it go on a later turn of the queue.
        lifecycleQueue.async { withExtendedLifetime(lost) {} }
        guard wasRecording else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onAudioDeviceChanged?()
        }
    }

    /// Stops the direct capture, and drops it when `release` is true.
    /// Must be called on `lifecycleQueue`.
    private func stopDirectCapture(release: Bool) {
        directCapture?.stop()
        if release { directCapture = nil }
    }

    /// Restores AudioEngine to a clean idle state after any failed start attempt.
    private func recoverFromStartFailure(notifyAppState: Bool) {
        setRecordingActive(false)
        silenceDetector.withLock { $0.reset() }
        maxDurationCallbackFired = false
        removeInputTap(reason: "start failure")
        engine?.stop()
        engine?.reset()
        stopDirectCapture(release: true)
        clearAudioBuffer()

        // Release the engine so a failed start doesn't leave us holding the
        // system input route (and forcing AirPods into HFP) until the next
        // attempt.
        releaseEngine()

        if notifyAppState {
            DispatchQueue.main.async { [weak self] in
                self?.onAudioDeviceChanged?()
            }
        }
    }

    static func shouldRetryStart(after error: Error, attempt: Int) -> Bool {
        guard attempt == 1 else { return false }
        let status = OSStatus(truncatingIfNeeded: (error as NSError).code)
        return status == kAudioHardwareNotRunningError || status == kAudioHardwareUnspecifiedError
    }

    /// Whether the retry should record without an engine: Core Audio's
    /// unexplained 'what' came back from fresh engines too, five in a row on
    /// one USB interface that worked in between (#464). An input-only unit
    /// needs neither the output device nor the aggregate an engine builds.
    static func bypassesEngine(after error: Error) -> Bool {
        OSStatus(truncatingIfNeeded: (error as NSError).code) == kAudioHardwareUnspecifiedError
    }

    /// Starting dictation is an explicit request to use the microphone. Clear
    /// any per-application mute left by a headset gesture before opening the
    /// route, otherwise Core Audio deliberately supplies zero-filled buffers.
    private static func prepareApplicationInputForRecording() -> Bool {
        let handlerAvailable = inputMuteHandlerInstalled
        switch inputMuteRecovery(
            isMuted: AVAudioApplication.shared.isInputMuted,
            handlerAvailable: handlerAvailable
        ) {
        case .noAction:
            return true
        case .unavailable:
            VocaLogger.warning(.audioEngine, "Application input is muted and no mute handler is available")
            return false
        case .clearMute:
            break
        }

        do {
            try AVAudioApplication.shared.setInputMuted(false)
            let isStillMuted = AVAudioApplication.shared.isInputMuted
            if isStillMuted {
                VocaLogger.warning(.audioEngine, "Application input remained muted after the unmute request")
                return false
            }
            VocaLogger.info(.audioEngine, "Cleared application input mute before recording")
            return true
        } catch {
            VocaLogger.warning(
                .audioEngine,
                "Could not clear application input mute: \(error.localizedDescription)"
            )
            return false
        }
    }

    static func inputMuteRecovery(
        isMuted: Bool,
        handlerAvailable: Bool
    ) -> ApplicationInputMuteRecovery {
        guard isMuted else { return .noAction }
        return handlerAvailable ? .clearMute : .unavailable
    }

    /// Applies a mute-state callback from AVAudioApplication. Returning true
    /// confirms that this process will zero its microphone samples.
    @discardableResult
    static func applyApplicationInputMuteChange(_ shouldMute: Bool) -> Bool {
        applicationInputMuted.withLock { $0 = shouldMute }
        return true
    }

    static func isApplicationInputMutedForCapture() -> Bool {
        applicationInputMuted.withLock { $0 }
    }

    static func shouldIgnoreConfigurationChange(
        occurredDuringRecordingPreparation: Bool = false,
        isStillPreparingRecording: Bool = false,
        isRecording: Bool,
        engineIsRunning: Bool,
        elapsedSinceRecordingStart: TimeInterval,
        configuredInputDeviceID: AudioDeviceID?,
        currentInputDeviceID: AudioDeviceID?,
        currentDeviceName: String? = nil,
        currentDeviceUID: String? = nil,
        recoveryWindow: TimeInterval = startupConfigurationChangeRecoveryWindow
    ) -> Bool {
        // Still inside configureInputRoute / startRecording on lifecycleQueue.
        if isStillPreparingRecording {
            return true
        }

        let routeIsHealthy = isConfiguredRouteHealthy(
            configuredInputDeviceID: configuredInputDeviceID,
            currentInputDeviceID: currentInputDeviceID,
            currentDeviceName: currentDeviceName,
            currentDeviceUID: currentDeviceUID
        )

        // A notification posted during preparation but processed after start must
        // not be ignored blindly: if the headset disconnected mid-settle, recover.
        if occurredDuringRecordingPreparation {
            return isRecording && engineIsRunning && routeIsHealthy
        }

        return isRecording
            && engineIsRunning
            && elapsedSinceRecordingStart >= 0
            && elapsedSinceRecordingStart <= recoveryWindow
            && routeIsHealthy
    }

    /// True when the live AudioUnit device matches the configured one, or is an
    /// acceptable Bluetooth HFP sibling of that headset.
    static func isConfiguredRouteHealthy(
        configuredInputDeviceID: AudioDeviceID?,
        currentInputDeviceID: AudioDeviceID?,
        currentDeviceName: String? = nil,
        currentDeviceUID: String? = nil
    ) -> Bool {
        guard let configuredInputDeviceID, let currentInputDeviceID else {
            return false
        }
        if configuredInputDeviceID == currentInputDeviceID {
            return true
        }
        // Core Audio exposes a temporary default aggregate while Bluetooth
        // flips between A2DP and HFP. That is settle churn, not a lost mic.
        if isTransientCoreAudioAggregate(name: currentDeviceName, uid: currentDeviceUID) {
            return true
        }
        return isAcceptableBluetoothRouteSubstitute(
            targetDeviceID: configuredInputDeviceID,
            actualDeviceID: currentInputDeviceID
        )
    }

    /// Core Audio's internal default-device wrapper. It shows up during
    /// Bluetooth profile switches and is not a real microphone.
    static func isTransientCoreAudioAggregate(name: String?, uid: String?) -> Bool {
        let prefix = "CADefaultDeviceAggregate"
        if let name, name.hasPrefix(prefix) { return true }
        if let uid, uid.hasPrefix(prefix) { return true }
        return false
    }

    static func shouldExposeInputDevice(name: String, uid: String) -> Bool {
        !isTransientCoreAudioAggregate(name: name, uid: uid)
    }

    static func describeCoreAudioError(_ error: Error) -> String {
        let nsError = error as NSError
        var parts = [nsError.localizedDescription, "domain=\(nsError.domain)", "code=\(nsError.code)"]

        if let fourCC = fourCharacterCode(forOSStatusCode: nsError.code) {
            parts.append("'\(fourCC)'")
        }

        return parts.joined(separator: " ")
    }

    static func fourCharacterCode(forOSStatusCode code: Int) -> String? {
        let value = UInt32(bitPattern: Int32(truncatingIfNeeded: code))
        let bytes = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff),
        ]

        guard bytes.allSatisfy({ $0 >= 32 && $0 <= 126 }) else {
            return nil
        }

        return String(bytes: bytes, encoding: .ascii)
    }

    // MARK: - Audio Processing

    /// Process an incoming audio buffer from AVAudioEngine
    private func processAudioBuffer(_ buffer: AVAudioPCMBuffer, inputFormat: AVAudioFormat) {
        // Deliberately not `isCurrentlyRecording`: that reads through
        // `lifecycleQueue.sync`, which deadlocks the render thread. See
        // `capturePhase`. Counted in flight before the phase is read; see
        // `buffersInFlight`.
        buffersInFlight.withLock { $0 += 1 }
        defer { buffersInFlight.withLock { $0 -= 1 } }
        guard capturePhase.withLock({ $0.acceptsInputBuffers }) else { return }

        // Record that the HAL is really pulling from this route, before any
        // conversion that could fail. `waitForFirstInputBuffer` is asking
        // whether the input stream opened at all — a buffer we then fail to
        // convert is a different (and separately reported) problem.
        firstBufferSeen.withLock { $0 = true }

        // Convert to whisper format (16kHz, mono, Float32)
        guard let convertedBuffer = Self.convertToWhisperFormat(
            buffer,
            from: inputFormat,
            inputChannel: preferredInputChannel,
            converterProvider: { [converterCache] source, destination in
                converterCache.converter(from: source, to: destination)
            },
            continuous: true,
            monoBufferCache: monoBufferCache,
            outputBufferCache: outputBufferCache
        ) else {
            return
        }

        // On macOS the process that registers AVAudioApplication's mute handler
        // must implement the mute. Preserve timing while ensuring no microphone
        // samples escape during a headset/application mute.
        let isApplicationInputMuted = Self.isApplicationInputMutedForCapture()
        let energy = isApplicationInputMuted ? 0 : calculateRMSEnergy(convertedBuffer)

        // Report audio level (throttled)
        let now = Date()
        if now.timeIntervalSince(lastLevelReportTime) >= levelReportInterval {
            lastLevelReportTime = now
            let normalizedLevel = min(energy / 0.3, 1.0)  // Normalize to 0-1 range
            onAudioLevel?(normalizedLevel)
        }

        // Always append audio samples to the buffer BEFORE checking stop conditions.
        // This ensures no audio frames are discarded when silence or max duration
        // is detected — the triggering frame and any trailing audio are preserved.
        if let channelData = convertedBuffer.floatChannelData {
            let frameCount = Int(convertedBuffer.frameLength)
            let offset = capturedAudio.withLockUnchecked { samples in
                let offset = samples.count
                Self.appendCapturedSamples(
                    channelData[0],
                    count: frameCount,
                    muted: isApplicationInputMuted,
                    to: &samples
                )
                return offset
            }
            // Only streaming engines need an owned copy beyond this callback.
            // The observer has bounded buffering and never waits for inference.
            if let observer = sampleObserver.withLock({ $0 }) {
                let chunk = isApplicationInputMuted
                    ? [Float](repeating: 0, count: frameCount)
                    : Array(UnsafeBufferPointer(start: channelData[0], count: frameCount))
                observer(chunk, offset)
            }
            deliveredBufferCount.withLock { $0 &+= 1 }
        }

        // Capture buffers during startup so the first word is preserved, but
        // do not treat the Bluetooth/USB settle interval as user silence or
        // recording duration. The live transition resets the timing anchors
        // before changing this phase to `.recording`.
        guard capturePhase.withLock({ $0.evaluatesStopConditions }) else { return }

        // Check max duration (fire callback only once). Checked and marked
        // in one step, so a reset from `lifecycleQueue` can't land between.
        let (reachedMaxDuration, settings) = captureSettings.withLock { settings -> (Bool, CaptureSettings) in
            let reached = now.timeIntervalSince(settings.recordingStartTime) >= settings.maxDuration
                && !settings.maxDurationCallbackFired
            if reached { settings.maxDurationCallbackFired = true }
            return (reached, settings)
        }
        if reachedMaxDuration {
            DispatchQueue.main.async { [weak self] in
                self?.onMaxDurationReached?()
            }
            return
        }

        let didDetectSilence = silenceDetector.withLock {
            $0.observe(
                energy: energy,
                threshold: settings.silenceThreshold,
                duration: settings.silenceDuration,
                at: now
            )
        }
        if didDetectSilence {
            DispatchQueue.main.async { [weak self] in
                self?.onSilenceDetected?()
            }
        }
    }

    /// Converts an audio buffer to Whisper's required 16 kHz mono Float32 format.
    ///
    /// AVAudioConverter's implicit multi-channel downmix only reads channel 0
    /// for stereo input and can emit all-zero output for devices with more than
    /// two channels. Extract the user's selected input first so interfaces such
    /// as the four-channel EVO4 preserve the intended microphone without mixing
    /// in loopback or unrelated physical inputs.
    static func convertToWhisperFormat(
        _ buffer: AVAudioPCMBuffer,
        from inputFormat: AVAudioFormat,
        inputChannel: Int = 0,
        converterProvider: ((AVAudioFormat, AVAudioFormat) -> AVAudioConverter?)? = nil,
        continuous: Bool = false,
        monoBufferCache: AudioPCMBufferCache? = nil,
        outputBufferCache: AudioPCMBufferCache? = nil
    ) -> AVAudioPCMBuffer? {
        let sourceBuffer: AVAudioPCMBuffer
        if inputFormat.channelCount > 1 {
            guard let monoBuffer = monoBuffer(
                from: buffer,
                selecting: inputChannel,
                cache: monoBufferCache
            ) else {
                VocaLogger.error(.audioEngine, "Failed to read multi-channel microphone samples")
                return nil
            }
            sourceBuffer = monoBuffer
        } else {
            sourceBuffer = buffer
        }

        let sourceFormat = sourceBuffer.format
        let whisperFormat = Self.whisperFormat

        // If input is already in the right format, return as-is
        if sourceFormat.sampleRate == whisperFormat.sampleRate
            && sourceFormat.channelCount == whisperFormat.channelCount
            && sourceFormat.commonFormat == whisperFormat.commonFormat {
            return sourceBuffer
        }

        // Create a converter
        guard let converter = converterProvider?(sourceFormat, whisperFormat)
            ?? AVAudioConverter(from: sourceFormat, to: whisperFormat) else {
            VocaLogger.error(.audioEngine, "Failed to create audio format converter")
            return nil
        }

        // Calculate output frame capacity based on sample rate ratio. A
        // continuous converter may also hand back frames it held from the
        // previous buffer.
        let ratio = whisperFormat.sampleRate / sourceFormat.sampleRate
        let outputFrameCapacity = max(
            1,
            AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * ratio)) + (continuous ? 64 : 0)
        )

        guard let outputBuffer = outputBufferCache?.buffer(format: whisperFormat, capacity: outputFrameCapacity)
            ?? AVAudioPCMBuffer(pcmFormat: whisperFormat, frameCapacity: outputFrameCapacity) else {
            return nil
        }

        // The input block runs synchronously inside convert(), on this thread.
        let didProvideInput = UncheckedSendableBox(false)
        let source = UncheckedSendableBox(sourceBuffer)
        // `.noDataNow` keeps a continuous converter's filter state (and the
        // input it has not yet turned into output) for the next buffer;
        // `.endOfStream` flushes and ends the stream.
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            guard !didProvideInput.value else {
                outStatus.pointee = continuous ? .noDataNow : .endOfStream
                return nil
            }
            didProvideInput.value = true
            outStatus.pointee = .haveData
            return source.value
        }

        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error, withInputFrom: inputBlock)

        if let error {
            VocaLogger.error(.audioEngine, "Conversion error: \(error)")
            return nil
        }
        guard status != .error else { return nil }

        return outputBuffer
    }

    /// Bulk append keeps Array's geometric growth instead of reallocating to
    /// the exact size for every realtime callback.
    static func appendCapturedSamples(
        _ samples: UnsafePointer<Float>,
        count: Int,
        muted: Bool,
        to destination: inout [Float]
    ) {
        guard count > 0 else { return }
        if muted {
            destination.append(contentsOf: repeatElement(Float.zero, count: count))
        } else {
            destination.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
        }
    }

    /// Keeps a channel selection only while it still describes the live device layout.
    private func syncPreferredInputChannel(
        with deviceID: AudioDeviceID,
        channelCount: Int
    ) {
        let activeDeviceUID = Self.audioDeviceUID(for: deviceID)
        let resolvedChannel = Self.resolvedInputChannel(
            requestedChannel: preferredInputChannel,
            mappedDeviceUID: preferredInputChannelDeviceUID,
            mappedChannelCount: preferredInputChannelCount,
            activeDeviceUID: activeDeviceUID,
            activeChannelCount: channelCount
        )
        if resolvedChannel != preferredInputChannel {
            VocaLogger.warning(
                .audioEngine,
                "Saved input channel no longer matches the active device layout; using channel 1"
            )
        }
        preferredInputChannel = resolvedChannel
        preferredInputChannelDeviceUID = activeDeviceUID
        preferredInputChannelCount = channelCount
    }

    /// Returns the saved channel only when its device identity and topology are still current.
    static func resolvedInputChannel(
        requestedChannel: Int,
        mappedDeviceUID: String?,
        mappedChannelCount: Int,
        activeDeviceUID: String?,
        activeChannelCount: Int
    ) -> Int {
        guard activeChannelCount > 0,
              requestedChannel >= 0,
              requestedChannel < activeChannelCount,
              let mappedDeviceUID,
              !mappedDeviceUID.isEmpty,
              mappedDeviceUID == activeDeviceUID,
              mappedChannelCount == activeChannelCount else {
            return 0
        }
        return requestedChannel
    }

    /// Copies one selected channel into a mono Float32 buffer without attenuation.
    static func monoBuffer(
        from buffer: AVAudioPCMBuffer,
        selecting requestedChannel: Int,
        cache: AudioPCMBufferCache? = nil
    ) -> AVAudioPCMBuffer? {
        let format = buffer.format
        let channelCount = Int(format.channelCount)
        let frameCount = Int(buffer.frameLength)

        guard channelCount > 0,
              frameCount > 0,
              format.commonFormat == .pcmFormatFloat32,
              let channelData = buffer.floatChannelData,
              let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: format.sampleRate,
                channels: 1,
                interleaved: false
              ),
              let monoBuffer = cache?.buffer(format: monoFormat, capacity: buffer.frameLength)
                ?? AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let monoData = monoBuffer.floatChannelData?[0] else {
            return nil
        }

        let selectedChannel = requestedChannel >= 0 && requestedChannel < channelCount
            ? requestedChannel
            : 0

        for frame in 0..<frameCount {
            monoData[frame] = format.isInterleaved
                ? channelData[0][frame * channelCount + selectedChannel]
                : channelData[selectedChannel][frame]
        }
        monoBuffer.frameLength = buffer.frameLength
        return monoBuffer
    }

    /// Calculate the RMS (root mean square) energy of an audio buffer
    private func calculateRMSEnergy(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0.0 }

        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0.0 }

        var sumSquares: Float = 0.0
        for i in 0..<frameCount {
            let sample = channelData[0][i]
            sumSquares += sample * sample
        }

        return sqrt(sumSquares / Float(frameCount))
    }

    // MARK: - Audio Device Enumeration

    /// List available audio input devices.
    static func availableInputDevices() -> [AudioDevice] {
        let defaultDeviceID = defaultInputAudioDeviceID()

        return inputAudioDeviceIDs().compactMap { deviceID in
            guard let uid = audioDeviceUID(for: deviceID),
                  let name = audioDeviceName(for: deviceID),
                  shouldExposeInputDevice(name: name, uid: uid) else {
                return nil
            }

            return AudioDevice(
                id: uid,
                name: name,
                isDefault: deviceID == defaultDeviceID,
                sampleRate: audioDeviceSampleRate(for: deviceID),
                channelCount: inputChannelCount(for: deviceID),
                isBuiltIn: audioDeviceTransportType(for: deviceID) == kAudioDeviceTransportTypeBuiltIn
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Configure this engine's input unit before building the recording graph.
    /// Setting CurrentDevice can asynchronously invalidate AVAudioEngine's formats,
    /// so a real route change is allowed to settle and the graph is reset before
    /// the tap's format is queried.
    ///
    /// Bluetooth headsets additionally switch from A2DP to HFP/SCO when the mic is
    /// activated. That profile change can take multiple seconds and may temporarily
    /// clear CurrentDevice across `engine.reset()`, so we poll, re-apply, and only
    /// then verify the active route.
    private func configureInputRoute(
        preferredInputDeviceID: String?,
        engine: AVAudioEngine,
        inputNode: AVAudioInputNode
    ) -> AudioDeviceID? {
        let requestedUID = preferredInputDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedDeviceID = requestedUID.flatMap(Self.inputAudioDeviceID(forUID:))
        let defaultDeviceID = Self.defaultInputAudioDeviceID()

        let requestedDeviceMissing = (requestedUID?.isEmpty == false) && requestedDeviceID == nil
        if requestedDeviceMissing, let requestedUID {
            VocaLogger.warning(.audioEngine, "Preferred input device unavailable, falling back to system default: \(requestedUID)")
        }

        // Let AVAudioEngine follow Core Audio's default route without writing
        // kAudioOutputUnitProperty_CurrentDevice. Some current systems reject
        // that redundant write with 'nope', or accept it while leaving AUHAL on
        // a zero-filled input stream. Explicit non-default selections still use
        // the device property below.
        if Self.shouldFollowSystemDefaultInput(
            requestedDeviceID: requestedDeviceID,
            defaultDeviceID: defaultDeviceID
        ), let defaultDeviceID {
            let deviceName = Self.audioDeviceName(for: defaultDeviceID) ?? "system default"
            VocaLogger.info(.audioEngine, "Following system default input device: \(deviceName)")

            if requestedDeviceMissing {
                let fallbackNotice = "The selected microphone is unavailable — recording from \(deviceName)."
                DispatchQueue.main.async { [weak self] in
                    self?.onInputDeviceFallback?(fallbackNotice)
                }
            }
            return defaultDeviceID
        }

        guard let audioUnit = inputNode.audioUnit else {
            VocaLogger.warning(.audioEngine, "Input node has no AudioUnit; unable to verify the requested input route")
            return nil
        }

        let candidates = Self.inputRouteCandidates(
            requestedDeviceID: requestedDeviceID,
            defaultDeviceID: defaultDeviceID
        )
        guard !candidates.isEmpty else {
            VocaLogger.warning(.audioEngine, "No input device is available")
            return nil
        }

        // Core Audio refuses a specific device more often than one would like —
        // a Bluetooth headset mid-profile-switch, a device another app holds, a
        // USB mic that just re-enumerated. Failing the whole start there is what
        // users experience as "the mic just doesn't work", so fall back to the
        // system default rather than recording nothing.
        for (index, candidate) in candidates.enumerated() {
            // Don't pay a second route negotiation for a start nobody is
            // waiting for any more.
            if isStartCancelled { return nil }

            if let resolved = applyInputRoute(
                targetDeviceID: candidate,
                engine: engine,
                audioUnit: audioUnit
            ) {
                if index > 0 || requestedDeviceMissing {
                    let requestedName = requestedDeviceMissing
                        ? "The selected microphone"
                        : (Self.audioDeviceName(for: candidates[0]) ?? "The selected microphone")
                    let resolvedName = Self.audioDeviceName(for: resolved) ?? "system default"
                    VocaLogger.warning(
                        .audioEngine,
                        "Could not configure \(requestedName); recording from \(resolvedName) instead"
                    )
                    let fallbackNotice = "\(requestedName) is unavailable — recording from \(resolvedName)."
                    DispatchQueue.main.async { [weak self] in
                        self?.onInputDeviceFallback?(fallbackNotice)
                    }
                }
                return resolved
            }
        }

        return nil
    }

    /// Whether a start with this saved microphone follows the system input:
    /// none is chosen, it isn't connected, or it is the system input.
    /// - Parameters:
    ///   - deviceForUID: Resolves a UID to a connected input device.
    ///   - defaultDevice: The system input. Both are seams for tests.
    static func followsSystemInput(
        preferredInputDeviceUID: String?,
        deviceForUID: (String) -> AudioDeviceID? = { inputAudioDeviceID(forUID: $0) },
        defaultDevice: () -> AudioDeviceID? = { defaultInputAudioDeviceID() }
    ) -> Bool {
        let uid = preferredInputDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested: AudioDeviceID? = uid.flatMap { $0.isEmpty ? nil : deviceForUID($0) }
        return shouldFollowSystemDefaultInput(requestedDeviceID: requested, defaultDeviceID: defaultDevice())
    }

    /// System Default and a pinned device that is already the default should be
    /// left to AVAudioEngine. Setting CurrentDevice is reserved for a real
    /// non-default override.
    static func shouldFollowSystemDefaultInput(
        requestedDeviceID: AudioDeviceID?,
        defaultDeviceID: AudioDeviceID?
    ) -> Bool {
        guard let defaultDeviceID else { return false }
        return requestedDeviceID == nil || requestedDeviceID == defaultDeviceID
    }

    /// Ordered input devices to try: the pinned microphone first, then the
    /// system default. Duplicates are collapsed so a pinned default device is
    /// only attempted once.
    static func inputRouteCandidates(
        requestedDeviceID: AudioDeviceID?,
        defaultDeviceID: AudioDeviceID?
    ) -> [AudioDeviceID] {
        var candidates: [AudioDeviceID] = []
        for candidate in [requestedDeviceID, defaultDeviceID] {
            guard let candidate, !candidates.contains(candidate) else { continue }
            candidates.append(candidate)
        }
        return candidates
    }

    /// Points the input unit at one specific device and waits for Core Audio to
    /// honour it. Returns the device actually in use (which may be a Bluetooth
    /// HFP sibling of the request), or `nil` when the route could not be applied.
    private func applyInputRoute(
        targetDeviceID: AudioDeviceID,
        engine: AVAudioEngine,
        audioUnit: AudioUnit
    ) -> AudioDeviceID? {
        let isBluetoothTarget = Self.isBluetoothDevice(targetDeviceID)
        let routeTimeout = Self.inputRouteTimeout(isBluetooth: isBluetoothTarget)
        let currentDeviceID = Self.currentInputDeviceID(for: audioUnit)
        guard Self.shouldReconfigureInputDevice(
            currentDeviceID: currentDeviceID,
            targetDeviceID: targetDeviceID
        ) else {
            // Warm engines can keep CurrentDevice while Bluetooth has already
            // fallen back to A2DP. Settle HFP before installing the tap, and if
            // Core Audio moves to an HFP sibling endpoint, return that ID so
            // later route-health checks match the live device.
            if isBluetoothTarget {
                Self.waitForBluetoothHFPIfNeeded(
                    deviceID: targetDeviceID,
                    timeout: routeTimeout,
                    isCancelled: { self.isStartCancelled }
                )
                if let settledDeviceID = Self.currentInputDeviceID(for: audioUnit),
                   settledDeviceID != targetDeviceID,
                   Self.isAcceptableBluetoothRouteSubstitute(
                    targetDeviceID: targetDeviceID,
                    actualDeviceID: settledDeviceID
                   ) {
                    // Match the cold path: settle against the live HFP endpoint
                    // before the tap format is read.
                    Self.waitForBluetoothHFPIfNeeded(
                        deviceID: settledDeviceID,
                        timeout: routeTimeout,
                        isCancelled: { self.isStartCancelled }
                    )
                    let substituteName = Self.audioDeviceName(for: settledDeviceID) ?? "bluetooth input"
                    VocaLogger.info(.audioEngine, "Warm Bluetooth route resolved to HFP endpoint: \(substituteName)")
                    return settledDeviceID
                }
            }
            let deviceName = Self.audioDeviceName(for: targetDeviceID) ?? "system default"
            VocaLogger.debug(.audioEngine, "Input device already configured: \(deviceName)")
            return targetDeviceID
        }

        // Observe directly on Core Audio's posting queue. startRecording holds
        // lifecycleQueue, so waiting for the normal handler would deadlock.
        let routeChangeSignal = DispatchSemaphore(value: 0)
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { _ in
            routeChangeSignal.signal()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // AVAudioEngine drives input and output with one I/O unit. When the
        // system input and output are the same Bluetooth headset, that unit
        // runs on a Core Audio aggregate of both, and pointing it at another
        // microphone fails (-10851) and leaves it with no device, so the
        // start fails with -10868. VocaMac never plays through this engine:
        // turn the output side off first, so the unit can take any input.
        if Self.makeInputOnly(audioUnit) { engineIsInputOnly = true }
        guard Self.applyInputDevice(targetDeviceID, to: audioUnit) else {
            VocaLogger.warning(.audioEngine, "Failed to set input device \(targetDeviceID)")
            return nil
        }

        let deviceIDImmediatelyAfterSet = Self.currentInputDeviceID(for: audioUnit)
        if deviceIDImmediatelyAfterSet != targetDeviceID {
            VocaLogger.debug(.audioEngine, "Input route change is still pending after AudioUnitSetProperty")
        }

        // Wait for either a configuration notification or the device ID to stick.
        // Bluetooth HFP negotiation commonly exceeds the short wired timeout.
        let appliedBeforeReset = Self.waitForInputDevice(
            targetDeviceID,
            on: audioUnit,
            signal: routeChangeSignal,
            timeout: routeTimeout,
            isCancelled: { self.isStartCancelled }
        )
        if !appliedBeforeReset {
            VocaLogger.debug(.audioEngine, "Requested input device not confirmed before graph rebuild; continuing with rebuild")
        }

        // Apple documents that configuration changes stop and uninitialize the
        // engine while leaving connections with their previous formats. There is
        // no tap yet, so reset now and query the new hardware format afterwards.
        engine.stop()
        engine.reset()

        var deviceIDAfterReset = Self.currentInputDeviceID(for: audioUnit)
        if !Self.shouldAcceptConfiguredInputRoute(
            targetDeviceID: targetDeviceID,
            deviceIDAfterReset: deviceIDAfterReset
        ) {
            // `reset()` can drop a Bluetooth CurrentDevice mid-profile-switch.
            // Re-apply and wait again before giving up.
            VocaLogger.debug(.audioEngine, "Re-applying input device after graph reset")
            guard Self.applyInputDevice(targetDeviceID, to: audioUnit) else {
                VocaLogger.warning(.audioEngine, "Failed to re-apply input device after rebuilding the graph")
                return nil
            }
            _ = Self.waitForInputDevice(
                targetDeviceID,
                on: audioUnit,
                signal: routeChangeSignal,
                timeout: routeTimeout,
                isCancelled: { self.isStartCancelled }
            )
            deviceIDAfterReset = Self.currentInputDeviceID(for: audioUnit)
        }

        // Bluetooth profile switches can expose a sibling input endpoint with a
        // different AudioDeviceID. Accept that sibling when it shares the UID or
        // name of the requested headset.
        let resolvedDeviceID: AudioDeviceID
        if Self.shouldAcceptConfiguredInputRoute(
            targetDeviceID: targetDeviceID,
            deviceIDAfterReset: deviceIDAfterReset
        ) {
            resolvedDeviceID = targetDeviceID
        } else if isBluetoothTarget,
                  let deviceIDAfterReset,
                  Self.isAcceptableBluetoothRouteSubstitute(
                    targetDeviceID: targetDeviceID,
                    actualDeviceID: deviceIDAfterReset
                  ) {
            let substituteName = Self.audioDeviceName(for: deviceIDAfterReset) ?? "bluetooth input"
            VocaLogger.info(.audioEngine, "Using Bluetooth HFP input endpoint: \(substituteName)")
            resolvedDeviceID = deviceIDAfterReset
        } else if let deviceIDAfterReset,
                  Self.isTransientCoreAudioAggregate(deviceID: deviceIDAfterReset) {
            // During A2DP → HFP, Core Audio briefly routes through its default
            // aggregate. Keep the requested device as the logical target so
            // later health checks still match the headset.
            VocaLogger.info(.audioEngine, "Input route is on a transient Core Audio aggregate; keeping requested device")
            resolvedDeviceID = targetDeviceID
        } else {
            let actualDescription = deviceIDAfterReset.map(String.init) ?? "none"
            VocaLogger.warning(
                .audioEngine,
                "Core Audio did not apply the requested input device after rebuilding the graph (wanted \(targetDeviceID), got \(actualDescription), bluetooth=\(isBluetoothTarget))"
            )
            return nil
        }

        // Wait for A2DP → HFP/SCO after the route is confirmed so the tap is
        // installed against the headset mic format, not the stale A2DP rate.
        if isBluetoothTarget {
            Self.waitForBluetoothHFPIfNeeded(
                deviceID: resolvedDeviceID,
                timeout: routeTimeout,
                isCancelled: { self.isStartCancelled }
            )
        }

        let deviceName = Self.audioDeviceName(for: resolvedDeviceID) ?? "system default"
        VocaLogger.info(.audioEngine, "Using input device: \(deviceName)")
        return resolvedDeviceID
    }

    static func shouldReconfigureInputDevice(
        currentDeviceID: AudioDeviceID?,
        targetDeviceID: AudioDeviceID
    ) -> Bool {
        currentDeviceID != targetDeviceID
    }

    static func shouldAcceptConfiguredInputRoute(
        targetDeviceID: AudioDeviceID,
        deviceIDAfterReset: AudioDeviceID?
    ) -> Bool {
        deviceIDAfterReset == targetDeviceID
    }

    static func inputRouteTimeout(isBluetooth: Bool) -> TimeInterval {
        isBluetooth ? bluetoothInputRouteConfigurationTimeout : inputRouteConfigurationTimeout
    }

    static func isBluetoothTransport(_ transportType: UInt32) -> Bool {
        transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE
    }

    static func hasBluetoothHFPSettled(
        sampleRate: Double?,
        threshold: Double = bluetoothHFPSampleRateThreshold
    ) -> Bool {
        guard let sampleRate, sampleRate > 0 else { return false }
        return sampleRate < threshold
    }

    static func isAcceptableBluetoothRouteSubstitute(
        targetUID: String?,
        actualUID: String?,
        targetName: String?,
        actualName: String?,
        actualIsBluetooth: Bool
    ) -> Bool {
        guard actualIsBluetooth else { return false }
        if let targetUID, let actualUID, targetUID == actualUID {
            return true
        }
        if let targetName, let actualName,
           bluetoothDeviceNamesMatch(targetName, actualName) {
            return true
        }
        return false
    }

    /// macOS often lists the same headset as "Name" (A2DP) and "Name Hands-Free" (HFP).
    static func bluetoothDeviceNamesMatch(_ lhs: String, _ rhs: String) -> Bool {
        let normalizedLHS = normalizeBluetoothDeviceName(lhs)
        let normalizedRHS = normalizeBluetoothDeviceName(rhs)
        guard !normalizedLHS.isEmpty, !normalizedRHS.isEmpty else { return false }
        return normalizedLHS.localizedCaseInsensitiveCompare(normalizedRHS) == .orderedSame
    }

    static func normalizeBluetoothDeviceName(_ name: String) -> String {
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = [" Hands-Free", " Hands Free", " Headset", " HFP"]
        let lowercased = result.lowercased()
        for suffix in suffixes {
            if lowercased.hasSuffix(suffix.lowercased()) {
                result = String(result.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return result
    }

    private static func isAcceptableBluetoothRouteSubstitute(
        targetDeviceID: AudioDeviceID,
        actualDeviceID: AudioDeviceID
    ) -> Bool {
        isAcceptableBluetoothRouteSubstitute(
            targetUID: audioDeviceUID(for: targetDeviceID),
            actualUID: audioDeviceUID(for: actualDeviceID),
            targetName: audioDeviceName(for: targetDeviceID),
            actualName: audioDeviceName(for: actualDeviceID),
            actualIsBluetooth: isBluetoothDevice(actualDeviceID)
        )
    }

    private static func isTransientCoreAudioAggregate(deviceID: AudioDeviceID) -> Bool {
        isTransientCoreAudioAggregate(
            name: audioDeviceName(for: deviceID),
            uid: audioDeviceUID(for: deviceID)
        )
    }

    private static func applyInputDevice(_ deviceID: AudioDeviceID, to audioUnit: AudioUnit) -> Bool {
        var mutableDeviceID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            VocaLogger.warning(.audioEngine, "AudioUnitSetProperty CurrentDevice failed: OSStatus \(status)")
            return false
        }
        return true
    }

    /// Waits until the AudioUnit reports `targetDeviceID`, or until timeout.
    /// Returns `true` when the device was observed; `false` on timeout.
    @discardableResult
    private static func waitForInputDevice(
        _ targetDeviceID: AudioDeviceID,
        on audioUnit: AudioUnit,
        signal: DispatchSemaphore,
        timeout: TimeInterval,
        isCancelled: () -> Bool = { false }
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if currentInputDeviceID(for: audioUnit) == targetDeviceID {
                return true
            }
            if isCancelled() { break }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            let slice = min(inputRoutePollInterval, remaining)
            _ = signal.wait(timeout: .now() + slice)
        }
        return currentInputDeviceID(for: audioUnit) == targetDeviceID
    }

    private static func waitForBluetoothHFPIfNeeded(
        deviceID: AudioDeviceID,
        timeout: TimeInterval,
        isCancelled: () -> Bool = { false }
    ) {
        guard isBluetoothDevice(deviceID) else { return }

        let deadline = Date().addingTimeInterval(timeout)
        var lastRate = audioDeviceSampleRate(for: deviceID)
        while Date() < deadline {
            let rate = audioDeviceSampleRate(for: deviceID)
            lastRate = rate
            if hasBluetoothHFPSettled(sampleRate: rate) {
                VocaLogger.debug(.audioEngine, "Bluetooth HFP settled at \(Int(rate))Hz")
                return
            }
            if isCancelled() {
                VocaLogger.debug(.audioEngine, "Bluetooth HFP settle abandoned — start was cancelled")
                return
            }
            Thread.sleep(forTimeInterval: inputRoutePollInterval)
        }

        VocaLogger.debug(
            .audioEngine,
            "Bluetooth HFP settle timed out at \(Int(lastRate))Hz; continuing with current route"
        )
    }

    private static func isBluetoothDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard let transportType = audioDeviceTransportType(for: deviceID) else {
            return false
        }
        return isBluetoothTransport(transportType)
    }

    private static func audioDeviceTransportType(for deviceID: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transportType = UInt32(0)
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &transportType)
        guard status == noErr else { return nil }
        return transportType
    }

    private static func currentInputDeviceID(for audioUnit: AudioUnit) -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            &dataSize
        )

        guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return nil
        }
        return deviceID
    }

    private static func inputAudioDeviceID(forUID uid: String) -> AudioDeviceID? {
        inputAudioDeviceIDs().first { audioDeviceUID(for: $0) == uid }
    }

    private static func inputAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let systemObjectID = AudioObjectID(kAudioObjectSystemObject)

        guard AudioObjectGetPropertyDataSize(systemObjectID, &address, 0, nil, &dataSize) == noErr else {
            VocaLogger.warning(.audioEngine, "Failed to read Core Audio device list size")
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard deviceCount > 0 else { return [] }

        var deviceIDs = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: deviceCount)
        let status = AudioObjectGetPropertyData(systemObjectID, &address, 0, nil, &dataSize, &deviceIDs)
        guard status == noErr else {
            VocaLogger.warning(.audioEngine, "Failed to read Core Audio device list: OSStatus \(status)")
            return []
        }

        return deviceIDs.filter { inputChannelCount(for: $0) > 0 }
    }

    private static func defaultInputAudioDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )

        guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return nil
        }
        return deviceID
    }

    private static func audioDeviceUID(for deviceID: AudioDeviceID) -> String? {
        stringProperty(kAudioDevicePropertyDeviceUID, for: deviceID)
    }

    private static func audioDeviceName(for deviceID: AudioDeviceID) -> String? {
        stringProperty(kAudioObjectPropertyName, for: deviceID)
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value)

        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func audioDeviceSampleRate(for deviceID: AudioDeviceID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sampleRate = Float64(0)
        var dataSize = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &sampleRate)

        guard status == noErr else { return 0 }
        return sampleRate
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0

        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }

        let bufferList = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, bufferList)
        guard status == noErr else { return 0 }

        return UnsafeMutableAudioBufferListPointer(bufferList).reduce(0) { total, buffer in
            total + Int(buffer.mNumberChannels)
        }
    }
}

// MARK: - AudioDevice

/// Represents an available audio input device
struct AudioDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let isDefault: Bool
    let sampleRate: Double
    let channelCount: Int
    let isBuiltIn: Bool

    init(
        id: String, name: String, isDefault: Bool,
        sampleRate: Double, channelCount: Int, isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.isBuiltIn = isBuiltIn
    }
}

// MARK: - AudioRecording Conformance

extension AudioEngine: AudioRecording {}
