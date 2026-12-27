// AppStateDuckingTests.swift
// VocaMac Tests
//
// Other audio is muted once the microphone is live and restored on every way
// a recording can end — not only the happy path.

import AppKit
import XCTest
@testable import VocaMac

@MainActor
final class AppStateDuckingTests: XCTestCase {

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    override func tearDown() {
        TestDefaults.store.removeObject(forKey: PreferenceKey.duckOtherAudioEnabled)
        TestDefaults.store.removeObject(forKey: "vocamac.soundEffectsEnabled")
        super.tearDown()
    }

    private func makeDuckingState() -> (AppState, TestMocks) {
        let (appState, mocks) = AppState.makeTestState()
        appState.duckOtherAudioEnabled = true
        mocks.audioEngine.stopRecordingResult = [Float](repeating: 0.5, count: 16_000)
        return (appState, mocks)
    }

    // MARK: Start

    func testStartDucksWhenEnabled() async {
        let (appState, mocks) = makeDuckingState()

        await appState.startRecording()

        XCTAssertEqual(mocks.audioDucker.duckCallCount, 1)
        XCTAssertEqual(mocks.audioDucker.restoreCallCount, 0, "Still recording — nothing to restore yet")
    }

    func testSettingOffMeansOtherAudioIsNeverTouched() async {
        let (appState, mocks) = makeDuckingState()
        appState.duckOtherAudioEnabled = false

        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(mocks.audioDucker.duckCallCount, 0)
    }

    func testDictationMutesBeforeAnyCueSoMusicIsNotRecordedUnderIt() async {
        let (appState, mocks) = makeDuckingState()
        appState.soundEffectsEnabled = true
        var cuesPlayedBeforeMute: [MockSoundManager.PlayEvent] = []
        mocks.audioDucker.onDuck = { cuesPlayedBeforeMute = mocks.soundManager.playLog }

        await appState.startRecording()

        XCTAssertEqual(cuesPlayedBeforeMute, [], "The cue would play over the music into the microphone")
        XCTAssertEqual(mocks.soundManager.playLog, [], "Muted output would swallow the cue; the music stopping is the cue")
    }

    func testCueStillPlaysWhenNothingElseWasPlaying() async {
        let (appState, mocks) = makeDuckingState()
        appState.soundEffectsEnabled = true
        mocks.audioDucker.silencesOutput = false

        await appState.startRecording()

        XCTAssertEqual(mocks.audioDucker.duckCallCount, 1)
        XCTAssertEqual(mocks.soundManager.playLog, [.start], "Nothing was muted, so the chime is the only cue")
    }

    func testCueStaysFireAndForgetWhenMutingIsOff() async {
        let (appState, mocks) = makeDuckingState()
        appState.duckOtherAudioEnabled = false
        appState.soundEffectsEnabled = true

        await appState.startRecording()

        XCTAssertEqual(mocks.soundManager.playLog, [.start])
    }

    func testDeniedMicrophoneNeverDucks() async {
        let (appState, mocks) = makeDuckingState()
        mocks.permissionManager.micPermission = .denied

        await appState.startRecording()

        XCTAssertEqual(mocks.audioDucker.duckCallCount, 0, "No microphone opened, so nothing to protect")
    }

    // MARK: Every exit restores

    func testStopRestores() async {
        let (appState, mocks) = makeDuckingState()

        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(mocks.audioDucker.restoreCallCount, 1)
    }

    func testCancelRestores() async {
        let (appState, mocks) = makeDuckingState()

        await appState.startRecording()
        await appState.cancelRecording()

        XCTAssertEqual(mocks.audioDucker.restoreCallCount, 1)
    }

    func testForceRecoveryRestores() async {
        let (appState, mocks) = makeDuckingState()

        await appState.startRecording()
        appState.forceRecovery()

        XCTAssertEqual(mocks.audioDucker.restoreCallCount, 1)
    }

    func testFailedAudioEngineStartNeverMutes() async {
        let (appState, mocks) = makeDuckingState()
        mocks.audioEngine.startRecordingResult = false

        await appState.startRecording()

        XCTAssertEqual(mocks.audioDucker.duckCallCount, 0, "No live microphone, so playback is left alone")
        XCTAssertFalse(appState.isRecording)
    }

    func testInputDeviceChangeMidRecordingRestores() async {
        let (appState, mocks) = makeDuckingState()

        await appState.startRecording()
        mocks.audioEngine.onAudioDeviceChanged?()
        // The handler hops to the main actor, then takes the audio back.
        await waitUntil { !appState.isRecording }

        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(mocks.audioDucker.restoreCallCount, 1)
    }

    func testRestoreHappensOncePerRecording() async {
        let (appState, mocks) = makeDuckingState()

        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()
        appState.forceRecovery()

        XCTAssertEqual(
            mocks.audioDucker.restoreCallCount, 1,
            "Setting isRecording to false while already false must not fire another restore"
        )
    }

    // MARK: Startup

    func testStartupUndoesADuckTheLastRunLeftBehind() async {
        let (appState, mocks) = makeDuckingState()

        await appState.performStartup()

        XCTAssertEqual(mocks.audioDucker.restoreAfterUnexpectedExitCallCount, 1)
    }

    // MARK: Termination

    func testWillTerminateRestoresWhileStillRecording() async {
        let (appState, mocks) = makeDuckingState()

        await appState.startRecording()
        XCTAssertTrue(appState.isRecording)
        XCTAssertEqual(mocks.audioDucker.restoreCallCount, 0)

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)

        XCTAssertEqual(mocks.audioDucker.restoreCallCount, 1)
        XCTAssertEqual(mocks.statsManager.flushPendingSavesCallCount, 1)
        XCTAssertTrue(appState.isRecording, "Quit does not flip isRecording; restore runs from willTerminate")
    }

    func testCalendarChangesRefreshStatsStreak() {
        let (appState, mocks) = makeDuckingState()

        withExtendedLifetime(appState) {
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
            NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        }

        XCTAssertEqual(mocks.statsManager.refreshCurrentStreakCallCount, 2)
    }
}
