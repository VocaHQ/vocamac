// ModelSettingsAuditTests.swift
// VocaMac
//
// Settings that decide what stays in memory, and when a change to them counts.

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
        appState.setupPowerManagement()
        XCTAssertTrue(appState.modelKeepAlive.isArmed, "An app opened and never used still frees its models")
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

        mocks.audioEngine.stopRecordingResult = []
        gate.open()
        await start.value
        XCTAssertFalse(transcriber.lastTranscribedAudioData?.isEmpty ?? true, "What was said is still transcribed")
        XCTAssertFalse(appState.isRecording)
    }

    // MARK: - Paused at the wrong moment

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
}
