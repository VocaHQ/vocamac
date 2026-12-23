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
}
