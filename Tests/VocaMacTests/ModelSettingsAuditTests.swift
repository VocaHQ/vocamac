// ModelSettingsAuditTests.swift
// VocaMac
//
// Settings that decide what stays in memory, and when a change to them counts.

import os
import XCTest
@testable import VocaMac

@MainActor
final class ModelSettingsAuditTests: XCTestCase {

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 1_000_000) }
    }

    private func loadedCleanup() -> MockTranscriptCleanup {
        let mock = MockTranscriptCleanup()
        mock.isLoaded = true
        return mock
    }

    // MARK: - Idle unload

    func testIdleTimerIsArmedAtLaunchWithoutADictation() {
        let (appState, _) = AppState.makeTestState()
        appState.modelKeepAliveEnabled = true
        appState.setupPowerManagement()
        XCTAssertTrue(appState.modelKeepAlive.isArmed, "An app opened and never used still frees its models")
    }

    func testIdleTimerIsNotArmedAtLaunchByDefault() {
        let (appState, _) = AppState.makeTestState()
        appState.setupPowerManagement()
        XCTAssertFalse(appState.modelKeepAlive.isArmed)
    }

    func testTurningIdleUnloadOnOrOffAppliesAtOnce() {
        let (appState, _) = AppState.makeTestState()
        appState.setupPowerManagement()
        appState.modelKeepAliveEnabled = false
        appState.restartIdleUnloadTimer()
        XCTAssertFalse(appState.modelKeepAlive.isArmed)

        appState.modelKeepAliveEnabled = true
        appState.restartIdleUnloadTimer()
        XCTAssertTrue(appState.modelKeepAlive.isArmed)
    }

    func testIdleTimerStaysOffWhilePausedForAnApp() {
        let (appState, _) = AppState.makeTestState()
        appState.modelKeepAliveEnabled = true
        appState.setupPowerManagement()
        appState.modelKeepAlive.cancel()
        appState.isAutoPaused = true
        appState.restartIdleUnloadTimer()
        XCTAssertFalse(appState.modelKeepAlive.isArmed)
    }

    // MARK: - Pause for apps

    func testPauseForAppsFreesCleanupAndCommandModelsWithNoSpeechModelLoaded() async {
        let cleanup = loadedCleanup()
        let slot = loadedCleanup()
        let (appState, mocks) = AppState.makeTestState(transcriptCleanup: cleanup, commandModelSlot: slot)
        mocks.transcriber.isModelLoaded = false

        await appState.handleAutoPauseEntered()

        XCTAssertEqual(cleanup.unloadCallCount, 1)
        XCTAssertEqual(slot.unloadCallCount, 1)
        XCTAssertEqual(appState.lastModelUnloadReason, .autoPause)
    }

    func testPauseForAppsUnloadsAModelThatWasStillLoading() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let gate = StepGate()
        transcriber.loadGate = gate
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)

        let load = Task { await appState.loadModel(.tiny) }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        let pause = Task { await appState.handleAutoPauseEntered() }
        await waitUntil { appState.isAutoPaused }
        gate.open()
        await load.value
        await pause.value

        XCTAssertEqual(mocks.transcriber.unloadCallCount, 1)
        XCTAssertFalse(mocks.transcriber.isModelLoaded)
    }

    func testLaunchWhileAListedAppRunsLoadsNothing() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let cleanup = MockTranscriptCleanup()
        let (appState, _) = AppState.makeTestState(
            modelManager: modelManager, transcriber: transcriber, transcriptCleanup: cleanup
        )
        appState.transcriptCleanupEnabled = true
        appState.isAutoPaused = true

        await appState.performStartup()

        XCTAssertFalse(transcriber.isModelLoaded)
        XCTAssertEqual(cleanup.loadCallCount, 0)
    }

    // MARK: - Command Mode's own model

    func testMovingCleanupToAServerFreesTheSeparateCommandModel() async {
        let slot = loadedCleanup()
        let (appState, _) = AppState.makeTestState(commandModelSlot: slot)
        appState.cleanupEndpoint = CleanupEndpointConfiguration(provider: .ollama, model: "qwen3")
        XCTAssertFalse(appState.cleanupEndpoint.isLocal)

        await appState.syncTranscriptCleanup()

        XCTAssertEqual(slot.unloadCallCount, 1)
    }

    // MARK: - Settings import

    func testImportThatTurnsCleanupOffFreesItsModel() async {
        let cleanup = loadedCleanup()
        let (appState, _) = AppState.makeTestState(transcriptCleanup: cleanup)
        appState.transcriptCleanupEnabled = false

        await appState.applyImportedModelSettings()

        XCTAssertGreaterThanOrEqual(cleanup.unloadCallCount, 1)
    }

    func testBackupsIncludeParagraphAndCodingAgentSettings() {
        XCTAssertTrue(SettingsArchiveService.keys.contains(PreferenceKey.pauseParagraphs))
        XCTAssertTrue(SettingsArchiveService.keys.contains(PreferenceKey.codingAgentsAsProse))
    }

    // MARK: - Website rules

    func testWebsiteRulesApplyOnlyWhileFormattingIsOn() {
        let (appState, _) = AppState.makeTestState()
        appState.websiteStyleBindings = [
            WebsiteStyleBinding(hostPattern: "docs.example.com", displayName: "Docs", style: .code),
        ]
        appState.writingStyleEnabled = true
        XCTAssertEqual(appState.appliedWebsiteStyleBindings.count, 1)
        appState.writingStyleEnabled = false
        XCTAssertTrue(appState.appliedWebsiteStyleBindings.isEmpty)
        XCTAssertEqual(appState.websiteStyleBindings.count, 1, "The rules are kept for when it is back on")
    }

    // MARK: - Microphone changes

    func testMicrophoneChangeWhileTheModelLoadsStartsAFreshRecording() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let gate = StepGate()
        transcriber.loadGate = gate
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.selectedModelSize = ModelSize.tiny.rawValue

        let start = Task { await appState.startRecording() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        await waitUntil { appState.earlyCapture != nil }
        XCTAssertNotNil(appState.earlyCapture)

        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { appState.earlyCapture == nil }
        XCTAssertNil(appState.earlyCapture, "The stopped microphone must not be adopted")

        mocks.audioEngine.isCurrentlyRecording = false
        gate.open()
        await start.value
        XCTAssertTrue(appState.isRecording)
        XCTAssertTrue(mocks.audioEngine.isCurrentlyRecording, "The microphone was opened again")
        await appState.cancelRecording()
    }

    func testSilenceWhileTheModelLoadsClosesTheMicrophoneAndKeepsTheAudio() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let gate = StepGate()
        transcriber.loadGate = gate
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.selectedModelSize = ModelSize.tiny.rawValue
        appState.activationMode = .doubleTapToggle
        appState.captureClock = { 0 }
        mocks.audioEngine.stopRecordingResult = [Float](repeating: 0.2, count: 32_000)

        let start = Task { await appState.startRecording() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 32_000), 0)

        mocks.audioEngine.onSilenceDetected?()
        await waitUntil { !mocks.audioEngine.isCurrentlyRecording }
        XCTAssertFalse(mocks.audioEngine.isCurrentlyRecording, "Closed at once, not when the load ends")
        XCTAssertFalse(transcriber.isModelLoaded)

        // Neither a device change nor the end of the load may lose it, or
        // claim to be recording again.
        mocks.audioEngine.stopRecordingResult = []
        mocks.audioEngine.onAudioDeviceChanged?()
        await Task.yield()
        let announced = mocks.cursorOverlay.transitionToRecordingCallCount
        gate.open()
        await start.value
        XCTAssertEqual(mocks.cursorOverlay.transitionToRecordingCallCount, announced)
        XCTAssertFalse(transcriber.lastTranscribedAudioData?.isEmpty ?? true, "What was said is still transcribed")
        XCTAssertFalse(appState.isRecording)
    }

    func testClosingEarlyWaitsForAudioABluetoothHeadsetStillHolds() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let gate = StepGate()
        transcriber.loadGate = gate
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.selectedModelSize = ModelSize.tiny.rawValue
        let uptime = OSAllocatedUnfairLock(initialState: TimeInterval(0))
        appState.captureClock = { uptime.withLock { $0 } }

        let start = Task { await appState.startRecording() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 8_000), 0)
        uptime.withLock { $0 = 0.4 }

        await appState.stopRecordingAndTranscribe()
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(mocks.audioEngine.isCurrentlyRecording, "The last buffer hasn't arrived")
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 8_000), 8_000)
        await waitUntil { !mocks.audioEngine.isCurrentlyRecording }
        XCTAssertFalse(mocks.audioEngine.isCurrentlyRecording)
        gate.open()
        await start.value
    }

    /// A dictation that ended during the model load with its last Bluetooth
    /// buffer still on the way, so its microphone is about to close.
    private func makeClosingEarlyCapture() async -> (AppState, TestMocks, StepGate, Task<Void, Never>) {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let gate = StepGate()
        transcriber.loadGate = gate
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.selectedModelSize = ModelSize.tiny.rawValue
        let uptime = OSAllocatedUnfairLock(initialState: TimeInterval(0))
        appState.captureClock = { uptime.withLock { $0 } }
        mocks.audioEngine.stopRecordingResult = [Float](repeating: 0.2, count: 8_000)

        let start = Task { await appState.startRecording() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 8_000), 0)
        uptime.withLock { $0 = 0.4 }
        await appState.stopRecordingAndTranscribe()
        XCTAssertTrue(mocks.audioEngine.isCurrentlyRecording, "Still waiting for the last buffer")
        return (appState, mocks, gate, start)
    }

    func testCancellingWhileTheMicrophoneClosesLeavesTheNextRecordingAlone() async {
        let (appState, mocks, gate, start) = await makeClosingEarlyCapture()
        let closing = appState.earlyCapture?.heldAudio
        XCTAssertNotNil(closing)

        await appState.cancelDictation()
        await waitUntil { !mocks.audioEngine.isCurrentlyRecording }
        gate.open()
        await start.value
        await appState.startRecording()
        XCTAssertTrue(appState.isRecording)
        let restores = mocks.audioDucker.restoreCallCount

        let heard = await closing?.value
        XCTAssertEqual(heard, [])
        XCTAssertTrue(mocks.audioEngine.isCurrentlyRecording, "The new recording keeps its microphone")
        XCTAssertEqual(mocks.audioDucker.restoreCallCount, restores, "and its muted playback")
        await appState.cancelRecording()
    }

    func testDeviceChangeWhileTheMicrophoneClosesKeepsTheDictation() async {
        for modelIsReady in [false, true] {
            let (appState, mocks, gate, start) = await makeClosingEarlyCapture()
            if modelIsReady {
                gate.open()
                await waitUntil { appState.isStoppingAudio }
                XCTAssertTrue(appState.isStoppingAudio)
            }

            mocks.audioEngine.onAudioDeviceChanged?()
            try? await Task.sleep(nanoseconds: 30_000_000)
            gate.open()
            await start.value

            XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, 8_000, "model ready: \(modelIsReady)")
            XCTAssertFalse(appState.isRecording)
        }
    }

    func testADeviceChangeNoticeAfterTheStopStillDeliversTheDictation() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = [Float](repeating: 0.2, count: 8_000)
        let gate = StepGate()
        mocks.transcriber.transcribeGate = gate
        await appState.startRecording()
        let stop = Task { await appState.stopRecordingAndTranscribe() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        XCTAssertTrue(appState.isTranscribing)

        mocks.audioEngine.onAudioDeviceChanged?()
        // The handler was queued on the main actor before this, so it has
        // run by the time this returns, with the decode still held.
        await Task { @MainActor in }.value
        XCTAssertTrue(appState.isTranscribing, "The notice must not abandon the dictation")
        gate.open()
        await stop.value
        XCTAssertEqual(mocks.textInjector.injectCallCount, 1)
        XCTAssertFalse(appState.isTranscribing)
    }

    // MARK: - Paused at the wrong moment

    func testReloadKeepsAModelTheUserChoseAnyway() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny, .medium]
        modelManager.supportedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let (appState, _) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.selectedModelSize = ModelSize.medium.rawValue
        appState.rebuildAvailableModels()

        await appState.ensureModelLoaded()

        XCTAssertEqual(appState.currentModel?.size, .medium)
        XCTAssertEqual(appState.selectedModelSize, ModelSize.medium.rawValue)
    }

    func testCleanupSyncWaitsForAnEditThatStartedAsThePauseEnded() async {
        let cleanup = MockTranscriptCleanup()
        let (appState, _) = AppState.makeTestState(transcriptCleanup: cleanup)
        appState.transcriptCleanupEnabled = true
        appState.activeCommandEngine = .local(.ministral3_3b_q4_k_m)
        await appState.syncCleanupAfterCommandEdit()
        XCTAssertEqual(cleanup.loadCallCount, 0)
        appState.resetCommandModeState()
        await waitUntil { cleanup.loadCallCount > 0 }
        XCTAssertGreaterThan(cleanup.loadCallCount, 0)
    }

    func testLaunchPausedWithAnUnusableModelStillFallsBackAfterThePause() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        modelManager.supportedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let (appState, _) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.selectedModelSize = ModelSize.appleSpeech.rawValue
        appState.rebuildAvailableModels()
        appState.isAutoPaused = true
        await appState.performStartup()
        XCTAssertFalse(transcriber.isModelLoaded)

        await appState.handleAutoPauseCleared()

        XCTAssertTrue(transcriber.isModelLoaded)
        XCTAssertEqual(appState.currentModel?.size, .tiny)
    }

    func testImportWhilePausedOfAnUnusableModelStillFallsBackAfterThePause() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        modelManager.supportedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let (appState, _) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.isAutoPaused = true
        appState.selectedModelSize = ModelSize.appleSpeech.rawValue
        appState.rebuildAvailableModels()
        await appState.applyImportedModelSettings()

        await appState.handleAutoPauseCleared()

        XCTAssertEqual(appState.currentModel?.size, .tiny)
        XCTAssertEqual(appState.selectedModelSize, ModelSize.tiny.rawValue)
    }

    func testAModelChosenDuringAPauseLoadsWhenItEnds() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny, .small]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let (appState, _) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.isAutoPaused = true

        await appState.loadModel(.small)
        XCTAssertFalse(transcriber.isModelLoaded)
        XCTAssertEqual(appState.selectedModelSize, ModelSize.small.rawValue)

        await appState.handleAutoPauseCleared()
        XCTAssertEqual(appState.currentModel?.size, .small)
    }

    func testCleanupModelIsNotLoadedDuringAPause() async {
        let cleanup = MockTranscriptCleanup()
        let (appState, _) = AppState.makeTestState(transcriptCleanup: cleanup)
        appState.transcriptCleanupEnabled = true
        appState.isAutoPaused = true
        await appState.syncTranscriptCleanup()
        XCTAssertEqual(cleanup.loadCallCount, 0)
    }

    func testImportLeavesTheCleanupModelToARunningCommandModeEdit() async {
        let cleanup = loadedCleanup()
        let (appState, _) = AppState.makeTestState(transcriptCleanup: cleanup)
        appState.transcriptCleanupEnabled = false
        appState.activeCommandEngine = .local(.ministral3_3b_q4_k_m)

        await appState.applyImportedModelSettings()
        XCTAssertEqual(cleanup.unloadCallCount, 0)

        appState.resetCommandModeState()
        await waitUntil { cleanup.unloadCallCount > 0 }
        XCTAssertGreaterThan(cleanup.unloadCallCount, 0, "Applied once the edit is done")
    }

    // MARK: - Languages

    func testSwitchingBackAfterAnImportedLanguageReloadsTheModel() async throws {
        let bound = try XCTUnwrap(ModelSize.allCases.first { $0.bindsLanguageAtLoadTime })
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [bound]
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager)
        appState.selectedLanguage = "en"
        await appState.languageDidChange()
        await appState.loadModel(bound)

        appState.selectedLanguage = "de"
        await appState.applyImportedModelSettings()
        let afterImport = mocks.transcriber.loadRequests.count
        await appState.reloadModelForLanguageChangeIfNeeded()
        XCTAssertEqual(mocks.transcriber.loadRequests.count, afterImport, "Already loaded with this language")

        appState.selectedLanguage = "en"
        await appState.languageDidChange()
        XCTAssertEqual(mocks.transcriber.loadRequests.count, afterImport + 1)
    }

    func testSwitchingBackAfterAFailedSwitchReloadsTheRestoredModel() async throws {
        let bound = try XCTUnwrap(ModelSize.allCases.first { $0.bindsLanguageAtLoadTime })
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [bound, .tiny]
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager)
        appState.selectedLanguage = "en"
        await appState.languageDidChange()
        await appState.loadModel(bound)
        // The language changes, then a failed switch restores the old model.
        appState.selectedLanguage = "de"
        mocks.transcriber.loadResponses = [.failure(NSError(domain: "test", code: 1)), .success(nil)]
        await appState.loadModel(.tiny)
        XCTAssertEqual(appState.loadedLanguageKey, appState.languageChangeKey, "Restored with the new language")

        let loads = mocks.transcriber.loadRequests.count
        appState.selectedLanguage = "en"
        await appState.reloadModelForLanguageChangeIfNeeded()
        XCTAssertEqual(mocks.transcriber.loadRequests.count, loads + 1)
    }

    // MARK: - History retention

    func testOldHistoryIsDeletedWhenTheDayChanges() async {
        let store = DictationHistoryStore(directory: nil)
        let (appState, _) = AppState.makeTestState(historyStore: store)
        appState.setupPowerManagement()
        appState.historyRetention = .week
        let old = await store.begin(
            audio: nil, target: nil, modelID: "tiny", language: nil, audioSeconds: 1,
            now: Date().addingTimeInterval(-10 * 24 * 60 * 60)
        )
        XCTAssertNotNil(store.entry(id: old))

        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        await waitUntil { store.entry(id: old) == nil }

        XCTAssertNil(store.entry(id: old))
    }

    // MARK: - Permission polling

    func testPollingPublishesOnlyWhenAPermissionChanges() {
        let audioEngine = MockAudioEngine()
        audioEngine.setPermissionStatus(.denied)
        let manager = PermissionManager(audioEngine: audioEngine, hotKeyManager: MockHotKeyManager(), defaults: TestDefaults.store)
        manager.checkPermissions()
        var changes = 0
        let observer = manager.objectWillChange.sink { changes += 1 }
        manager.checkPermissions()
        XCTAssertEqual(changes, 0)
        audioEngine.setPermissionStatus(.granted)
        manager.checkPermissions()
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(manager.micPermission, .granted)
        observer.cancel()
    }

    func testSeeingAPermissionGrantedIsRememberedSoALaterRevokeReadsAsDenied() {
        let hotKeys = MockHotKeyManager()
        let store = TestDefaults.store
        let manager = PermissionManager(audioEngine: MockAudioEngine(), hotKeyManager: hotKeys, defaults: store)
        hotKeys.setAccessibilityPermission(true)
        manager.checkPermissions()
        XCTAssertTrue(store.bool(forKey: RelaunchablePermission.accessibility.askedKey))
        hotKeys.setAccessibilityPermission(false)
        manager.checkPermissions()
        XCTAssertEqual(manager.accessibilityPermission, .denied)
    }
}
