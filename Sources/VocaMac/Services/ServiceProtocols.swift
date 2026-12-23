// ServiceProtocols.swift
// VocaMac
//
// Protocol abstractions for all services that AppState depends on.
// Enables dependency injection and test mocking.

import AppKit
import Foundation
import Combine

// MARK: - AudioRecording

protocol AudioRecording: AnyObject {
    var isCurrentlyRecording: Bool { get }
    var onAudioLevel: ((Float) -> Void)? { get set }
    var onAudioSamples: (@Sendable ([Float], Int) -> Void)? { get set }
    var onSilenceDetected: (() -> Void)? { get set }
    var onMaxDurationReached: (() -> Void)? { get set }
    var onAudioDeviceChanged: (() -> Void)? { get set }
    var onInputDeviceFallback: ((String) -> Void)? { get set }

    @discardableResult
    func startRecording(
        silenceThreshold: Float,
        silenceDuration: Double,
        maxDuration: TimeInterval,
        preferredInputDeviceID: String?,
        preferredInputChannel: Int,
        preferredInputChannelDeviceID: String?,
        preferredInputChannelCount: Int
    ) -> Bool
    @discardableResult func stopRecording() -> [Float]
    func cancelPendingStart()
    func forceReset()
    /// Drop a stopped engine kept warm between dictations; no-op while a
    /// recording is running or starting.
    func releaseIdleEngine()
    func checkPermissionStatus() -> PermissionStatus
    func requestPermission(completion: @escaping @Sendable (Bool) -> Void)
}

extension AudioRecording {
    func releaseIdleEngine() {}

    var onAudioSamples: (@Sendable ([Float], Int) -> Void)? {
        get { nil }
        // swiftlint:disable:next unused_setter_value
        set { }
    }
}

// MARK: - SoundPlaying

/// Sendable: AppState awaits its async methods, which run off the main actor.
protocol SoundPlaying: AnyObject, Sendable {
    var volume: Float { get set }
    func playStartSound()
    func playStartSoundAsync() async
    func playStopSound()
    func playStopSoundAsync() async
    func previewStartThenStop() async
    /// Command Mode's start cue: the selected tone, twice, so an edit sounds
    /// different from a dictation without looking at the screen.
    func playCommandStartSound()
    func playCommandStartSoundAsync() async
}

extension SoundPlaying {
    func playCommandStartSound() { playStartSound() }
    func playCommandStartSoundAsync() async { await playStartSoundAsync() }

    func previewStartThenStop() async {
        await playStartSoundAsync()
        await playStopSoundAsync()
    }
}

// MARK: - AudioDucking

/// Silences other audio while a recording is open and brings it back afterwards.
protocol AudioDucking: AnyObject {
    /// Mute the default output if another app is playing and the user has
    /// not muted it already. Returns true when it silenced the output.
    @discardableResult
    func duck() -> Bool
    /// Unmute what `duck` muted, if it is still muted.
    func restore()
    /// Undo a mute the previous process did not get to restore (crash, kill).
    func restoreAfterUnexpectedExit()
}

// MARK: - SpotifyPausing

/// Pauses Spotify playback while a recording is open and resumes it afterwards.
protocol SpotifyPausing: AnyObject {
    /// Pause Spotify if it is running and currently playing.
    func pause()
    /// Resume what `pause` paused, if it is still paused.
    func resume()
    /// Resume on app quit, waiting up to `timeout` for AppleScript play so
    /// quit mid-pause does not leave Spotify/Connect paused. Returns when
    /// play finishes or the timeout elapses — never stalls termination
    /// indefinitely on Automation consent or a hung Spotify. Keep normal
    /// in-session `resume()` async.
    func resumeSynchronouslyForTermination(timeout: TimeInterval)
    /// Resume what the previous process paused but never got to (crash, kill).
    func resumeAfterUnexpectedExit()
}

// MARK: - HotKeyMonitoring

protocol HotKeyMonitoring: AnyObject {
    var isListening: Bool { get }
    var eventTap: CFMachPort? { get }
    var onRecordingStart: (() -> Void)? { get set }
    var onRecordingStop: (() -> Void)? { get set }

    func checkAccessibilityPermission(prompt: Bool) -> Bool
    func startListening(keyCode: Int, mode: ActivationMode, doubleTapThreshold: Double, safetyTimeout: Double, modifiers: HotKeyModifiers)
    func stopListening()
    func resetKeyState()
    func _updateConfiguration(keyCode: Int?, mode: ActivationMode?, doubleTapThreshold: Double?, safetyTimeout: Double?, modifiers: HotKeyModifiers?)
}

/// Extra global shortcuts, the Escape cancel key, and the mouse trigger.
/// Separate from `HotKeyMonitoring` so existing conformances keep compiling;
/// the default implementations do nothing.
protocol HotKeyShortcutMonitoring: AnyObject {
    var onShortcut: ((HotKeyShortcutAction) -> Void)? { get set }
    var onShortcutReleased: ((HotKeyShortcutAction) -> Void)? { get set }
    var onCancel: (() -> Void)? { get set }
    func updateShortcuts(_ shortcuts: [HotKeyShortcutAction: HotKeyCombo])
    func setCancelKeyArmed(_ armed: Bool)
    func updateMouseTrigger(button: Int)
    /// Whether the last `onRecordingStart` came from the mouse trigger
    /// button rather than the key. Read on the main thread.
    var lastStartWasMouseButton: Bool { get }
}

extension HotKeyManager: HotKeyShortcutMonitoring {}

extension HotKeyMonitoring {
    func updateConfiguration(keyCode: Int? = nil, mode: ActivationMode? = nil, doubleTapThreshold: Double? = nil, safetyTimeout: Double? = nil, modifiers: HotKeyModifiers? = nil) {
        _updateConfiguration(keyCode: keyCode, mode: mode, doubleTapThreshold: doubleTapThreshold, safetyTimeout: safetyTimeout, modifiers: modifiers)
    }
}

// MARK: - PermissionManaging

@MainActor
protocol PermissionManaging: AnyObject {
    var micPermission: PermissionStatus { get set }
    var accessibilityPermission: PermissionStatus { get set }
    var inputMonitoringPermission: PermissionStatus { get set }
    var allPermissionsGranted: Bool { get }
    var mayNeedRelaunch: Bool { get }
    var awaitingPermissionGrants: Set<RelaunchablePermission> { get }
    var returnsToOnboardingAfterGrant: Bool { get set }
    var onAllPermissionsGranted: (() -> Void)? { get set }

    var objectWillChangePublisher: AnyPublisher<Void, Never> { get }

    func checkPermissions()
    func startPermissionPolling()
    func stopPermissionPolling()
    func requestMicrophonePermission()
    func openMicrophoneSettings()
    func openAccessibilitySettings()
    func requestAccessibilityPermission()
    func requestInputMonitoringPermission()
}

// MARK: - CursorOverlayManaging

@MainActor
protocol CursorOverlayManaging: AnyObject {
    /// Shows the overlay in its connecting state: visible, but explicit that
    /// the microphone is not capturing yet.
    func show(style: OverlayStyle, position: OverlayPosition)
    func hide()
    func transitionToRecording()
    func transitionToProcessing()
    func updateAudioLevel(_ level: Float)
    func updateTranscript(_ text: String)
    /// Show the overlay as a Command Mode session (an edit of selected text)
    /// rather than a dictation, or nil for dictation. `show` resets it.
    func setCommandSession(_ session: CommandModeSession?)
    /// Whether partial words will arrive for this recording, so the live
    /// panel doesn't promise words an engine never sends.
    func setLiveWordsAvailable(_ available: Bool)
    /// Say the speech model is loading: the first dictation after a cold
    /// start records while it loads. `show` resets it.
    func setLoadingSpeechModel(_ loading: Bool)
    /// Show a short failure message near the caret, then hide. Shown
    /// whatever the overlay style, Off included: a failure the user can't
    /// see looks like the hotkey did nothing.
    func showFailure(message: String)
    /// Say what VocaMac learned from the user's edits ("Learned “Priya”"),
    /// with an Undo button, for a few seconds. Waits for a dictation under
    /// way to finish first.
    func showLearned(message: String, undo: @escaping @MainActor () -> Void)
    /// Maximum recording length, for the countdown in the last seconds.
    /// Nil shows no countdown.
    var recordingLimit: TimeInterval? { get set }
    /// The transcript is with the Smart Cleanup model; say so instead of
    /// "Transcribing". `show` resets it.
    func transitionToCleaningUp()
    /// What the overlay's own Stop and Cancel buttons do.
    func setControlActions(stop: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void)
    /// Whether Escape cancels, so the overlay only offers it when it does.
    func setEscapeHintVisible(_ visible: Bool)
    /// How this dictation ends ("Let go of Right ⌥ to type"), and whether it
    /// carries on after the key is let go. `show` resets it.
    func setStopHint(_ hint: OverlayStopHint?)
}

extension CursorOverlayManaging {
    func showLearned(message: String, undo: @escaping @MainActor () -> Void) {}
    func setCommandSession(_ session: CommandModeSession?) {}
    func setLiveWordsAvailable(_ available: Bool) {}
    func setLoadingSpeechModel(_ loading: Bool) {}
    func transitionToCleaningUp() {}
    func setControlActions(stop: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void) {}
    func setEscapeHintVisible(_ visible: Bool) {}
    func setStopHint(_ hint: OverlayStopHint?) {}
}

// MARK: - ModelManaging

/// Sendable: downloads and deletes run off the main actor.
protocol ModelManaging: AnyObject, Sendable {
    func deviceRecommendation() -> (defaultModel: String, supported: [String], disabled: [String])
    func modelFolder(for size: ModelSize) -> URL?
    func bundledModelFolder(for size: ModelSize) -> URL?
    func installBundledModelIfAvailable(for size: ModelSize) throws -> Bool
    func ensureTokenizerAssets(for size: ModelSize) throws -> URL
    func isModelDownloaded(_ size: ModelSize) -> Bool
    func isModelSupported(_ size: ModelSize) -> Bool
    func modelIdentifier(for size: ModelSize) -> String
    func modelSize(from identifier: String) -> ModelSize?
    func downloadModel(size: ModelSize, onProgress: @escaping @Sendable (Double) -> Void) async throws
    func cancelDownload(for size: ModelSize)
    func deleteModel(_ size: ModelSize) async throws
    func diskUsageDescription() -> String
}

extension ModelManaging {
    func bundledModelFolder(for size: ModelSize) -> URL? { nil }
}

extension ModelManaging {
    func cancelDownload(for size: ModelSize) {}
}

extension ModelManaging {
    func installBundledModelIfAvailable(for size: ModelSize) throws -> Bool { false }
}

extension ModelManaging {
    func ensureTokenizerAssets(for size: ModelSize) throws -> URL {
        guard let folder = modelFolder(for: size) else {
            throw NSError(domain: "VocaMac.ModelManaging", code: 1, userInfo: [NSLocalizedDescriptionKey: "Model folder unavailable for \(size.rawValue)"])
        }
        return folder
    }
}

// MARK: - SpeechTranscribing

/// Sendable: loads and decodes run off the main actor.
protocol SpeechTranscribing: AnyObject, Sendable {
    var loadedModelName: String? { get }
    var isModelLoaded: Bool { get }
    /// Whether the loaded model is a Unified checkpoint's streaming export
    /// ("Transcribe as you speak"). False for every other model.
    var isLiveStreamingLoaded: Bool { get }
    /// Start a live session. With `commit`, finished pieces are decoded while
    /// recording (see `StreamingCommitOptions`); without it, a session exists
    /// only for engines that stream natively or to show partial words.
    /// `liveVocabulary`, when given, replaces `vocabulary` once screen
    /// context arrives: Apple Speech is handed the new terms mid-session and
    /// Parakeet's final decode reads them.
    func startStreaming(
        language: String?,
        vocabulary: String,
        liveVocabulary: LiveVocabulary?,
        onPartial: (@Sendable (String) -> Void)?,
        commit: StreamingCommitOptions?
    ) -> RecordingTranscription?
    func transcribe(audioData: [Float], language: String?, translate: Bool, vocabulary: String) async throws -> VocaTranscription
    /// Transcribe while the vocabulary is still being gathered: an engine
    /// that needs it only after decoding starts at once.
    func transcribe(
        audioData: [Float], language: String?, translate: Bool,
        vocabularyAfterDecode: @escaping @Sendable () async -> String
    ) async throws -> VocaTranscription
    func _loadModel(name: String?, folder: URL?, onPhaseChange: (@Sendable (String) -> Void)?) async throws
    /// Release the currently loaded model (and any sibling engines) to free memory.
    func unloadModel() async
    /// Discard stored state that retired engine code left behind, so callers
    /// never reach past this facade into an individual engine to do it.
    func removeRetiredEngineState()
    /// Whether a dictation is waiting on the model load in progress, so the
    /// load can skip its warm-up decode.
    func setRecordingWaitingForLoad(_ waiting: Bool)
    /// Start detecting speech in the recording about to be made, for the
    /// next batch decode to reuse. Nil when there is nothing to run.
    func startVoiceActivityStream() -> VoiceActivityStream?
    /// Finish and release a stream no decode will take: the recording was
    /// cancelled or ended without a transcript.
    func cancelVoiceActivityStream()
}

extension SpeechTranscribing {
    /// Conformances with no retired state to clear — the mocks, and the
    /// individual engines — need do nothing.
    func removeRetiredEngineState() {}
    /// Conformances that do not warm up after a load ignore it.
    func setRecordingWaitingForLoad(_ waiting: Bool) {}
    /// Conformances that do not skip silence have nothing to start.
    func startVoiceActivityStream() -> VoiceActivityStream? { nil }
    /// Conformances with no stream have nothing to release.
    func cancelVoiceActivityStream() {}

    /// Conformances whose engines all need the vocabulary up front wait for it.
    func transcribe(
        audioData: [Float], language: String?, translate: Bool,
        vocabularyAfterDecode: @escaping @Sendable () async -> String
    ) async throws -> VocaTranscription {
        try await transcribe(
            audioData: audioData, language: language, translate: translate,
            vocabulary: await vocabularyAfterDecode()
        )
    }

    /// Only the router can load a streaming export.
    var isLiveStreamingLoaded: Bool { false }

    func startStreaming(
        language: String?,
        vocabulary: String,
        liveVocabulary: LiveVocabulary?,
        onPartial: (@Sendable (String) -> Void)?,
        commit: StreamingCommitOptions?
    ) -> RecordingTranscription? { nil }

    func startStreaming(
        language: String?,
        vocabulary: String,
        onPartial: (@Sendable (String) -> Void)?,
        commit: StreamingCommitOptions?
    ) -> RecordingTranscription? {
        startStreaming(language: language, vocabulary: vocabulary, liveVocabulary: nil, onPartial: onPartial, commit: commit)
    }

    func startStreaming(
        language: String?,
        vocabulary: String = "",
        onPartial: (@Sendable (String) -> Void)? = nil
    ) -> RecordingTranscription? {
        startStreaming(language: language, vocabulary: vocabulary, liveVocabulary: nil, onPartial: onPartial, commit: nil)
    }

    func loadModel(name: String? = nil, folder: URL? = nil, onPhaseChange: (@Sendable (String) -> Void)? = nil) async throws {
        try await _loadModel(name: name, folder: folder, onPhaseChange: onPhaseChange)
    }
}

// MARK: - TextInjecting

protocol TextInjecting: AnyObject {
    var onFailure: ((String) -> Void)? { get set }
    func inject(text: String, preserveClipboard: Bool)
    /// Deliver only if the same application is still in front. Command Mode
    /// uses this after revalidating its captured selection so a delayed paste
    /// cannot land in a different app.
    func inject(text: String, preserveClipboard: Bool, expectedProcessID: pid_t)
    /// Deliver a dictation with per-dictation options: typed instead of
    /// pasted, and Return pressed afterwards. Text may be empty when the
    /// only thing to do is press Return ("send it" said on its own).
    func inject(text: String, preserveClipboard: Bool, options: TextDeliveryOptions)
    /// Copy the clipboard ahead of a paste that may follow, so the copy is
    /// not part of the wait once the text is ready.
    func prepareClipboardSnapshot()
    /// Drop the copy from `prepareClipboardSnapshot()` when nothing will be
    /// pasted after all.
    func releasePreparedClipboardSnapshot()
}

extension TextInjecting {
    func prepareClipboardSnapshot() {}
    func releasePreparedClipboardSnapshot() {}
}

// MARK: - FrontmostAppResolving

/// Identifies the app that will receive injected text, so writing styles can
/// be chosen for it. Injectable so style resolution is testable without a
/// window server.
///
/// Main-actor bound, like `StatsManaging`: the concrete resolver caches the
/// last activated app from an `NSWorkspace` notification delivered on the main
/// queue, and every caller reads it from `AppState`, which is `@MainActor`.
/// Stating that here is what keeps it true once strict concurrency is on.
@MainActor
protocol FrontmostAppResolving: AnyObject {
    /// The frontmost application, or `nil` when it cannot be determined or is
    /// VocaMac itself.
    func currentFrontmostApp() -> RunningAppSnapshot?

    /// The last application other than VocaMac to be activated.
    ///
    /// Needed because VocaMac's own popover and Settings window take focus:
    /// while either is open the frontmost app *is* VocaMac, and "which style
    /// applies here" has to be answered about the app the user came from.
    func lastActiveApp() -> RunningAppSnapshot?

    /// The running instance behind `lastActiveApp()`. Two copies of an app
    /// share a bundle ID, so only the instance says which one the user was in.
    func lastActiveApplication() -> NSRunningApplication?
}

extension FrontmostAppResolving {
    func lastActiveApplication() -> NSRunningApplication? { nil }
    /// The app a dictation should be styled for: whatever is in front, falling
    /// back to the last app that was.
    @MainActor
    func styleTargetApp() -> RunningAppSnapshot? {
        currentFrontmostApp() ?? lastActiveApp()
    }
}

extension TextInjecting {
    var onFailure: ((String) -> Void)? {
        get { nil }
        // swiftlint:disable:next unused_setter_value
        set { }
    }

    func inject(text: String, preserveClipboard: Bool, expectedProcessID: pid_t) {
        inject(text: text, preserveClipboard: preserveClipboard)
    }

    func inject(text: String, preserveClipboard: Bool, options: TextDeliveryOptions) {
        inject(text: text, preserveClipboard: preserveClipboard)
    }
}

// MARK: - StatsManaging

@MainActor
protocol StatsManaging: AnyObject {
    var stats: UserStats { get }
    var objectWillChangePublisher: AnyPublisher<Void, Never> { get }
    /// Count a finished transcription. `isDictation` is false for file
    /// and meeting transcriptions: they count toward words and totals, but
    /// not toward the day's speaking time or the longest dictation.
    func recordTranscription(_ transcription: VocaTranscription, isDictation: Bool)
    /// Remember how long a dictation took to paste after stop.
    func recordStopWait(_ wait: StopWait)
    func refreshCurrentStreak()
    func flushPendingSaves()
    func resetStats()
}

extension StatsManaging {
    /// Count a finished dictation.
    func recordTranscription(_ transcription: VocaTranscription) {
        recordTranscription(transcription, isDictation: true)
    }

    func recordStopWait(_ wait: StopWait) {}
    func refreshCurrentStreak() {}
    func flushPendingSaves() {}
}

// MARK: - SnippetExpanding

protocol SnippetExpanding: AnyObject {
    func expand(in text: String, using snippets: [Snippet]) -> String

    /// Expand triggers, but leave each expansion masked as a single opaque
    /// character so later formatting cannot reshape user-authored text.
    func expandMasked(in text: String, using snippets: [Snippet]) -> MaskedText
}

extension SnippetExpanding {
    /// Conformances that only implement `expand` still work; their expansions
    /// are simply not protected from formatting.
    func expandMasked(in text: String, using snippets: [Snippet]) -> MaskedText {
        MaskedText(text: expand(in: text, using: snippets))
    }
}

// MARK: - TextTransforming

/// Runs Command Mode's edits of selected text. Unlike transcript cleanup, a
/// transform may intentionally translate, expand, or substantially shorten.
@MainActor
protocol TextTransforming: AnyObject {
    func transform(_ text: String, prompt: String) async -> CleanupAttempt
    /// The same edit with per-call options. Engines that can't honour an
    /// option ignore it, so the default runs the plain transform.
    func transform(_ text: String, prompt: String, options: TransformOptions) async -> CleanupAttempt
    /// Ask an in-flight transform to stop early. The caller discards its result.
    func cancelTransform()
}

extension TextTransforming {
    func cancelTransform() {}

    func transform(_ text: String, prompt: String, options: TransformOptions) async -> CleanupAttempt {
        await transform(text, prompt: prompt)
    }
}

/// How one Command Mode transform may run.
struct TransformOptions {
    /// Run a selection too long for the model one part at a time. Only right
    /// for an instruction that applies to every part alike (translate, fix
    /// grammar, change tone): a summary of each paragraph is not a summary.
    var allowsSplitting = false
    /// The text written so far, for a live preview. Engines that answer in
    /// one piece never call it.
    var onPartial: (@MainActor @Sendable (String) -> Void)?
}

// MARK: - TranscriptCleaning

@MainActor
protocol TranscriptCleaning: TextTransforming {
    var modelState: CleanupModelState { get }
    var isLoaded: Bool { get }
    /// The model currently resident, when one is.
    var loadedKind: CleanupModelKind? { get }
    /// False when text leaves this Mac (a remote endpoint).
    var isOnDevice: Bool { get }
    nonisolated func inputBudget(forPrompt prompt: String) -> Int
    nonisolated func inputBudget(forPrompt prompt: String, model: CleanupModelKind) -> Int
    var objectWillChangePublisher: AnyPublisher<Void, Never> { get }

    func clean(_ text: String, prompt: String) async -> String
    func attempt(_ text: String, prompt: String) async -> CleanupAttempt
    func preview(_ text: String, prompt: String) async -> CleanupAttempt
    /// A dictation cleanup run while the user is still speaking. It honours
    /// the give-up limit like `attempt` but doesn't count toward it: the
    /// answer may never be used. The final pass reports it with
    /// `recordOutcome` if it is.
    func speculate(_ text: String, prompt: String) async -> CleanupAttempt
    /// Count a speculative answer the dictation used, as `attempt` would have.
    func recordOutcome(_ attempt: CleanupAttempt)
    /// `attempt`, `preview`, and `speculate` with a glossary: how the speaker
    /// spells names and terms, given to the model beside the text (see
    /// `TranscriptCleanup.formatInput`). Cleaners that can't use one ignore it.
    func attempt(_ text: String, prompt: String, glossary: [String]) async -> CleanupAttempt
    func preview(_ text: String, prompt: String, glossary: [String]) async -> CleanupAttempt
    func speculate(_ text: String, prompt: String, glossary: [String]) async -> CleanupAttempt
    /// Stop a dictation cleanup pass in flight; it returns the raw text.
    func cancelCleanup()
    func availabilityProblem(for kind: CleanupModelKind) -> String?
    func isDownloaded(_ kind: CleanupModelKind) -> Bool
    func modelFileURL(for kind: CleanupModelKind) -> URL?
    func pruneUnknownModels()
    func download(_ kind: CleanupModelKind) async
    func cancelDownload()
    func load(_ kind: CleanupModelKind) async
    func unload()
    func delete(_ kind: CleanupModelKind)
    /// Read `prompt` into the loaded model ahead of the text it will be used
    /// on, so the next pass with it only has to read the text. Does nothing
    /// when no model is loaded or the prompt is already the one in place.
    func prime(prompt: String) async
    /// `prime` with the glossary the next pass will most likely send first
    /// (the user's own terms), so its tokens are read ahead too.
    func prime(prompt: String, glossary: [String]) async
    /// A smaller downloaded model to use when `kind` was just refused for
    /// memory, or nil when `kind` wasn't refused or nothing smaller fits.
    func memoryFallback(for kind: CleanupModelKind) -> CleanupModelKind?
}

extension TranscriptCleaning {
    /// The downloaded GGUF for `kind`, or nil when it isn't on this Mac.
    func modelFileURL(for kind: CleanupModelKind) -> URL? { nil }
    func prime(prompt: String) async {}
    func prime(prompt: String, glossary: [String]) async { await prime(prompt: prompt) }
    func memoryFallback(for kind: CleanupModelKind) -> CleanupModelKind? { nil }
    nonisolated func inputBudget(forPrompt prompt: String, model: CleanupModelKind) -> Int {
        inputBudget(forPrompt: prompt)
    }
    var loadedKind: CleanupModelKind? { nil }
    var isOnDevice: Bool { true }
    func cancelCleanup() {}
    func speculate(_ text: String, prompt: String) async -> CleanupAttempt {
        await preview(text, prompt: prompt)
    }
    func recordOutcome(_ attempt: CleanupAttempt) {}
    func attempt(_ text: String, prompt: String, glossary: [String]) async -> CleanupAttempt {
        await attempt(text, prompt: prompt)
    }
    func preview(_ text: String, prompt: String, glossary: [String]) async -> CleanupAttempt {
        await preview(text, prompt: prompt)
    }
    func speculate(_ text: String, prompt: String, glossary: [String]) async -> CleanupAttempt {
        await speculate(text, prompt: prompt)
    }

    func availabilityProblem(for kind: CleanupModelKind) -> String? {
        isDownloaded(kind) ? nil : "download a local cleanup model in Settings"
    }

    func attempt(_ text: String, prompt: String) async -> CleanupAttempt {
        let output = await clean(text, prompt: prompt)
        return CleanupAttempt(output: output, outcome: output == text ? .unchanged : .cleaned, duration: 0)
    }

    func transform(_ text: String, prompt: String) async -> CleanupAttempt {
        await preview(text, prompt: prompt)
    }
}
