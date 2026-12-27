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

    func testPauseForAppsFinishesTheDictationThenUnloads() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()

        appState.isAutoPaused = true
        await appState.handleAutoPauseEntered()

        XCTAssertEqual(mocks.textInjector.injectCallCount, 1, "What was said before the app opened is typed")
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

    func testUnreadableStatsAreSetAside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("stats.json")
        try Data("not json".utf8).write(to: file)

        _ = StatsManager(statsFileURL: file)

        let backup = folder.appendingPathComponent("stats.corrupt.json")
        XCTAssertEqual(try Data(contentsOf: backup), Data("not json".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
