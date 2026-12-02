// AppStateRecordingTests.swift
// VocaMac
//
// Tests for AppState recording flow and state transitions.

import XCTest
@testable import VocaMac

// MARK: - AppState Recording State Transition Tests

@MainActor
final class AppStateRecordingTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestDefaults.store.removeObject(forKey: "vocamac.soundEffectsEnabled")
    }

    override func tearDown() {
        TestDefaults.store.removeObject(forKey: "vocamac.soundEffectsEnabled")
        super.tearDown()
    }

    func testInitialState() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.appStatus, .idle, "App should start in idle state")
        XCTAssertFalse(appState.isRecording, "Should not be recording initially")
        XCTAssertNil(appState.errorMessage, "No error message initially")
        XCTAssertEqual(appState.audioLevel, 0.0, "Audio level should be zero")
    }

    func testStartRecordingWithDeniedMicPermission() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.permissionManager.micPermission = .denied

        await appState.startRecording()

        XCTAssertEqual(appState.appStatus, .error,
                      "Should transition to error when mic permission is denied")
        XCTAssertNotNil(appState.errorMessage,
                       "Should set an error message about microphone permission")
        XCTAssertTrue(appState.errorMessage?.contains("Microphone") == true,
                     "Error message should mention microphone")
    }

    func testStartRecordingPassesOverlayStyleAndPosition() async {
        let (appState, mocks) = AppState.makeTestState()
        let originalStyle = appState.overlayStyle
        let originalPosition = appState.overlayPosition
        defer {
            appState.overlayStyle = originalStyle
            appState.overlayPosition = originalPosition
        }

        appState.overlayStyle = .live
        appState.overlayPosition = .top

        await appState.startRecording()

        XCTAssertEqual(mocks.cursorOverlay.lastStyle, .live)
        XCTAssertEqual(mocks.cursorOverlay.lastPosition, .top)
    }

    func testCancelRecordingReturnsToIdleWithoutTranscribing() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.isRecording = true
        appState.appStatus = .recording
        appState.audioLevel = 0.8

        await appState.cancelRecording()

        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(appState.audioLevel, 0.0)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData)
        XCTAssertEqual(mocks.cursorOverlay.hideCallCount, 1)
        XCTAssertEqual(mocks.hotKeyManager.resetKeyStateCallCount, 1)
    }

    func testStartRecordingDoesNotBlockMainActorDuringAudioStart() async throws {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.startRecordingDelay = 0.3

        let start = Date()
        let task = Task {
            await appState.startRecording()
        }

        await Task.yield()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3,
                          "Core Audio startup should not block the main actor")

        await task.value
        XCTAssertEqual(appState.appStatus, .recording)
    }

    func testStartSoundIsNotPlayedIfRecordingStopsDuringAudioStart() async throws {
        let (appState, mocks) = AppState.makeTestState()
        let gate = StepGate()
        mocks.audioEngine.startRecordingGate = gate

        let task = Task {
            await appState.startRecording()
        }

        // Stop while the audio engine is still starting.
        let reached = await gate.waitUntilReached()
        XCTAssertTrue(reached)
        await appState.stopRecordingAndTranscribe()
        gate.open()
        await task.value

        XCTAssertEqual(mocks.soundManager.startSoundCallCount, 0)
        XCTAssertEqual(mocks.soundManager.stopSoundCallCount, 0,
            "the start was abandoned before capture, so there is no recording to end")
        XCTAssertEqual(appState.appStatus, .error,
            "releasing before the microphone is live records nothing, and the user is told why")
        XCTAssertNotNil(appState.errorMessage)
        XCTAssertEqual(mocks.audioEngine.forceResetCallCount, 0)
    }

    func testStartRecordingInStaleProcessingStateStartsRecording() async {
        let (appState, _) = AppState.makeTestState()
        // Processing with nothing actually being transcribed is a stuck status.
        appState.appStatus = .processing

        await appState.startRecording()

        XCTAssertEqual(appState.appStatus, .recording,
                      "a stale processing status is cleared and the same press starts recording")
        await appState.cancelRecording()
    }

    func testStopRecordingWhenNotRecording() async {
        let (appState, _) = AppState.makeTestState()

        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(appState.appStatus, .idle,
                      "Should remain idle when stopping without recording")
        XCTAssertFalse(appState.isRecording)
    }

    func testStopRecordingResetsAudioLevel() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.isRecording = true
        appState.appStatus = .recording
        appState.audioLevel = 0.75

        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(appState.audioLevel, 0.0,
                      "Audio level should be reset to 0 after stopping")
        XCTAssertFalse(appState.isRecording,
                      "isRecording should be false after stopping")
        XCTAssertEqual(mocks.soundManager.stopSoundCallCount, 1,
                      "Stop sound should be played once")
    }

    func testStopRecordingWithEmptyAudioReturnsToIdle() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.isRecording = true
        appState.appStatus = .recording

        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertNil(appState.errorMessage)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData)
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
        XCTAssertEqual(mocks.audioEngine.forceResetCallCount, 0,
                       "Cancelling before the first buffer should not be reported as a broken route")
    }

    func testStopRecordingWithSilentAudioShowsInputError() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = Array(repeating: 0, count: 16_000)
        appState.isRecording = true
        appState.appStatus = .recording

        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(appState.appStatus, .error)
        XCTAssertTrue(appState.errorMessage?.contains("selected microphone") == true)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData)
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
        XCTAssertEqual(mocks.audioEngine.forceResetCallCount, 1,
                       "Silent capture should force-reset the engine so a dead route is not kept warm")
    }

    func testSelectedModelSizeDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.selectedModelSize, ModelSize.tiny.rawValue,
                      "Default model size should be tiny")
    }

    func testPreserveClipboardDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertTrue(appState.preserveClipboard,
                     "preserveClipboard should default to true")
    }

    func testOutputPolishDefaults() {
        let (appState, _) = AppState.makeTestState()
        XCTAssertTrue(appState.appendTrailingSpace)
        XCTAssertTrue(appState.autoCapitalize)
        XCTAssertFalse(appState.autoPauseEnabled)
        XCTAssertTrue(appState.modelKeepAliveEnabled, "Idle models are released by default")
        XCTAssertEqual(appState.modelKeepAliveIdleTimeoutSeconds, 1800)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testReleasingTheHotkeyBeforeAnyAudioWhileTheModelLoadsRecordsNothing() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        transcriber.loadDelayNanoseconds = 100_000_000
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        let originalModel = appState.selectedModelSize
        defer { appState.selectedModelSize = originalModel }
        appState.selectedModelSize = ModelSize.tiny.rawValue

        let start = Task { await appState.startRecording() }
        for _ in 0..<200 where appState.appStatus != .processing { await Task.yield() }
        XCTAssertEqual(appState.appStatus, .processing)
        XCTAssertEqual(appState.dictationPhase, .loadingModel)
        // Push-to-talk key-up arrives while the model is still loading, before
        // the microphone delivered anything.
        await appState.stopRecordingAndTranscribe()
        await start.value
        await waitUntil { !mocks.audioEngine.isCurrentlyRecording }

        XCTAssertTrue(mocks.transcriber.isModelLoaded)
        XCTAssertFalse(appState.isRecording)
        XCTAssertNotEqual(appState.appStatus, .recording)
        XCTAssertFalse(mocks.audioEngine.isCurrentlyRecording, "The microphone opened for the load must close")
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
        XCTAssertGreaterThanOrEqual(mocks.hotKeyManager.resetKeyStateCallCount, 1)
    }

    func testReleasingTheHotkeyWhileTheModelLoadsTranscribesWhatWasSaid() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        transcriber.loadDelayNanoseconds = 300_000_000
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        let originalModel = appState.selectedModelSize
        defer { appState.selectedModelSize = originalModel }
        appState.selectedModelSize = ModelSize.tiny.rawValue
        let spoken = [Float](repeating: 0.2, count: 1_600)
        // What the microphone records after the key came up is not kept,
        // beyond the buffer the tap was still filling at the release.
        let after = [Float](repeating: 0.3, count: 8_000)
        mocks.audioEngine.stopRecordingResult = spoken + after

        let start = Task { await appState.startRecording() }
        await waitUntil { mocks.audioEngine.isCurrentlyRecording }
        XCTAssertTrue(mocks.audioEngine.isCurrentlyRecording, "The microphone opens while the model loads")
        XCTAssertEqual(appState.dictationPhase, .loadingModel)
        mocks.audioEngine.onAudioSamples?(spoken, 0)
        await appState.stopRecordingAndTranscribe()
        await start.value
        await waitUntil { mocks.textInjector.injectCallCount == 1 }

        XCTAssertEqual(mocks.textInjector.injectCallCount, 1)
        let transcribed = mocks.transcriber.lastTranscribedAudioData ?? []
        XCTAssertEqual(Array(transcribed.prefix(spoken.count)), spoken)
        XCTAssertLessThanOrEqual(
            transcribed.count, spoken.count + Int(CapturedSampleCounter.maxInFlightSeconds * 16_000)
        )
        XCTAssertFalse(appState.isRecording)
        XCTAssertFalse(mocks.audioEngine.isCurrentlyRecording)
    }

    func testEscapeWhileTheModelLoadsClosesTheMicrophoneAtOnce() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        transcriber.loadDelayNanoseconds = 1_000_000_000
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        let originalModel = appState.selectedModelSize
        defer { appState.selectedModelSize = originalModel }
        appState.selectedModelSize = ModelSize.tiny.rawValue

        let start = Task { await appState.startRecording() }
        await waitUntil { mocks.audioEngine.isCurrentlyRecording }
        XCTAssertTrue(mocks.audioEngine.isCurrentlyRecording)
        // The status is `.processing` with nothing transcribing yet; Escape
        // and the menu's Cancel must still be offered.
        XCTAssertTrue(mocks.hotKeyManager.isCancelKeyArmed, "Escape must be claimed during the load")
        XCTAssertTrue(appState.canCancelDictation)

        // What Escape calls.
        await appState.cancelDictation()
        await waitUntil { !mocks.audioEngine.isCurrentlyRecording }

        XCTAssertFalse(mocks.audioEngine.isCurrentlyRecording, "Escape must not leave the microphone on until the load ends")
        XCTAssertFalse(mocks.transcriber.isModelLoaded, "Closed while the model was still loading")
        await start.value
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
        XCTAssertFalse(appState.isRecording)
    }

    func testTheRecordingLimitEndsADictationStillWaitingForTheModel() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        transcriber.loadDelayNanoseconds = 300_000_000
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        let originalModel = appState.selectedModelSize
        defer { appState.selectedModelSize = originalModel }
        appState.selectedModelSize = ModelSize.tiny.rawValue
        let spoken = [Float](repeating: 0.2, count: 1_600)
        mocks.audioEngine.stopRecordingResult = spoken

        let start = Task { await appState.startRecording() }
        await waitUntil { mocks.audioEngine.isCurrentlyRecording }
        mocks.audioEngine.onAudioSamples?(spoken, 0)
        // The engine's one-shot limit fires while the key is still held and
        // the model is still loading.
        mocks.audioEngine.onMaxDurationReached?()
        await start.value
        await waitUntil { mocks.textInjector.injectCallCount == 1 }

        XCTAssertEqual(mocks.textInjector.injectCallCount, 1, "The limit ends the dictation, which is transcribed once the model is ready")
        XCTAssertFalse(appState.isRecording)
        XCTAssertFalse(mocks.audioEngine.isCurrentlyRecording)
    }

    func testHoldingTheHotkeyThroughTheModelLoadStillRecords() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        let originalModel = appState.selectedModelSize
        defer { appState.selectedModelSize = originalModel }
        appState.selectedModelSize = ModelSize.tiny.rawValue

        await appState.startRecording()

        XCTAssertTrue(appState.isRecording)
        XCTAssertNotNil(mocks.audioEngine.lastMaxDuration)
    }

    func testSystemAudioTranscriptionIgnoresAnErrorBanner() async throws {
        let (appState, mocks) = AppState.makeTestState()
        appState.errorMessage = "No microphone audio detected."
        appState.appStatus = .error

        let result = try await appState.transcribeCapturedAudio([0.2, 0.1])

        XCTAssertEqual(result.text, "mock transcription")
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData, [0.2, 0.1])
        XCTAssertEqual(appState.appStatus, .idle)
        // A meeting is counted, but not as a dictation.
        XCTAssertEqual(mocks.statsManager.recordedIsDictation, [false])
    }

    func testSystemAudioTranscriptionWaitsForAnActiveDictation() async throws {
        let (appState, mocks) = AppState.makeTestState()
        appState.isRecording = true
        appState.appStatus = .recording

        let transcription = Task { try await appState.transcribeCapturedAudio([0.3]) }
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData, "Must not decode during the dictation")
        appState.isRecording = false
        appState.appStatus = .idle

        let result = try await transcription.value
        XCTAssertEqual(result.text, "mock transcription")
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData, [0.3])
    }

    func testCancellingSystemAudioTranscriptionFreesTheModelForDictation() async throws {
        let (appState, mocks) = AppState.makeTestState()
        mocks.transcriber.transcribeDelayNanoseconds = 10_000_000_000

        let transcription = Task { try await appState.transcribeCapturedAudio([0.3]) }
        for _ in 0..<200 where mocks.transcriber.lastTranscribedAudioData == nil { await Task.yield() }
        XCTAssertEqual(appState.appStatus, .processing)

        transcription.cancel()
        do {
            _ = try await transcription.value
            XCTFail("A cancelled capture must not produce a result")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }

        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(appState.isTranscribingMedia)
        XCTAssertNil(appState.lastTranscription)
        mocks.transcriber.transcribeDelayNanoseconds = 0
        await appState.startRecording()
        XCTAssertTrue(appState.isRecording, "Dictation must not be blocked by the discarded capture")
    }

    func testStopRecordingInjectsPolishedText() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = Array(repeating: Float(0.1), count: 16_000)
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "hello world. goodbye",
            duration: 1.0,
            detectedLanguage: "en",
            audioLengthSeconds: 1.0,
            modelUsed: .tiny
        )
        appState.appendTrailingSpace = true
        appState.autoCapitalize = true
        appState.isRecording = true
        appState.appStatus = .recording

        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(mocks.textInjector.injectCallCount, 1)
        XCTAssertEqual(mocks.textInjector.lastInjectedText, "Hello world. Goodbye ")
        XCTAssertEqual(appState.appStatus, .idle)
    }

    func testSnippetExpansionIsNotRewrittenByAutoCapitalize() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = Array(repeating: Float(0.1), count: 16_000)
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "my mail is the one to use",
            duration: 1.0,
            detectedLanguage: "en",
            audioLengthSeconds: 1.0,
            modelUsed: .tiny
        )
        appState.snippets = [Snippet(trigger: "my mail", expansion: "me@example.com")]
        appState.appendTrailingSpace = false
        appState.autoCapitalize = true
        appState.isRecording = true
        appState.appStatus = .recording

        await appState.stopRecordingAndTranscribe()

        // Polishing runs before expansion, so the literal expansion survives
        // verbatim even when the trigger sits at the start of a sentence.
        // Expanding first would have produced "Me@example.com is the one to use".
        XCTAssertEqual(
            mocks.textInjector.lastInjectedText,
            "me@example.com is the one to use"
        )
    }

    func testPracticeDictationStaysLocalWhenStoppedByHotkey() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = Array(repeating: Float(0.1), count: 16_000)
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "practice words", duration: 1, detectedLanguage: "en",
            audioLengthSeconds: 1, modelUsed: .tiny
        )
        appState.appendTrailingSpace = false
        appState.autoCapitalize = false

        await appState.startRecording(injectResult: false)
        XCTAssertTrue(appState.isPracticeRecording)
        await appState.stopRecordingAndTranscribe()
        XCTAssertFalse(appState.isPracticeRecording)
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
        XCTAssertEqual(appState.settingsTestResultText, "practice words")

        // The next normal recording must regain ordinary text insertion.
        await appState.startRecording()
        XCTAssertFalse(appState.isPracticeRecording)
        await appState.stopRecordingAndTranscribe()
        XCTAssertEqual(mocks.textInjector.injectCallCount, 1)
    }

    func testSettingsTestDictationDoesNotInject() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = Array(repeating: Float(0.1), count: 16_000)
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "settings only",
            duration: 1.0,
            detectedLanguage: "en",
            audioLengthSeconds: 1.0,
            modelUsed: .tiny
        )
        appState.appendTrailingSpace = false
        appState.autoCapitalize = true

        await appState.startRecording(injectResult: false)
        await appState.stopRecordingAndTranscribe()
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
        XCTAssertEqual(appState.settingsTestResultText, "Settings only")
        XCTAssertEqual(appState.appStatus, .idle)
    }

    func testScratchpadDictationAppendsWithoutInjecting() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.scratchpadText = "Existing note"
        mocks.audioEngine.stopRecordingResult = [0.2]
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "new thought", duration: 0, detectedLanguage: "en",
            audioLengthSeconds: 1.0 / 16_000, modelUsed: .tiny
        )

        await appState.toggleScratchpadRecording()
        await appState.toggleScratchpadRecording()

        XCTAssertEqual(appState.scratchpadText, "Existing note\nNew thought")
        XCTAssertNil(mocks.textInjector.lastInjectedText)
    }

    func testFileTranscriptionUsesTheSelectedRouterWithoutInjection() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vocamac-file-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = [Float](repeating: 0.2, count: 1_600)
        try FailedAudioDump.wavData(from: samples, sampleRate: 16_000).write(to: url)
        let (appState, mocks) = AppState.makeTestState()
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "file transcript", duration: 0.1, detectedLanguage: "en",
            audioLengthSeconds: 0.1, modelUsed: .tiny
        )

        let result = try await appState.transcribeFile(at: url)

        XCTAssertEqual(result.text, "file transcript")
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, 1_600)
        XCTAssertNil(mocks.textInjector.lastInjectedText)
        XCTAssertEqual(appState.appStatus, .idle)
        // A file is counted, but not as a dictation.
        XCTAssertEqual(mocks.statsManager.recordedIsDictation, [false])
    }

    func testStopTimeInjectResultFalseCannotDemoteOrdinaryDictation() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = Array(repeating: Float(0.1), count: 16_000)
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "ordinary words",
            duration: 1.0,
            detectedLanguage: "en",
            audioLengthSeconds: 1.0,
            modelUsed: .tiny
        )
        appState.appendTrailingSpace = false
        appState.autoCapitalize = false

        await appState.startRecording() // default inject true
        await appState.stopRecordingAndTranscribe(injectResult: false) // must NOT demote

        XCTAssertEqual(mocks.textInjector.injectCallCount, 1)
        XCTAssertNil(appState.settingsTestResultText)
    }

    func testStartRecordingBlockedWhenAutoPaused() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.isAutoPaused = true

        await appState.startRecording()

        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(mocks.audioEngine.lastSilenceThreshold, nil)
        XCTAssertNotNil(appState.errorMessage)
        XCTAssertTrue(appState.errorMessage?.contains("paused") == true)
    }

    func testSoundEffectsEnabledDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertTrue(appState.soundEffectsEnabled,
                     "Sound effects should be enabled by default")
    }

    func testDictationToneDefaultsToVoca() {
        TestDefaults.store.removeObject(forKey: PreferenceKey.dictationTone)
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.dictationTone, .voca,
                      "Unset tone preference should resolve to voca")
    }

    func testSoundEffectsDisabledSkipsCues() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.soundEffectsEnabled = false

        await appState.startRecording()
        XCTAssertEqual(mocks.soundManager.startSoundCallCount, 0)

        await appState.stopRecordingAndTranscribe()
        XCTAssertEqual(mocks.soundManager.stopSoundCallCount, 0)
    }

    func testShowCursorIndicatorDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertTrue(appState.showCursorIndicator,
                     "Cursor indicator should be shown by default")
    }

    func testTranslationDisabledByDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertFalse(appState.translationEnabled,
                      "Translation should be disabled by default")
    }

    func testSelectedLanguageDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.selectedLanguage, "auto",
                      "Default language should be 'auto'")
    }

    func testSelectedAudioDeviceDefaultsToSystemDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.selectedAudioDeviceID, "",
                      "Default audio input should follow the system default")
        XCTAssertEqual(appState.selectedAudioDeviceName, "",
                      "No device name should be persisted for system default")
        XCTAssertEqual(appState.selectedAudioChannel, 0,
                      "Audio interfaces should default to their first input channel")
        XCTAssertEqual(appState.selectedAudioChannelDeviceID, "")
        XCTAssertEqual(appState.selectedAudioChannelCount, 0)
    }

    func testSelectingAudioDevicePersistsIDAndName() {
        let (appState, _) = AppState.makeTestState()
        let device = AudioDevice(
            id: "test-microphone-uid",
            name: "USB Microphone",
            isDefault: false,
            sampleRate: 48_000,
            channelCount: 4
        )

        appState.selectAudioDevice(device)

        XCTAssertEqual(appState.selectedAudioDeviceID, device.id)
        XCTAssertEqual(appState.selectedAudioDeviceName, device.name)

        appState.selectAudioChannel(2, for: device)
        appState.selectAudioDevice(device)
        XCTAssertEqual(appState.selectedAudioChannel, 2,
                       "Refreshing the same device should preserve its selected channel")

        appState.selectAudioDevice(nil)

        XCTAssertEqual(appState.selectedAudioDeviceID, "")
        XCTAssertEqual(appState.selectedAudioDeviceName, "")
        XCTAssertEqual(appState.selectedAudioChannel, 0,
                       "Changing devices should reset to the first input channel")
        XCTAssertEqual(appState.selectedAudioChannelDeviceID, "")
        XCTAssertEqual(appState.selectedAudioChannelCount, 0)
    }

    func testSelectedAudioChannelResetsWhenDeviceOrTopologyChanges() {
        let (appState, _) = AppState.makeTestState()
        let originalDevice = AudioDevice(
            id: "interface-a",
            name: "Interface A",
            isDefault: true,
            sampleRate: 48_000,
            channelCount: 4
        )

        appState.selectAudioChannel(1, for: originalDevice)
        appState.syncSelectedAudioChannel(with: AudioDevice(
            id: "interface-b",
            name: "Interface B",
            isDefault: true,
            sampleRate: 48_000,
            channelCount: 4
        ))
        XCTAssertEqual(appState.selectedAudioChannel, 0)
        XCTAssertEqual(appState.selectedAudioChannelDeviceID, "interface-b")

        appState.selectAudioChannel(1, for: originalDevice)
        appState.syncSelectedAudioChannel(with: AudioDevice(
            id: originalDevice.id,
            name: originalDevice.name,
            isDefault: true,
            sampleRate: 48_000,
            channelCount: 2
        ))
        XCTAssertEqual(appState.selectedAudioChannel, 0)
        XCTAssertEqual(appState.selectedAudioChannelCount, 2)
    }

    func testActivationModeDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.activationMode, .pushToTalk,
                      "Default activation mode should be push-to-talk")
    }

    func testDoubleTapThresholdDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.doubleTapThreshold, 0.4,
                      "Default double-tap threshold should be 0.4 seconds")
    }

    func testMaxRecordingDurationDefault() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.maxRecordingDuration, 60,
                      "Default max recording duration should be 60 seconds")
    }

    func testAvailableModelsPopulated() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertFalse(appState.availableModels.isEmpty,
                      "Available models should be populated on init")

        // The catalog leaves out models whose engine cannot run here at all,
        // so the expected count depends on the machine: Apple Speech needs
        // macOS 26, and Parakeet needs Apple Silicon. It also leaves out
        // legacy models unless selected; the mock lists every Whisper model
        // as supported by WhisperKit, which brings back legacy Medium but
        // not the retired Whisper builds.
        let selected = appState.selectedModelSize
        let runnable = ModelSize.allCases.filter {
            $0.isAvailableOnThisSystem
                && (!$0.isLegacy || ($0.engine == .whisperKit && !ModelSize.retired.contains($0))
                    || $0.rawValue == selected)
        }
        XCTAssertEqual(appState.availableModels.count, runnable.count,
                      "Should have one entry per model this system can run")

        for model in appState.availableModels {
            XCTAssertTrue(model.size.isAvailableOnThisSystem,
                         "\(model.size.rawValue) cannot run on this system and should not be offered")
        }
    }

    func testSystemCapabilitiesDetected() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertNotNil(appState.systemCapabilities,
                       "System capabilities should be detected on init")
    }

    func testDeviceRecommendedModelSet() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertNotNil(appState.deviceRecommendedModel,
                       "Device recommended model should be set on init")
    }

    func testPermissionManagerIntegration() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertNotNil(appState.permissionManager,
                       "PermissionManager should be initialized")

        let mic = appState.micPermission
        XCTAssertEqual(mic, appState.permissionManager.micPermission,
                      "micPermission should delegate to PermissionManager")
    }

    func testTriggerStartupIdempotent() {
        // Test states don't share the process-wide flag, so nothing to reset.
        let (appState, _) = AppState.makeTestState()

        appState.triggerStartupIfNeeded()
        appState.triggerStartupIfNeeded()
        appState.triggerStartupIfNeeded()
    }

    func testStartRecordingPassesNilDeviceForSystemDefault() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.selectedAudioDeviceID = ""

        await appState.startRecording()

        XCTAssertNil(mocks.audioEngine.lastPreferredInputDeviceID,
                     "System Default should not pass a preferred input device")
    }

    func testStartRecordingPassesSelectedAudioDeviceID() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.selectedAudioDeviceID = "coreaudio-device-uid"
        appState.selectedAudioChannel = 3
        appState.selectedAudioChannelDeviceID = "coreaudio-device-uid"
        appState.selectedAudioChannelCount = 4

        await appState.startRecording()

        XCTAssertEqual(mocks.audioEngine.lastPreferredInputDeviceID, "coreaudio-device-uid",
                       "Selected audio device ID should be forwarded to AudioEngine")
        XCTAssertEqual(mocks.audioEngine.lastPreferredInputChannel, 3,
                       "Selected audio channel should be forwarded to AudioEngine")
        XCTAssertEqual(mocks.audioEngine.lastPreferredInputChannelDeviceID,
                       "coreaudio-device-uid")
        XCTAssertEqual(mocks.audioEngine.lastPreferredInputChannelCount, 4)
    }

    func testClosedLidPrefersAnExternalInputWithoutChangingSavedChoice() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.externalMicWhenLidClosed = true
        appState.isLidClosed = { true }
        appState.availableInputDevices = {
            [
                AudioDevice(id: "built-in", name: "MacBook Microphone", isDefault: true,
                            sampleRate: 48_000, channelCount: 1, isBuiltIn: true),
                AudioDevice(id: "usb", name: "USB Microphone", isDefault: false,
                            sampleRate: 48_000, channelCount: 2, isBuiltIn: false),
            ]
        }

        await appState.startRecording()

        XCTAssertEqual(mocks.audioEngine.lastPreferredInputDeviceID, "usb")
        XCTAssertEqual(mocks.audioEngine.lastPreferredInputChannelCount, 2)
        XCTAssertEqual(appState.selectedAudioDeviceID, "")
        XCTAssertTrue(appState.inputDeviceFallbackNotice?.contains("USB Microphone") == true)
        await appState.cancelRecording()
    }
}

// MARK: - AppState Error Recovery Tests

@MainActor
final class AppStateErrorRecoveryTests: XCTestCase {

    func testErrorStateCanBeCleared() {
        let (appState, _) = AppState.makeTestState()
        appState.appStatus = .error
        appState.errorMessage = "Test error"

        appState.appStatus = .idle
        appState.errorMessage = nil

        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertNil(appState.errorMessage)
    }

    func testStartRecordingWhileRecordingTriggersRecovery() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.isRecording = true
        appState.appStatus = .recording

        await appState.startRecording()

        XCTAssertFalse(appState.isRecording,
                      "Recovery path should stop recording")
        XCTAssertEqual(mocks.soundManager.stopSoundCallCount, 1,
                      "Stop sound should play during recovery")
    }
}

// MARK: - AppState Force Recovery Tests

final class AppStateForceRecoveryTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestDefaults.store.removeObject(forKey: "vocamac.hasCompletedOnboarding")
        TestDefaults.store.removeObject(forKey: "vocamac.launchAtLogin")
    }

    @MainActor
    func testForceRecoveryResetsToIdle() {
        let (appState, mocks) = AppState.makeTestState()

        appState.appStatus = .recording
        appState.isRecording = true
        appState.audioLevel = 0.5

        appState.forceRecovery()

        XCTAssertEqual(appState.appStatus, .idle,
            "appStatus should be idle after force recovery")
        XCTAssertFalse(appState.isRecording,
            "isRecording should be false after force recovery")
        XCTAssertEqual(appState.audioLevel, 0.0,
            "audioLevel should be 0 after force recovery")
        XCTAssertNil(appState.errorMessage,
            "errorMessage should be nil after force recovery")
        XCTAssertEqual(mocks.audioEngine.forceResetCallCount, 1,
            "forceReset should be called on audio engine")
        XCTAssertEqual(mocks.cursorOverlay.hideCallCount, 1,
            "cursor overlay should be hidden")
    }

    @MainActor
    func testForceRecoveryFromErrorState() {
        let (appState, _) = AppState.makeTestState()

        appState.appStatus = .error
        appState.errorMessage = "Something went wrong"

        appState.forceRecovery()

        XCTAssertEqual(appState.appStatus, .idle,
            "appStatus should be idle after force recovery from error")
        XCTAssertNil(appState.errorMessage,
            "errorMessage should be cleared after force recovery")
    }

    @MainActor
    func testForceRecoveryFromProcessingState() {
        let (appState, _) = AppState.makeTestState()

        appState.appStatus = .processing
        appState.isRecording = false

        appState.forceRecovery()

        XCTAssertEqual(appState.appStatus, .idle,
            "appStatus should be idle after force recovery from processing")
    }

    @MainActor
    func testForceRecoveryWhenAlreadyIdle() {
        let (appState, _) = AppState.makeTestState()

        XCTAssertEqual(appState.appStatus, .idle)

        appState.forceRecovery()

        XCTAssertEqual(appState.appStatus, .idle,
            "appStatus should remain idle")
        XCTAssertFalse(appState.isRecording)
        XCTAssertNil(appState.errorMessage)
    }

    @MainActor
    func testForceRecoveryMultipleTimes() {
        let (appState, _) = AppState.makeTestState()
        appState.appStatus = .recording
        appState.isRecording = true

        appState.forceRecovery()
        appState.forceRecovery()
        appState.forceRecovery()

        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(appState.isRecording)
    }
}

// MARK: - AppState Recording State Guard Tests

final class AppStateRecordingGuardTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestDefaults.store.removeObject(forKey: "vocamac.hasCompletedOnboarding")
        TestDefaults.store.removeObject(forKey: "vocamac.launchAtLogin")
    }

    @MainActor
    func testStartRecordingInErrorStateStartsRecording() async {
        let (appState, _) = AppState.makeTestState()
        appState.appStatus = .error
        appState.errorMessage = "Previous error"

        await appState.startRecording()

        XCTAssertEqual(appState.appStatus, .recording,
            "an error only reports the past; the same press starts recording")
        XCTAssertNil(appState.errorMessage,
            "Error message should be cleared when the new recording starts")
        await appState.cancelRecording()
    }

    @MainActor
    func testStartRecordingInStaleProcessingStateStartsRecording() async {
        let (appState, _) = AppState.makeTestState()
        appState.appStatus = .processing

        await appState.startRecording()

        XCTAssertEqual(appState.appStatus, .recording,
            "a stale processing status is cleared and the same press starts recording")
        await appState.cancelRecording()
    }

    @MainActor
    func testStopRecordingWhenNotRecordingIsNoop() async {
        let (appState, _) = AppState.makeTestState()
        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(appState.isRecording)

        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(appState.isRecording)
    }

    @MainActor
    func testStartRecordingFailureResetsRecordingState() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.startRecordingResult = false

        await appState.startRecording()

        XCTAssertEqual(appState.appStatus, .error,
            "a failed audio start is reported, not silently swallowed")
        XCTAssertNotNil(appState.errorMessage,
            "the user needs to know why the hotkey appeared to do nothing")
        XCTAssertFalse(appState.isRecording,
            "failed audio start should clear recording state")
        XCTAssertEqual(appState.audioLevel, 0.0,
            "failed audio start should reset audio level")
        XCTAssertEqual(mocks.cursorOverlay.hideCallCount, 1,
            "failed audio start should hide the cursor overlay")
        XCTAssertEqual(mocks.hotKeyManager.resetKeyStateCallCount, 1,
            "failed audio start should reset hotkey state")
        XCTAssertEqual(mocks.soundManager.startSoundCallCount, 0,
            "failed audio start should not play the start sound")
    }

    @MainActor
    func testInitialStateIsIdle() {
        let (appState, _) = AppState.makeTestState()
        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(appState.audioLevel, 0.0)
        XCTAssertNil(appState.errorMessage)
    }
}

// MARK: - Slow Microphone Start Tests

/// Bluetooth headsets take up to three seconds to switch from A2DP to their
/// microphone. Releasing push-to-talk during that window used to wait out the
/// whole negotiation and then report a silent recording.
final class AppStateSlowMicrophoneStartTests: XCTestCase {

    @MainActor
    func testStopWhileMicrophoneIsConnectingDoesNotBlock() async {
        let (appState, mocks) = AppState.makeTestState()
        let gate = StepGate()
        mocks.audioEngine.startRecordingGate = gate

        let start = Task { await appState.startRecording() }
        // The audio engine is negotiating the input route and holds there.
        let reached = await gate.waitUntilReached()
        XCTAssertTrue(reached)

        let stopBegan = Date()
        await appState.stopRecordingAndTranscribe()
        let stopDuration = Date().timeIntervalSince(stopBegan)

        XCTAssertLessThan(stopDuration, 0.2,
            "stop must not wait out the input route negotiation")
        XCTAssertEqual(mocks.audioEngine.cancelPendingStartCallCount, 1,
            "the engine should be told to abandon the start it is still negotiating")

        gate.open()
        await start.value

        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(appState.appStatus, .error,
            "the user needs to know nothing was captured")
        XCTAssertNotNil(appState.errorMessage)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData,
            "there is no audio from before the microphone came up, so nothing should be transcribed")
        XCTAssertEqual(mocks.cursorOverlay.hideCallCount, 1)
    }

    @MainActor
    func testCancelWhileMicrophoneIsConnectingEndsQuietly() async {
        let (appState, mocks) = AppState.makeTestState()
        let gate = StepGate()
        mocks.audioEngine.startRecordingGate = gate

        let start = Task { await appState.startRecording() }
        let reached = await gate.waitUntilReached()
        XCTAssertTrue(reached)

        await appState.cancelRecording()
        XCTAssertEqual(mocks.audioEngine.cancelPendingStartCallCount, 1)

        gate.open()
        await start.value

        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(appState.appStatus, .idle,
            "an explicit cancel is not an error")
        XCTAssertNil(appState.errorMessage)
    }

    @MainActor
    func testOverlayOnlyClaimsToListenOnceTheMicrophoneIsLive() async {
        let (appState, mocks) = AppState.makeTestState()
        let gate = StepGate()
        mocks.audioEngine.startRecordingGate = gate

        let start = Task { await appState.startRecording() }
        let reached = await gate.waitUntilReached()
        XCTAssertTrue(reached)

        XCTAssertEqual(mocks.cursorOverlay.showCallCount, 1,
            "the overlay appears immediately so the hotkey feels responsive")
        XCTAssertEqual(mocks.cursorOverlay.transitionToRecordingCallCount, 0,
            "but it must not claim to be listening while the route is still coming up")

        await appState.stopRecordingAndTranscribe()
        gate.open()
        await start.value

        XCTAssertEqual(mocks.cursorOverlay.transitionToRecordingCallCount, 0,
            "a start that never reached capture never becomes a recording")
    }

    @MainActor
    func testOverlayDoesNotEnterRecordingWhenTheStartFails() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.startRecordingResult = false

        await appState.startRecording()

        XCTAssertEqual(mocks.cursorOverlay.transitionToRecordingCallCount, 0)
    }

    @MainActor
    func testFastStartIsUnaffected() async {
        let (appState, mocks) = AppState.makeTestState()

        await appState.startRecording()

        XCTAssertTrue(appState.isRecording)
        XCTAssertEqual(appState.appStatus, .recording)
        XCTAssertEqual(mocks.audioEngine.cancelPendingStartCallCount, 0,
            "a start that completes promptly should never be cancelled")
        XCTAssertEqual(mocks.cursorOverlay.transitionToRecordingCallCount, 1,
            "a live microphone flips the overlay out of its connecting state")

        await appState.stopRecordingAndTranscribe()
        XCTAssertFalse(appState.isRecording)
    }
}

extension AppStateRecordingTests {
    func testPartialTranscriptUpdatesObservableStateAndOverlay() async {
        let (app, mocks) = AppState.makeTestState()
        app.overlayStyle = .live
        mocks.transcriber.streamingFactory = { language in
            RecordingTranscription(language: language) { chunks in
                var count = 0
                for try await chunk in chunks { count += chunk.count }
                return VocaTranscription(text: "final", duration: 0, detectedLanguage: "en",
                                         audioLengthSeconds: Double(count) / 16_000, modelUsed: .tiny)
            }
        }
        await app.startRecording()
        mocks.transcriber.streamingPartialHandler?("words so far")
        await Task.yield()
        XCTAssertEqual(app.liveTranscript, "words so far")
        XCTAssertEqual(mocks.cursorOverlay.lastTranscript, "words so far")
        await app.cancelRecording()
        XCTAssertEqual(app.liveTranscript, "")
    }

    func testLiveResultReplacesBatchWithoutLosingFinalSamples() async {
        let (app, mocks) = AppState.makeTestState()
        mocks.transcriber.streamingFactory = { language in
            RecordingTranscription(language: language) { chunks in
                var count = 0
                for try await chunk in chunks { count += chunk.count }
                return VocaTranscription(text: "live result", duration: 0, detectedLanguage: "en",
                                         audioLengthSeconds: Double(count) / 16_000, modelUsed: .appleSpeech)
            }
        }
        await app.startRecording()
        mocks.audioEngine.onAudioSamples?([0.2, 0.3], 0)
        mocks.audioEngine.onAudioSamples?([0.4], 2)
        mocks.audioEngine.stopRecordingResult = [0.2, 0.3, 0.4]
        await app.stopRecordingAndTranscribe(injectResult: false)
        XCTAssertEqual(app.lastTranscription?.text, "live result")
        XCTAssertEqual(app.lastTranscription?.audioLengthSeconds, 3.0 / 16_000)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData)
        XCTAssertNil(mocks.audioEngine.onAudioSamples)
    }

    func testIncompleteLiveResultFallsBackToFullRecording() async {
        let (app, mocks) = AppState.makeTestState()
        mocks.transcriber.streamingFactory = { language in
            RecordingTranscription(language: language) { chunks in
                for try await _ in chunks { }
                return VocaTranscription(text: "partial", duration: 0, detectedLanguage: "en",
                                         audioLengthSeconds: 0, modelUsed: .appleSpeech)
            }
        }
        await app.startRecording()
        mocks.audioEngine.onAudioSamples?([0.2], 0)
        mocks.audioEngine.stopRecordingResult = [0.2, 0.3]
        await app.stopRecordingAndTranscribe(injectResult: false)
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData, [0.2, 0.3])
        XCTAssertEqual(app.lastTranscription?.text, "mock transcription")
    }

    func testWhisperTranslationUsesAuthoritativeBatchResult() async {
        let (app, mocks) = AppState.makeTestState()
        app.translationEnabled = true
        mocks.transcriber.streamingFactory = { language in
            RecordingTranscription(language: language) { chunks in
                var count = 0
                for try await chunk in chunks { count += chunk.count }
                return VocaTranscription(text: "untranslated partial", duration: 0, detectedLanguage: "fr",
                                         audioLengthSeconds: Double(count) / 16_000, modelUsed: .tiny)
            }
        }
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "translated final", duration: 0, detectedLanguage: "en",
            audioLengthSeconds: 1.0 / 16_000, modelUsed: .tiny
        )
        await app.startRecording()
        mocks.audioEngine.onAudioSamples?([0.2], 0)
        mocks.audioEngine.stopRecordingResult = [0.2]

        await app.stopRecordingAndTranscribe(injectResult: false)

        XCTAssertEqual(app.lastTranscription?.text, "translated final")
        XCTAssertEqual(mocks.transcriber.lastTranslate, true)
    }

    func testCancelRecordingStopsLiveConsumer() async {
        let (app, mocks) = AppState.makeTestState()
        let cancelled = expectation(description: "live consumer cancelled")
        mocks.transcriber.streamingFactory = { language in
            RecordingTranscription(language: language) { chunks in
                defer { cancelled.fulfill() }
                for try await _ in chunks { }
                throw CancellationError()
            }
        }
        await app.startRecording()
        await app.cancelRecording()
        await fulfillment(of: [cancelled], timeout: 1)
        XCTAssertNil(mocks.audioEngine.onAudioSamples)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData)
    }
}

// MARK: - Translation Capability

@MainActor
final class AppStateTranslationTests: XCTestCase {

    private let keys = ["vocamac.translationEnabled", PreferenceKey.selectedModelSize]

    override func setUp() {
        super.setUp()
        keys.forEach { TestDefaults.store.removeObject(forKey: $0) }
    }

    override func tearDown() {
        keys.forEach { TestDefaults.store.removeObject(forKey: $0) }
        super.tearDown()
    }

    func testTranslationReachesAModelTrainedForIt() async throws {
        let (appState, mocks) = AppState.makeTestState()
        appState.selectedModelSize = ModelSize.small.rawValue
        appState.translationEnabled = true

        _ = try await appState.transcribeCapturedAudio([0.2, 0.1])

        XCTAssertTrue(appState.translatesSpeech)
        XCTAssertEqual(mocks.transcriber.lastTranslate, true)
    }

    func testTranslationIsNotRequestedFromAModelThatCannotTranslate() async throws {
        let (appState, mocks) = AppState.makeTestState()
        // Turned on with Small, then switched to Turbo.
        appState.selectedModelSize = ModelSize.largeV3LatestTurboCompact.rawValue
        appState.translationEnabled = true

        _ = try await appState.transcribeCapturedAudio([0.2, 0.1])

        XCTAssertFalse(appState.translatesSpeech)
        XCTAssertEqual(mocks.transcriber.lastTranslate, false)
        XCTAssertTrue(appState.translationEnabled, "The setting itself is kept for the next model")
    }
}
