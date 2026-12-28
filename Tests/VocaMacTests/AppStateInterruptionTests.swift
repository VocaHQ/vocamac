// AppStateInterruptionTests.swift
// VocaMac

import os
import XCTest
@testable import VocaMac

/// A dictation ended by something other than the user keeps what was said.
@MainActor
final class AppStateInterruptionTests: XCTestCase {

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    private let speech = [Float](repeating: 0.2, count: 16_000)

    func testUnpluggedMicrophoneStillTypesWhatWasSaid() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()

        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { mocks.textInjector.injectCallCount == 1 }

        XCTAssertEqual(mocks.textInjector.injectCallCount, 1)
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, speech.count)
        XCTAssertFalse(appState.isRecording)
        XCTAssertTrue(appState.inputDeviceFallbackNotice?.contains("disconnected") == true)
    }

    func testUnpluggedBeforeAnythingWasHeardGoesBackToIdle() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = []
        await appState.startRecording()

        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { appState.appStatus == .idle }

        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
    }

    func testAutoSendNeverSubmitsADictationCutShort() async {
        let (appState, mocks) = AppState.makeTestState()
        let originalMode = appState.autoSendMode
        defer { appState.autoSendMode = originalMode }
        appState.autoSendMode = .always
        // Return is never pressed without a known app in front.
        mocks.frontmostAppResolver.frontmostApp = RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes")
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()

        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { mocks.textInjector.injectCallCount == 1 }

        XCTAssertEqual(mocks.textInjector.lastDeliveryOptions?.pressesReturn, false)
    }

    func testMicrophoneLostWhileTheModelLoadsKeepsWhatItHeard() async {
        let modelManager = MockModelManager()
        modelManager.downloadedModels = [.tiny]
        let transcriber = MockWhisperService()
        transcriber.loadedModelName = nil
        transcriber.isModelLoaded = false
        let gate = StepGate()
        transcriber.loadGate = gate
        let (appState, mocks) = AppState.makeTestState(modelManager: modelManager, transcriber: transcriber)
        appState.selectedModelSize = ModelSize.tiny.rawValue
        appState.captureClock = { 0 }
        mocks.audioEngine.stopRecordingResult = speech

        let start = Task { await appState.startRecording() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?(speech, 0)
        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { appState.earlyCapture?.lostMicrophone == true }
        // The key comes up later; that must not drop it either.
        await appState.stopRecordingAndTranscribe()
        gate.open()
        await start.value

        XCTAssertEqual(transcriber.lastTranscribedAudioData?.count, speech.count)
        XCTAssertFalse(appState.isRecording)
    }

    func testMicrophoneLostWhileThePreviousDictationFinishesKeepsWhatItHeard() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = speech
        appState.captureClock = { 0 }
        let originalMode = appState.autoSendMode
        defer { appState.autoSendMode = originalMode }
        appState.autoSendMode = .always
        // Return is never pressed without a known app in front.
        mocks.frontmostAppResolver.frontmostApp = RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes")
        let gate = StepGate()
        mocks.transcriber.transcribeGate = gate
        await appState.startRecording()
        let stop = Task { await appState.stopRecordingAndTranscribe() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)

        await appState.startRecording()
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 8_000), 0)
        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { appState.earlyCapture?.lostMicrophone == true }
        await appState.stopRecordingAndTranscribe()
        // Pressing again can't resume it, and mustn't drop it.
        await appState.startRecording()
        gate.open()
        await stop.value

        await waitUntil { mocks.textInjector.injectCallCount == 2 }
        XCTAssertEqual(mocks.textInjector.injectCallCount, 2)
        XCTAssertEqual(mocks.textInjector.lastDeliveryOptions?.pressesReturn, false, "The user didn't end it")
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, 8_000)
        XCTAssertTrue(appState.inputDeviceFallbackNotice?.contains("disconnected") == true)
    }

    func testMicrophoneLostAfterTheKeyCameUpIsNotCutShort() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = speech
        appState.captureClock = { 0 }
        let originalMode = appState.autoSendMode
        defer { appState.autoSendMode = originalMode }
        appState.autoSendMode = .always
        // Return is never pressed without a known app in front.
        mocks.frontmostAppResolver.frontmostApp = RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes")
        let gate = StepGate()
        mocks.transcriber.transcribeGate = gate
        await appState.startRecording()
        let stop = Task { await appState.stopRecordingAndTranscribe() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)

        await appState.startRecording()
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 8_000), 0)
        await appState.stopRecordingAndTranscribe()
        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { appState.earlyCapture?.lostMicrophone == true }
        gate.open()
        await stop.value

        await waitUntil { mocks.textInjector.injectCallCount == 2 }
        XCTAssertEqual(mocks.textInjector.injectCallCount, 2)
        XCTAssertEqual(mocks.textInjector.lastDeliveryOptions?.pressesReturn, true, "The user ended it before the microphone went")
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, 8_000)
        XCTAssertNil(appState.inputDeviceFallbackNotice)
    }

    func testMicrophoneLostBeforeTheLastWordsArrivedIsCutShort() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = speech
        let clock = OSAllocatedUnfairLock(initialState: 0.0)
        appState.captureClock = { clock.withLock { $0 } }
        let originalMode = appState.autoSendMode
        defer { appState.autoSendMode = originalMode }
        appState.autoSendMode = .always
        // Return is never pressed without a known app in front.
        mocks.frontmostAppResolver.frontmostApp = RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes")
        let gate = StepGate()
        mocks.transcriber.transcribeGate = gate
        await appState.startRecording()
        let stop = Task { await appState.stopRecordingAndTranscribe() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)

        await appState.startRecording()
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 8_000), 0)
        // The key comes up 0.1 s after the last buffer: that much was still
        // on its way when the microphone went.
        clock.withLock { $0 = 0.1 }
        await appState.stopRecordingAndTranscribe()
        mocks.audioEngine.onAudioDeviceChanged?()
        await waitUntil { appState.earlyCapture?.lostMicrophone == true }
        gate.open()
        await stop.value

        await waitUntil { mocks.textInjector.injectCallCount == 2 }
        XCTAssertEqual(mocks.textInjector.injectCallCount, 2)
        XCTAssertEqual(mocks.textInjector.lastDeliveryOptions?.pressesReturn, false, "The end of it is missing")
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, 8_000)
        XCTAssertTrue(appState.inputDeviceFallbackNotice?.contains("disconnected") == true)
    }

    func testPauseForAppsHoldsTheDictationThenUnloads() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()

        appState.isAutoPaused = true
        await appState.handleAutoPauseEntered()

        XCTAssertEqual(mocks.textInjector.injectCallCount, 0, "The app that opened may have the keyboard")
        XCTAssertEqual(appState.heldOutput?.isEmpty, false, "What was said is kept in the menu bar")
        XCTAssertEqual(mocks.transcriber.unloadCallCount, 1)
        XCTAssertFalse(appState.isRecording)
    }

    func testSeveralLinesCutShortNeverReachACommandLine() {
        XCTAssertFalse(AppState.canDeliver("cd src\nrm", cutShort: .microphoneLost, toCommandLine: true))
        XCTAssertTrue(AppState.canDeliver("cd src", cutShort: .microphoneLost, toCommandLine: true))
        XCTAssertTrue(AppState.canDeliver("Hello\nthere", cutShort: .microphoneLost, toCommandLine: false))
        XCTAssertTrue(AppState.canDeliver("cd src\nls", cutShort: nil, toCommandLine: true))
        XCTAssertFalse(AppState.canDeliver("Hello", cutShort: .pausedForApp, toCommandLine: false))
    }

    func testNothingToKeepLeavesTheHeldTextAlone() {
        let (appState, _) = AppState.makeTestState()
        appState.heldOutput = "Earlier text"
        appState.holdUndelivered(" ", cutShort: .pausedForApp)
        XCTAssertEqual(appState.heldOutput, "Earlier text")
        XCTAssertEqual(appState.appStatus, .idle)
    }

    func testAnUnfinishedCommandIsNotDelivered() async {
        let (appState, _) = AppState.makeTestState()
        await appState.startRecording()
        XCTAssertTrue(appState.canDeliverUnfinishedDictation)
        await appState.cancelRecording()
        XCTAssertFalse(appState.canDeliverUnfinishedDictation)
    }
}
