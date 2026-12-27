// InterruptedDictationTests.swift
// VocaMac

import XCTest
@testable import VocaMac

/// A dictation ended by something other than the user keeps what was said.
@MainActor
final class InterruptedDictationTests: XCTestCase {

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
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, 8_000)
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

    func testAnUnfinishedCommandIsNotDelivered() async {
        let (appState, _) = AppState.makeTestState()
        await appState.startRecording()
        XCTAssertTrue(appState.canDeliverUnfinishedDictation)
        await appState.cancelRecording()
        XCTAssertFalse(appState.canDeliverUnfinishedDictation)
    }

    func testStatsThatCannotBeReadAreLeftAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // A folder in the file's place: it exists, but reading it fails.
        let file = folder.appendingPathComponent("stats.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        _ = StatsManager(statsFileURL: file)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["stats.json"])
    }

    func testDamagedStatsAreSetAsideWithoutReplacingAnEarlierBackup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("stats.json")
        try Data("not json".utf8).write(to: file)

        let earlier = folder.appendingPathComponent("stats.corrupt.json")
        try Data("earlier".utf8).write(to: earlier)

        _ = StatsManager(statsFileURL: file)

        XCTAssertEqual(try Data(contentsOf: earlier), Data("earlier".utf8))
        let backup = folder.appendingPathComponent("stats.corrupt-2.json")
        XCTAssertEqual(try Data(contentsOf: backup), Data("not json".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
